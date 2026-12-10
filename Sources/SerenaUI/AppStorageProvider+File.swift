public import SerenaCore
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// `@safe` leaf isolating POSIX and Win32 atomic file replacement and cleanup syscalls.
@safe
internal enum AtomicPreferencesFileIO {
  private static let tempCounter = Mutex<UInt64>(0)

  internal static func readBoundedFile(
    at path: String,
    maxBytes: Int
  ) -> CoreBoundedFileReadResult {
    CoreBoundedFileIO.readRegularFile(at: path, maxBytes: maxBytes)
  }

  internal static func atomicWrite(_ data: Data, to targetPath: String) throws {
    guard AppStorageValidation.isValidPath(targetPath) else {
      throw AppStorageError.invalidPath(targetPath)
    }
    try ensureParentDirectory(for: targetPath)
    let tempPath = makeTemporaryPath(for: targetPath)
    do {
      try data.write(to: URL(fileURLWithPath: tempPath), options: [])
    } catch {
      removeFileBestEffort(at: tempPath)
      throw AppStorageError.ioFailure(operation: "write", path: tempPath, reason: "\(error)")
    }
    try atomicReplace(tempPath: tempPath, targetPath: targetPath)
  }

  internal static func quarantineCorruptFile(at path: String) {
    guard AppStorageValidation.isValidPath(path) else { return }
    let corruptPath = "\(path).corrupt"
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { src in
        corruptPath.withCString { dst in
          unsafe rename(src, dst)
        }
      }
    #elseif os(Windows)
      _ = path.withCString(encodedAs: UTF16.self) { srcWide in
        corruptPath.withCString(encodedAs: UTF16.self) { dstWide in
          unsafe MoveFileExW(srcWide, dstWide, DWORD(MOVEFILE_REPLACE_EXISTING))
        }
      }
    #else
      try? FileManager.default.removeItem(atPath: corruptPath)
      try? FileManager.default.moveItem(atPath: path, toPath: corruptPath)
    #endif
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

  private static func atomicReplace(tempPath: String, targetPath: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = tempPath.withCString { cPath in unsafe chmod(cPath, 0o600) }
      let rc: Int32 = tempPath.withCString { src in
        targetPath.withCString { dst in
          unsafe rename(src, dst)
        }
      }
      if rc != 0 {
        let code = errno
        removeFileBestEffort(at: tempPath)
        throw AppStorageError.ioFailure(
          operation: "rename", path: targetPath, reason: "errno \(code)"
        )
      }
    #elseif os(Windows)
      let moved: Bool = tempPath.withCString(encodedAs: UTF16.self) { srcWide in
        targetPath.withCString(encodedAs: UTF16.self) { dstWide in
          unsafe MoveFileExW(
            srcWide,
            dstWide,
            DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)
          )
        }
      }
      if !moved {
        let code = GetLastError()
        removeFileBestEffort(at: tempPath)
        throw AppStorageError.ioFailure(
          operation: "MoveFileExW", path: targetPath, reason: "win32 error \(code)"
        )
      }
    #else
      do {
        if FileManager.default.fileExists(atPath: targetPath) {
          try FileManager.default.removeItem(atPath: targetPath)
        }
        try FileManager.default.moveItem(atPath: tempPath, toPath: targetPath)
      } catch {
        removeFileBestEffort(at: tempPath)
        throw AppStorageError.ioFailure(
          operation: "replace", path: targetPath, reason: "\(error)"
        )
      }
    #endif
  }

