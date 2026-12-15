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
  /// Directory containing this device and library’s pipeline archives.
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

/// Each pipeline specialization owns one immutable archive. Re-serializing an archive with
/// multiple specializations of the same function can yield a hit for the wrong constants.
@safe
internal final class MetalBinaryArchiveCache: Sendable {
  internal static let capacity = 64

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    // NSCopying does not express a disconnected result. Only a distinct, archive-free copy
    // enters the queue. A single writer has exclusive access after draining the queue.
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
      var pending: [String: DescriptorSnapshot] = [:]
    #endif
    var hitCount = 0
    var missCount = 0
    var flush = StateMachineRunner<MetalArchiveFlushMachine>(initialState: .clean)
    var timer: Task<Void, Never>?
  }

  internal var stats: (hitCount: Int, missCount: Int) {
    state.withLock { ($0.hitCount, $0.missCount) }
  }

  let loadedFromDisk: Bool
  var archivePath: String? { directory?.path }
  let loadDurationMs: Double
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private let device: any MTLDevice
  #endif
  private let directory: URL?
  private let state = Mutex(State())

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    init(
      device: any MTLDevice,
      mslHash: UInt64,
      libraryID: String,
      archiveDirectory: String?,
      disableBinaryArchive: Bool,
      environment: [String: String]? = nil
    ) {
      let start = GPUClock.now()
      self.device = device
      guard !Self.isArchiveDisabled(explicitFlag: disableBinaryArchive, environment: environment),
        let cacheDir = Self.resolveCacheDirectory(
          override: archiveDirectory, environment: environment
        )
      else {
        self.loadedFromDisk = false
        self.directory = nil
        self.loadDurationMs = GPUClock.elapsedMs(since: start)
        return
      }

      let name = Self.archiveDirectoryName(
        deviceName: device.name, osVersion: Self.osVersionIdentifier(),
        mslHash: mslHash, libraryID: libraryID
      )
      let directory = cacheDir.appendingPathComponent(name, isDirectory: true)
      self.directory = directory
      // Validate one file for startup telemetry. Open individual archives only as needed,
      // releasing them once the pipeline cache owns the resulting pipeline state.
      let files = Self.entries(in: directory).prefix(Self.capacity)
      self.loadedFromDisk =
        !files.isEmpty
        && MetalArchiveDriver.reader.run {
          files.contains { Self.open(device: device, url: $0) != nil }
        } == true
      self.loadDurationMs = GPUClock.elapsedMs(since: start)
    }

    /// Attach the archive only to a private snapshot, never to the caller’s descriptor.
    func tryMakePipelineFromArchive(
      key: String,
      descriptor: MTLRenderPipelineDescriptor
    ) -> (any MTLRenderPipelineState)? {
      guard let directory else { return nil }
      let url = directory.appendingPathComponent(Self.filename(for: key))
      guard FileManager.default.fileExists(atPath: url.path),
        let snapshot = DescriptorSnapshot(copying: descriptor)
      else {
        state.withLock { $0.missCount &+= 1 }
        return nil
      }
      let hit: (any MTLRenderPipelineState)? = MetalArchiveDriver.reader.run { [device] in
        guard let archive = Self.open(device: device, url: url) else { return nil }
        snapshot.raw.binaryArchives = [archive]
        return try? unsafe device.makeRenderPipelineState(
          descriptor: snapshot.raw, options: .failOnBinaryArchiveMiss, reflection: nil
        )
      }
      state.withLock { s in
        if hit != nil {
          s.hitCount &+= 1
        } else {
          s.missCount &+= 1
        }
      }
      return hit
    }

    private static func open(device: any MTLDevice, url: URL) -> (any MTLBinaryArchive)? {
      let descriptor = MTLBinaryArchiveDescriptor()
      descriptor.url = url
      // A failed read is a miss. Only a successful atomic publication replaces this path.
      return try? device.makeBinaryArchive(descriptor: descriptor)
    }

    /// Queues a detached descriptor for background persistence.
    func recordMissedPipeline(key: String, descriptor: MTLRenderPipelineDescriptor) {
      guard directory != nil, let snapshot = DescriptorSnapshot(copying: descriptor) else {
        return
      }
      let name = Self.filename(for: key)
      state.withLock { s in
        guard s.pending.count < Self.capacity || s.pending[name] != nil else { return }
        s.pending[name] = snapshot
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

    /// A synchronous flush supersedes the timer. Producers can enqueue another batch while
    /// the writer serializes to private temporary files and publishes each one atomically.
    @discardableResult
    func flushPendingSync(timer: Attempt? = nil, duringShutdown: Bool = false) -> Bool {
      guard let directory, state.withLock({ $0.flush.state != .clean }) else { return false }
      // Keep the entire transaction on the same lane, including any late completion.
      // A caller timing out cannot return a descriptor still in use to the pending batch.
      let wait = duringShutdown || timer != nil ? 100 : nil
      let published = MetalArchiveDriver.writer.run(maxWaitMs: wait) { [self] in
        var batch: [String: DescriptorSnapshot] = [:]
        let attempt = state.withLock { s -> Attempt? in
          guard case .one(.publish(let attempt)) = s.flush.send(.flush(timer)) else { return nil }
          if timer == nil { s.timer?.cancel() }
          s.timer = nil
          swap(&s.pending, &batch)
          return attempt
        }
        guard let attempt else { return false }
        let failed = publish(batch, in: directory)
        state.withLock { s in
          for (name, snapshot) in failed where s.pending.count < Self.capacity {
            if s.pending[name] == nil { s.pending[name] = snapshot }
          }
          _ = s.flush.send(.finished(attempt, persisted: failed.isEmpty))
        }
        return failed.isEmpty
      }
      if published == nil, let timer {
        state.withLock { s in
          if s.flush.state == .scheduled(timer) { s.timer = nil }
          s.flush.send(.deferred(timer))
        }
      }
      return published == true
    }

    private func publish(
      _ batch: [String: DescriptorSnapshot], in directory: URL
    ) -> [String: DescriptorSnapshot] {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      } catch {
        return batch
      }
      var failed: [String: DescriptorSnapshot] = [:]
      for (name, snapshot) in batch {
        let destination = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
          let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
          try archive.addRenderPipelineFunctions(descriptor: snapshot.raw)
          try archive.serialize(to: temporary)
          if !Self.atomicRename(from: temporary.path, to: destination.path) {
            failed[name] = snapshot
          }
        } catch {
          failed[name] = snapshot
        }
      }
      Self.trim(directory)
      return failed
    }

    private static func filename(for key: String) -> String {
      formatHex64(MetalLibraryCacheKey.fnv1a64(key)) + ".binarchive"
    }

    private static func entries(in directory: URL) -> [URL] {
      guard
        let files = try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
      else { return [] }
      return files.filter { url in
        let key = url.deletingPathExtension().lastPathComponent
        return url.pathExtension == "binarchive" && key.count == 16 && key.allSatisfy(\.isHexDigit)
      }
    }

    private static func trim(_ directory: URL) {
      let files = entries(in: directory)
      guard files.count > capacity else { return }
      let dated = files.compactMap { url -> (url: URL, date: Date)? in
        guard
          let info = try? url.resourceValues(forKeys: [
            .contentModificationDateKey,
            .isRegularFileKey,
          ]), info.isRegularFile == true, let date = info.contentModificationDate
        else { return nil }
        return (url, date)
      }
      for file in dated.sorted(by: { $0.date > $1.date }).dropFirst(capacity) {
        try? FileManager.default.removeItem(at: file.url)
      }
    }
  #else
    @discardableResult
    func flushPendingSync(duringShutdown: Bool = false) -> Bool {
      false
    }

    private init() {
      self.loadedFromDisk = false
      self.directory = nil
      self.loadDurationMs = 0.0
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

  internal static func archiveDirectoryName(
    deviceName: String,
    osVersion: String,
    mslHash: UInt64,
    libraryID: String
  ) -> String {
    let dev = sanitizeKeyComponent(deviceName, maxLength: 36)
    let os = sanitizeKeyComponent(osVersion, maxLength: 36)
    let hashHex = formatHex64(mslHash)
    return "serena-\(dev)-\(os)-\(hashHex)-\(sanitizeKeyComponent(libraryID))"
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
