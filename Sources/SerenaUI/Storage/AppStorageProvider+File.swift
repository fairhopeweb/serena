public import SerenaCore
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Pure-Swift preferences file I/O delegating atomic replacement and cleanup to `CoreAtomicFileIO`.
internal enum AtomicPreferencesFileIO {
  private static let tempCounter = Mutex<UInt64>(0)

  internal static func atomicWrite(_ data: Data, to targetPath: String) throws {
    guard AppStorageValidation.isValidPath(targetPath) else {
      throw AppStorageError.invalidPath(targetPath)
    }
    try ensureParentDirectory(for: targetPath)
    let tempPath = makeTemporaryPath(for: targetPath)
    do {
      try data.write(to: URL(fileURLWithPath: tempPath), options: [])
    } catch {
      CoreAtomicFileIO.removeFileBestEffort(at: tempPath)
      throw AppStorageError.ioFailure(operation: "write", path: tempPath, reason: "\(error)")
    }
    switch CoreAtomicFileIO.atomicReplace(
      tempPath: tempPath,
      targetPath: targetPath,
      restrictPermissions: true
    ) {
    case .ok:
      return
    case .failed(let operation, let reason):
      CoreAtomicFileIO.removeFileBestEffort(at: tempPath)
      throw AppStorageError.ioFailure(operation: operation, path: targetPath, reason: reason)
    }
  }

  internal static func quarantineCorruptFile(at path: String) {
    guard AppStorageValidation.isValidPath(path) else { return }
    CoreAtomicFileIO.renameReplacingBestEffort(from: path, to: "\(path).corrupt")
  }

  private static func ensureParentDirectory(for targetPath: String) throws {
    let parentDir = URL(fileURLWithPath: targetPath).deletingLastPathComponent().path
    guard !parentDir.isEmpty else { return }
    do {
      try FileManager.default.createDirectory(
        atPath: parentDir,
        withIntermediateDirectories: true
      )
    } catch {
      throw AppStorageError.ioFailure(operation: "mkdir", path: parentDir, reason: "\(error)")
    }
  }

  private static func makeTemporaryPath(for targetPath: String) -> String {
    let seq = tempCounter.withLock { current -> UInt64 in
      current &+= 1
      return current
    }
    let pid = CoreAtomicFileIO.currentProcessID()
    let rand = UInt32.random(in: 100_000...999_999)
    return "\(targetPath).tmp-\(pid)-\(seq)-\(rand)"
  }
}

/// Pure-Swift atomic JSON file preference store backed solely by `FoundationEssentials`
/// `JSONEncoder`/`JSONDecoder` and atomic write-temp-and-rename.
public final class FileAppStorageProvider: AppStorageProvider, Sendable {
  public static let maxFileBytes = AppStorageValidation.maxFileBytes
  public static let maxKeyLength = AppStorageValidation.maxKeyLengthBytes
  public static let defaultDebounceMilliseconds = 150
  public static let defaultFilename = "preferences.json"

  private struct State: Sendable {
    var entries: [String: [UInt8]]
    var flush = StateMachineRunner<AppStorageFlushMachine>(initialState: .clean)
    var diskFlushCount: Int = 0
    var timer: Task<Void, Never>?
  }

  private struct Snapshot: Sendable {
    let attempt: Attempt
    let entries: [String: [UInt8]]
    let timerToCancel: Task<Void, Never>?
  }

  public let filePath: String
  public let debounceMs: Int
  private let ioLock = Mutex<Void>(())
  private let state: Mutex<State>

  /// Creates a file-backed provider rooted in `metadata.preferencesDirectoryPath(environment:)`.
  public convenience init(
    metadata: AppMetadata,
    environment: [String: String]? = nil,
    debounceMs: Int = defaultDebounceMilliseconds,
    fileName: String = defaultFilename
  ) {
    let dir = metadata.preferencesDirectoryPath(environment: environment)
    let resolved = Self.joinPath(directory: dir, fileName: fileName)
    self.init(filePath: resolved, debounceMs: debounceMs)
  }

  /// Creates a file-backed provider persisting preferences atomically to `filePath`.
  public init(filePath: String, debounceMs: Int = defaultDebounceMilliseconds) {
    self.filePath = filePath
    self.debounceMs = max(debounceMs, 0)
    let initial = Self.loadInitialEntries(from: filePath)
    self.state = Mutex(State(entries: initial))
  }

