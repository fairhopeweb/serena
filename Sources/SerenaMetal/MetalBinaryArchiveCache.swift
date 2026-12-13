import SerenaCore
import SerenaRender
import Synchronization

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

/// Origin of the compiled `MTLLibrary` loaded by `MetalContext`.
@frozen
package enum MetalLibrarySource: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case precompiledMetallib = 0
  case runtimeMSL = 1
  case processCache = 2
}

/// Startup telemetry recorded during `MetalContext` initialization.
package struct MetalStartupMetrics: Sendable, Equatable {
  package let librarySource: MetalLibrarySource
  package let binaryArchiveLoaded: Bool
  package let binaryArchivePath: String?
  package let libraryLoadMs: Double
  package let archiveLoadMs: Double

  package init(
    librarySource: MetalLibrarySource,
    binaryArchiveLoaded: Bool,
    binaryArchivePath: String?,
    libraryLoadMs: Double,
    archiveLoadMs: Double
  ) {
    self.librarySource = librarySource
    self.binaryArchiveLoaded = binaryArchiveLoaded
    self.binaryArchivePath = binaryArchivePath
    self.libraryLoadMs = GPUSubmitTimings.sanitizeDuration(libraryLoadMs)
    self.archiveLoadMs = GPUSubmitTimings.sanitizeDuration(archiveLoadMs)
  }
}

/// Persistent on-disk `MTLBinaryArchive` manager keyed by `(device.name, osVersion, mslHash)` with
/// background serialization and atomic publication via a temporary file and `rename`.
@safe
internal final class MetalBinaryArchiveCache: Sendable {
  private static let flushCounter = Atomic<UInt64>(0)
  private static let maxRecordedDescriptors = 64

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    // NSCopying does not express a disconnected result. Only a distinct, archive-free copy
    // enters the cache, and all subsequent access is confined to the state mutex.
    @safe
    private struct DescriptorSnapshot: @unchecked Sendable {
      let raw: MTLRenderPipelineDescriptor

      init?(copying descriptor: MTLRenderPipelineDescriptor) {
        guard let copy = descriptor.copy() as? MTLRenderPipelineDescriptor, copy !== descriptor
        else { return nil }
        copy.binaryArchives = nil
        raw = copy
      }
    }
  #endif

  private struct State {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      var archive: (any MTLBinaryArchive)?
      var pendingDescriptors: [(key: String, descriptor: DescriptorSnapshot)] = []
      var recordedDescriptors: [(key: String, descriptor: DescriptorSnapshot)] = []
      var recordedKeys: Set<String> = []
    #endif
    var hasEntries = false
    var hitCount = 0
    var missCount = 0
    var flush = StateMachineRunner<MetalArchiveFlushMachine>(initialState: .clean)
    var timer: Task<Void, Never>?
  }

  internal var stats: (hitCount: Int, missCount: Int) {
    state.withLock { ($0.hitCount, $0.missCount) }
  }

  let loadedFromDisk: Bool
  let archivePath: String?
  let loadDurationMs: Double
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private let device: any MTLDevice
  #endif
  private let archiveURL: URL?
  private let state: Mutex<State>
  private let flushLock = Mutex(())

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    init(
      device: any MTLDevice,
      mslHash: UInt64,
      archiveDirectory: String?,
      disableBinaryArchive: Bool,
      environment: [String: String]? = nil
    ) {
      let start = GPUClock.now()
      self.device = device
      if Self.isArchiveDisabled(explicitFlag: disableBinaryArchive, environment: environment) {
        self.loadedFromDisk = false
        self.archivePath = nil
        self.archiveURL = nil
        self.loadDurationMs = GPUClock.elapsedMs(since: start)
        self.state = Mutex<State>(State())
        return
      }

      guard
        let cacheDir = Self.resolveCacheDirectory(
          override: archiveDirectory, environment: environment
        )
      else {
        self.loadedFromDisk = false
        self.archivePath = nil
        self.archiveURL = nil
        self.loadDurationMs = GPUClock.elapsedMs(since: start)
        self.state = Mutex<State>(State())
        return
      }

      let filename = Self.archiveFilename(
        deviceName: device.name,
        osVersion: Self.osVersionIdentifier(),
        mslHash: mslHash
      )
      let url = cacheDir.appendingPathComponent(filename)
      let opened = Self.openOrCreateArchive(device: device, url: url)

      var initialState = State()
      initialState.archive = opened.archive
      initialState.hasEntries = opened.loadedFromDisk

      self.loadedFromDisk = opened.loadedFromDisk
      self.archivePath = opened.archive != nil ? url.path : nil
      self.archiveURL = opened.archive != nil ? url : nil
      self.loadDurationMs = GPUClock.elapsedMs(since: start)
      self.state = Mutex<State>(initialState)
    }