  private static func removeFileBestEffort(at path: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { cPath in unsafe unlink(cPath) }
    #elseif os(Windows)
      _ = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe DeleteFileW(wide)
      }
    #else
      try? FileManager.default.removeItem(atPath: path)
    #endif
  }

  private static func makeTemporaryPath(for targetPath: String) -> String {
    let seq = tempCounter.withLock { current -> UInt64 in
      current &+= 1
      return current
    }
    let pid = currentPID()
    let rand = UInt32.random(in: 100_000...999_999)
    return "\(targetPath).tmp-\(pid)-\(seq)-\(rand)"
  }

  private static func currentPID() -> Int32 {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return Int32(getpid())
    #elseif os(Windows)
      return Int32(truncatingIfNeeded: GetCurrentProcessId())
    #else
      return Int32(ProcessInfo.processInfo.processIdentifier)
    #endif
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
    var dirty: Bool = false
    var generation: UInt64 = 0
    var flushedGeneration: UInt64 = 0
    var diskFlushCount: Int = 0
    var pendingFlushTask: Task<Void, Never>?
  }

  private enum SaveDecision: Sendable {
    case unchanged
    case limitExceeded(Int)
    case flushNow(Task<Void, Never>?)
    case debounced(Task<Void, Never>?)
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
    let pending = state.withLock { current -> Task<Void, Never>? in
      let task = current.pendingFlushTask
      current.pendingFlushTask = nil
      return task
    }
    pending?.cancel()
    let needsFlush = state.withLock { $0.dirty || $0.generation != $0.flushedGeneration }
    if needsFlush {
      try? performLockedFlush()
    }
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
    state.withLock { $0.dirty || $0.generation != $0.flushedGeneration }
  }

  public func loadRaw(forKey key: String) -> [UInt8]? {
    guard AppStorageValidation.isValidKey(key) else { return nil }
    return state.withLock { $0.entries[key] }
  }

  public func saveRaw(_ bytes: [UInt8]?, forKey key: String) throws {
    try AppStorageValidation.validateKey(key)
    let decision = state.withLock { current -> SaveDecision in
      if current.entries[key] == bytes {
        return .unchanged
      }
      let projected = Self.projectedEncodedByteCount(
        entries: current.entries,
        replacingKey: key,
        with: bytes
      )
      if projected > Self.maxFileBytes {
        return .limitExceeded(projected)
      }
      if let bytes {
        current.entries[key] = bytes
      } else {
        current.entries.removeValue(forKey: key)
      }
      return markDirtyAndSchedule(&current)
    }
    switch decision {
    case .unchanged:
      return
    case .limitExceeded(let bytes):
      throw AppStorageError.storageLimitExceeded(bytes: bytes, limit: Self.maxFileBytes)
    case .flushNow(let oldTask):
      oldTask?.cancel()
      try flush()
    case .debounced(let oldTask):
      oldTask?.cancel()
    }
  }

  public func removeAll() throws {
    let fileExistsOnDisk =
      AppStorageValidation.isValidPath(filePath)
      && FileManager.default.fileExists(atPath: filePath)
    let decision = state.withLock { current -> SaveDecision in
      guard !current.entries.isEmpty || fileExistsOnDisk else {
        return .unchanged
      }
      current.entries.removeAll(keepingCapacity: false)
      return markDirtyAndSchedule(&current)
    }
    switch decision {
    case .flushNow(let oldTask):
      oldTask?.cancel()
      try flush()
    case .debounced(let oldTask):
      oldTask?.cancel()
    case .unchanged, .limitExceeded:
      return
    }
  }

  public func flush() throws {
    let previousTask = state.withLock { current -> Task<Void, Never>? in
      let task = current.pendingFlushTask
      current.pendingFlushTask = nil
      return task
    }
    previousTask?.cancel()
    try performLockedFlush()
  }

  private func markDirtyAndSchedule(_ current: inout State) -> SaveDecision {
    current.generation &+= 1
    current.dirty = true
    let oldTask = current.pendingFlushTask
    current.pendingFlushTask = nil
    if debounceMs == 0 {
      return .flushNow(oldTask)
    }
    let delayMs = debounceMs
    current.pendingFlushTask = Task.detached(priority: .utility) { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(delayMs))
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      do {
        try self.performLockedFlush()
      } catch {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Debounced AppStorage flush failed",
          metadata: ["path": self.filePath, "error": "\(error)"]
        )
      }
    }
    return .debounced(oldTask)
  }

  private func performLockedFlush() throws {
    try ioLock.withLock { _ in
      while true {
        let snapshot: (generation: UInt64, entries: [String: [UInt8]])? = state.withLock {
          current in
          guard current.dirty || current.generation != current.flushedGeneration else {
            return nil
          }
          return (current.generation, current.entries)
        }
        guard let snapshot else { return }

        let encoded = try Self.encodeStorePayload(snapshot.entries)
        try AtomicPreferencesFileIO.atomicWrite(encoded, to: filePath)

        let finished = state.withLock { current -> Bool in
          current.diskFlushCount &+= 1
          current.flushedGeneration = snapshot.generation
          if current.generation == snapshot.generation {
            current.dirty = false
            return true
          }
          return false
        }
        if finished { return }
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
    switch AtomicPreferencesFileIO.readBoundedFile(at: path, maxBytes: Self.maxFileBytes) {
    case .missing:
      return [:]
    case .oversized(let size):
      SerenaLogging.logWarning(
        component: "appstorage",
        "Preferences file exceeds 8 MiB limit; quarantining and starting clean",
        metadata: ["path": path, "bytes": "\(size)"]
      )
      AtomicPreferencesFileIO.quarantineCorruptFile(at: path)
      return [:]
    case .unreadable(let reason):
      SerenaLogging.logWarning(
        component: "appstorage",
        "Preferences file unreadable; quarantining and starting clean",
        metadata: ["path": path, "reason": reason]
      )
      AtomicPreferencesFileIO.quarantineCorruptFile(at: path)
      return [:]
    case .ok(let bytes):
      return decodeInitialMap(Data(bytes), path: path)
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