  deinit {
    try? flush()
  }

  /// Number of atomic disk writes completed by this provider instance.
  public var diskFlushCount: Int {
    state.withLock { $0.diskFlushCount }
  }

  /// Sorted list of all persisted preference keys currently loaded in memory.
  public var allKeys: [String] {
    state.withLock { Array($0.entries.keys).sorted() }
  }

  /// Whether in-memory mutations have not yet been flushed atomically to disk.
  public var hasPendingWrites: Bool {
    state.withLock { $0.flush.state != .clean }
  }

  public func loadRaw(forKey key: String) -> [UInt8]? {
    guard AppStorageValidation.isValidKey(key) else { return nil }
    return state.withLock { $0.entries[key] }
  }

  public func saveRaw(_ bytes: [UInt8]?, forKey key: String) throws {
    try AppStorageValidation.validateKey(key)
    try updateEntries { entries in
      guard entries[key] != bytes else { return false }
      let projected = Self.projectedEncodedByteCount(
        entries: entries,
        replacingKey: key,
        with: bytes
      )
      if projected > Self.maxFileBytes {
        throw AppStorageError.storageLimitExceeded(bytes: projected, limit: Self.maxFileBytes)
      }
      entries[key] = bytes
      return true
    }
  }

  public func removeAll() throws {
    let fileExistsOnDisk =
      AppStorageValidation.isValidPath(filePath)
      && FileManager.default.fileExists(atPath: filePath)
    try updateEntries { entries in
      guard !entries.isEmpty || fileExistsOnDisk else { return false }
      entries.removeAll(keepingCapacity: false)
      return true
    }
  }

  public func flush() throws {
    try performLockedFlush(timer: nil)
  }

  private func updateEntries(_ change: (inout [String: [UInt8]]) throws -> Bool) throws {
    let result = try state.withLock { current -> (changed: Bool, previous: Task<Void, Never>?) in
      guard try change(&current.entries) else { return (false, nil) }
      let previous = current.timer
      let effects = current.flush.send(.changed(debounced: debounceMs > 0))
      if case .one(.schedule(let attempt)) = effects {
        current.timer = makeTimer(attempt)
      }
      return (true, previous)
    }
    result.previous?.cancel()
    if result.changed && debounceMs == 0 { try flush() }
  }

  private func makeTimer(_ attempt: Attempt) -> Task<Void, Never> {
    let delayMs = debounceMs
    // Inheriting the task-local environment could retain this provider until the timer fires.
    return Task.detached(priority: .utility) { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(delayMs))
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      do {
        try self.performLockedFlush(timer: attempt)
      } catch {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Debounced AppStorage flush failed",
          metadata: ["path": self.filePath, "error": "\(error)"]
        )
      }
    }
  }

  // Validate the timer only after acquiring ioLock: it may have been superseded while waiting.
  private func takeSnapshot(timer: Attempt?) -> Snapshot? {
    state.withLock { current in
      guard case .one(.write(let attempt)) = current.flush.send(.flush(timer: timer)) else {
        return nil
      }
      let pending = current.timer
      current.timer = nil
      return Snapshot(
        attempt: attempt, entries: current.entries, timerToCancel: timer == nil ? pending : nil
      )
    }
  }

  private func performLockedFlush(timer: Attempt?) throws {
    try ioLock.withLock { _ in
      while let snapshot = takeSnapshot(timer: timer) {
        snapshot.timerToCancel?.cancel()
        do {
          let encoded = try Self.encodeStorePayload(snapshot.entries)
          try AtomicPreferencesFileIO.atomicWrite(encoded, to: filePath)
        } catch {
          state.withLock { current in
            _ = current.flush.send(.finished(snapshot.attempt, persisted: false))
          }
          throw error
        }
        let finished = state.withLock { current in
          current.diskFlushCount &+= 1
          current.flush.send(.finished(snapshot.attempt, persisted: true))
          return current.flush.state == .clean
        }
        // Explicit flush drains concurrent mutations. A timer may write only its own batch.
        if finished || timer != nil { return }
      }
    }
  }
}