    /// Attach the archive only to a private snapshot, never to the caller’s descriptor.
    func tryMakePipelineFromArchive(
      device: any MTLDevice,
      key: String,
      descriptor: MTLRenderPipelineDescriptor
    ) -> (any MTLRenderPipelineState)? {
      state.withLock { s in
        guard let archive = s.archive else { return nil }
        guard s.hasEntries, let snapshot = DescriptorSnapshot(copying: descriptor) else {
          s.missCount &+= 1
          return nil
        }
        snapshot.raw.binaryArchives = [archive]
        if let hit = try? unsafe device.makeRenderPipelineState(
          descriptor: snapshot.raw,
          options: .failOnBinaryArchiveMiss,
          reflection: nil
        ) {
          s.hitCount &+= 1
          snapshot.raw.binaryArchives = nil
          Self.rememberDescriptor(key: key, descriptor: snapshot, in: &s)
          return hit
        }
        s.missCount &+= 1
        return nil
      }
    }

    /// Queues a snapshot for background persistence. Archive updates and serialization share
    /// the state mutex with lookups and enqueueing.
    func recordMissedPipeline(key: String, descriptor: MTLRenderPipelineDescriptor) {
      guard archiveURL != nil, let snapshot = DescriptorSnapshot(copying: descriptor) else {
        return
      }
      state.withLock { s in
        guard s.archive != nil else { return }
        Self.rememberDescriptor(key: key, descriptor: snapshot, in: &s)
        if !s.pendingDescriptors.contains(where: { $0.key == key }) {
          s.pendingDescriptors.append((key: key, descriptor: snapshot))
        }
        guard case .one(.schedule(let attempt)) = s.flush.send(.missedPipeline) else { return }
        s.timer = Task(priority: .utility) { [weak self] in
          do {
            try await Task.sleep(for: .milliseconds(25))
          } catch {
            return
          }
          self?.flushPendingSync(timer: attempt)
        }
      }
    }

    /// A synchronous flush supersedes the timer. Only one writer may serialize and rename at a
    /// time, but producers can enqueue another batch while the file is being published.
    @discardableResult
    func flushPendingSync(timer: Attempt? = nil) -> Bool {
      guard let destinationURL = archiveURL else { return false }
      return flushLock.withLock { _ in
        let attempt = state.withLock { s -> Attempt? in
          guard case .one(.publish(let attempt)) = s.flush.send(.flush(timer)) else { return nil }
          if timer == nil { s.timer?.cancel() }
          s.timer = nil
          return attempt
        }
        guard let attempt else { return false }
        let wrote = publish(to: destinationURL)
        state.withLock { s in
          _ = s.flush.send(.finished(attempt, persisted: wrote))
        }
        return wrote
      }
    }

    private func publish(to destinationURL: URL) -> Bool {
      let parentDir = destinationURL.deletingLastPathComponent()
      do {
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
      } catch {
        return false
      }
      let token = Self.flushCounter.wrappingAdd(1, ordering: .relaxed).newValue
      let pid = ProcessInfo.processInfo.processIdentifier
      let rand = UInt32.random(in: 0...UInt32.max)
      let tempName = ".\(destinationURL.lastPathComponent).tmp-\(pid)-\(token)-\(rand)"
      let tempURL = parentDir.appendingPathComponent(tempName)
      guard drainAndSerialize(to: tempURL) else { return false }
      guard Self.atomicRename(from: tempURL.path, to: destinationURL.path) else {
        try? FileManager.default.removeItem(at: tempURL)
        return false
      }
      return true
    }

    private func drainAndSerialize(to tempURL: URL) -> Bool {
      state.withLock { s in
        guard let archive = s.archive else { return false }
        for item in s.pendingDescriptors {
          if (try? archive.addRenderPipelineFunctions(descriptor: item.descriptor.raw)) != nil {
            s.hasEntries = true
          }
        }
        guard s.hasEntries else { return false }
        do {
          try archive.serialize(to: tempURL)
          s.pendingDescriptors.removeAll(keepingCapacity: true)
          return true
        } catch {
          try? FileManager.default.removeItem(at: tempURL)
          return rebuildAndSerialize(state: &s, to: tempURL)
        }
      }
    }

    private func rebuildAndSerialize(
      state s: inout State,
      to tempURL: URL
    ) -> Bool {
      guard !s.recordedDescriptors.isEmpty,
        let fresh = try? device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
      else {
        return false
      }
      var rebuiltCount = 0
      for item in s.recordedDescriptors {
        if (try? fresh.addRenderPipelineFunctions(descriptor: item.descriptor.raw)) != nil {
          rebuiltCount += 1
        }
      }
      guard rebuiltCount > 0 else { return false }
      do {
        try fresh.serialize(to: tempURL)
        s.archive = fresh
        s.hasEntries = true
        s.pendingDescriptors.removeAll(keepingCapacity: true)
        return true
      } catch {
        try? FileManager.default.removeItem(at: tempURL)
        return false
      }
    }

    private static func rememberDescriptor(
      key: String,
      descriptor: DescriptorSnapshot,
      in s: inout State
    ) {
      if s.recordedKeys.contains(key) { return }
      if s.recordedDescriptors.count >= maxRecordedDescriptors {
        let evicted = s.recordedDescriptors.removeFirst()
        s.recordedKeys.remove(evicted.key)
      }
      s.recordedDescriptors.append((key: key, descriptor: descriptor))
      s.recordedKeys.insert(key)
    }

    private static func openOrCreateArchive(
      device: any MTLDevice,
      url: URL
    ) -> (archive: (any MTLBinaryArchive)?, loadedFromDisk: Bool) {
      let fm = FileManager.default
      if fm.fileExists(atPath: url.path) {
        let descriptor = MTLBinaryArchiveDescriptor()
        descriptor.url = url
        if let existing = try? device.makeBinaryArchive(descriptor: descriptor) {
          return (existing, true)
        }
        try? fm.removeItem(at: url)
        SerenaLogging.logWarning(
          component: "metal",
          "Could not load the cached Metal binary archive; attempting to rebuild it"
        )
      }
      let emptyDescriptor = MTLBinaryArchiveDescriptor()
      let fresh = try? device.makeBinaryArchive(descriptor: emptyDescriptor)
      return (fresh, false)
    }
  #else
    init(
      mslHash: UInt64,
      archiveDirectory: String?,
      disableBinaryArchive: Bool,
      environment: [String: String]
    ) {
      _ = mslHash
      _ = archiveDirectory
      _ = disableBinaryArchive
      _ = environment
      self.loadedFromDisk = false
      self.archivePath = nil
      self.archiveURL = nil
      self.loadDurationMs = 0.0
      self.state = Mutex<State>(State())
    }

    @discardableResult
    func flushPendingSync() -> Bool {
      false
    }
  #endif
}

// MARK: - Cross-Platform Keying, Path Resolution, Sidecar Validation, & Atomic Rename

extension MetalBinaryArchiveCache {
  internal static func formatHex64(_ value: UInt64) -> String {
    let raw = String(value, radix: 16, uppercase: false)
    if raw.count >= 16 { return raw }
    return String(repeating: "0", count: 16 - raw.count) + raw
  }