extension FileAppStorageProvider {
  internal static func projectedEncodedByteCount(
    entries: [String: [UInt8]],
    replacingKey targetKey: String,
    with replacement: [UInt8]?
  ) -> Int {
    var total = 2
    var count = 0
    var replacedExisting = false
    for (key, value) in entries {
      let effectiveValue: [UInt8]?
      if key == targetKey {
        replacedExisting = true
        effectiveValue = replacement
      } else {
        effectiveValue = value
      }
      guard let effectiveValue else { continue }
      if count > 0 { total += 1 }
      count += 1
      total += Self.encodedEntryByteCount(key: key, rawByteCount: effectiveValue.count)
      if total > Self.maxFileBytes { return total }
    }
    if !replacedExisting, let replacement {
      if count > 0 { total += 1 }
      total += Self.encodedEntryByteCount(key: targetKey, rawByteCount: replacement.count)
    }
    return total
  }

  private static func encodedEntryByteCount(key: String, rawByteCount: Int) -> Int {
    guard rawByteCount <= Self.maxFileBytes else { return Self.maxFileBytes + 1 }
    let base64Bytes = rawByteCount == 0 ? 0 : ((rawByteCount + 2) / 3) * 4
    return 2 + Self.jsonEscapedUTF8ByteCount(key) + 1 + 2 + base64Bytes
  }

  private static func jsonEscapedUTF8ByteCount(_ text: String) -> Int {
    var count = 0
    for byte in text.utf8 {
      switch byte {
      case 0x22, 0x5C, 0x08, 0x09, 0x0A, 0x0C, 0x0D:
        count += 2
      case 0x00..<0x20:
        count += 6
      default:
        count += 1
      }
    }
    return count
  }

  private static func encodeStorePayload(_ entries: [String: [UInt8]]) throws -> Data {
    var map: [String: String] = [:]
    map.reserveCapacity(entries.count)
    for (key, bytes) in entries {
      map[key] = Data(bytes).base64EncodedString()
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(map)
    if data.count > Self.maxFileBytes {
      throw AppStorageError.storageLimitExceeded(bytes: data.count, limit: Self.maxFileBytes)
    }
    return data
  }

  private static func loadInitialEntries(from path: String) -> [String: [UInt8]] {
    do {
      let bytes = try BoundedFileIO.readAll(at: path, maxBytes: Self.maxFileBytes)
      return decodeInitialMap(Data(bytes), path: path)
    } catch {
      if error.isMissingPath { return [:] }
      if case .fileTooLarge(_, let size) = error {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Preferences file exceeds 8 MiB limit; quarantining and starting clean",
          metadata: ["path": path, "bytes": "\(size)"]
        )
        AtomicPreferencesFileIO.quarantineCorruptFile(at: path)
      } else {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Preferences file unreadable; leaving path untouched",
          metadata: ["path": path, "reason": error.description]
        )
      }
      return [:]
    }
  }

  private static func decodeInitialMap(_ data: Data, path: String) -> [String: [UInt8]] {
    guard !data.isEmpty else { return [:] }
    let decodedMap: [String: String]
    do {
      decodedMap = try JSONDecoder().decode([String: String].self, from: data)
    } catch {
      SerenaLogging.logWarning(
        component: "appstorage",
        "Corrupt preferences JSON detected; quarantining and starting clean",
        metadata: ["path": path, "error": "\(error)"]
      )
      AtomicPreferencesFileIO.quarantineCorruptFile(at: path)
      return [:]
    }
    var result: [String: [UInt8]] = [:]
    result.reserveCapacity(decodedMap.count)
    for (key, b64) in decodedMap {
      guard AppStorageValidation.isValidKey(key) else {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Skipping invalid key in preferences JSON",
          metadata: ["path": path]
        )
        continue
      }
      guard let decoded = Data(base64Encoded: b64) else {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Skipping corrupt base64 entry in preferences JSON",
          metadata: ["path": path, "key": key]
        )
        continue
      }
      result[key] = Array(decoded)
    }
    return result
  }

  private static func joinPath(directory: String, fileName: String) -> String {
    guard !directory.isEmpty else { return fileName }
    #if os(Windows)
      let sep = "\\"
    #else
      let sep = "/"
    #endif
    if directory.hasSuffix("/") || directory.hasSuffix("\\") {
      return "\(directory)\(fileName)"
    }
    return "\(directory)\(sep)\(fileName)"
  }
}