  internal static func sanitizeKeyComponent(_ raw: String, maxLength: Int = 48) -> String {
    var out = ""
    out.reserveCapacity(min(raw.utf8.count, maxLength))
    var prevUnderscore = false
    for byte in raw.utf8 {
      let isAlphaNum =
        (byte >= 48 && byte <= 57)
        || (byte >= 65 && byte <= 90)
        || (byte >= 97 && byte <= 122)
      let isAllowedPunct = byte == 45 || byte == 46 || byte == 95
      if isAlphaNum || isAllowedPunct {
        let lower = (byte >= 65 && byte <= 90) ? (byte + 32) : byte
        out.append(Character(UnicodeScalar(lower)))
        prevUnderscore = byte == 95
      } else if !prevUnderscore && !out.isEmpty {
        out.append("_")
        prevUnderscore = true
      }
      if out.count >= maxLength { break }
    }
    while out.last == "_" || out.last == "." || out.last == "-" {
      out.removeLast()
    }
    return out.isEmpty ? "unknown" : out
  }

  internal static func osVersionIdentifier() -> String {
    #if canImport(Darwin)
      return ProcessInfo.processInfo.operatingSystemVersionString
    #else
      return "non-darwin"
    #endif
  }

  internal static func archiveFilename(
    deviceName: String,
    osVersion: String,
    mslHash: UInt64
  ) -> String {
    let dev = sanitizeKeyComponent(deviceName, maxLength: 36)
    let os = sanitizeKeyComponent(osVersion, maxLength: 36)
    let hashHex = formatHex64(mslHash)
    return "serena-\(dev)-\(os)-\(hashHex).binarchive"
  }

  internal static func isArchiveDisabled(
    explicitFlag: Bool,
    environment: [String: String]? = nil
  ) -> Bool {
    if explicitFlag { return true }
    if let environment {
      guard let raw = trimmedEnvValue("SERENA_DISABLE_METAL_ARCHIVE", in: environment) else {
        return false
      }
      let lowered = raw.lowercasedASCII()
      return lowered == "1" || lowered == "true" || lowered == "yes"
    }
    return SerenaConfiguration.bool(forKey: "SERENA_DISABLE_METAL_ARCHIVE", default: false)
  }

  internal static func resolveCacheDirectory(
    override: String?,
    environment: [String: String]? = nil
  ) -> URL? {
    if let explicit = trimmedNonEmpty(override) {
      return URL(fileURLWithPath: explicit, isDirectory: true)
    }
    if let custom = trimmedEnvValue("SERENA_METAL_CACHE_DIR", in: environment) {
      return URL(fileURLWithPath: custom, isDirectory: true)
    }
    if let xdg = trimmedEnvValue("XDG_CACHE_HOME", in: environment) {
      return URL(fileURLWithPath: xdg, isDirectory: true)
        .appendingPathComponent("serena", isDirectory: true)
        .appendingPathComponent("metal", isDirectory: true)
    }
    if let home = trimmedEnvValue("HOME", in: environment) {
      return URL(fileURLWithPath: home, isDirectory: true)
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Caches", isDirectory: true)
        .appendingPathComponent("dev.serena.metal", isDirectory: true)
    }
    return FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-metal-cache", isDirectory: true)
  }

  internal static func trimmedEnvValue(
    _ key: String,
    in environment: [String: String]? = nil
  ) -> String? {
    if let environment {
      return trimmedNonEmpty(environment[key])
    }
    return trimmedNonEmpty(SerenaConfiguration.environmentVariable(key))
  }

  internal static func trimmedNonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingASCIIWhitespace()
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func atomicRename(from sourcePath: String, to destinationPath: String) -> Bool {
    #if canImport(Darwin)
      return sourcePath.withCString { src in
        destinationPath.withCString { dst in
          unsafe Darwin.rename(src, dst) == 0
        }
      }
    #elseif canImport(Glibc)
      return sourcePath.withCString { src in
        destinationPath.withCString { dst in
          unsafe Glibc.rename(src, dst) == 0
        }
      }
    #elseif canImport(Musl)
      return sourcePath.withCString { src in
        destinationPath.withCString { dst in
          unsafe Musl.rename(src, dst) == 0
        }
      }
    #else
      do {
        if FileManager.default.fileExists(atPath: destinationPath) {
          try FileManager.default.removeItem(atPath: destinationPath)
        }
        try FileManager.default.moveItem(atPath: sourcePath, toPath: destinationPath)
        return true
      } catch {
        return false
      }
    #endif
  }
}
