internal import SerenaCore
internal import SerenaTesting
internal import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if canImport(Darwin)
  internal import Darwin
#elseif canImport(Glibc)
  internal import Glibc
#elseif canImport(Musl)
  internal import Musl
#elseif os(Windows)
  internal import WinSDK
#endif

/// Active kernel or fallback backend used by `NativeFileWatcher`.
public enum NativeFileWatcherBackend: String, Sendable, Equatable, Hashable {
  case kqueue
  case inotify
  case win32
  case polling
}

/// High-level filesystem event category emitted by `NativeFileWatcher`.
public enum NativeFileWatchEventKind: String, Sendable, Equatable, Hashable {
  case created
  case modified
  case deleted
  case renamed
  case attributeChanged
  case rescan
}

/// Coalesced filesystem change batch emitted on `NativeFileWatcher.events`.
public struct NativeFileWatchEvent: Sendable, Equatable, Hashable {
  public let rootPath: String
  public let paths: [String]
  public let kind: NativeFileWatchEventKind
  public let usedPollingFallback: Bool

  public init(
    rootPath: String,
    paths: [String],
    kind: NativeFileWatchEventKind,
    usedPollingFallback: Bool = false
  ) {
    self.rootPath = rootPath
    self.paths = paths
    self.kind = kind
    self.usedPollingFallback = usedPollingFallback
  }
}

/// Cross-platform OS kernel file watcher backed by `kqueue` (`EVFILT_VNODE`) on Darwin,
/// `inotify` + `poll` on Linux, and `FindFirstChangeNotificationW` + `WaitForMultipleObjects`
/// on Windows, with bounded FD budgets, instant wake-on-`stop()`, and coalesced debouncing.
@safe
public final class NativeFileWatcher: Sendable {
  public static let defaultDebounceMs: Int = 20
  public static let minDebounceMs: Int = 5
  public static let maxDebounceMs: Int = 500
  public static let defaultMaxWatchedDescriptors: Int = 512

  /// Stream of coalesced filesystem change events; finishes cleanly when `stop()` is called.
  public let events: AsyncStream<NativeFileWatchEvent>
  public let debounceMs: Int
  public let maxWatchedDescriptors: Int

  private let core: WatcherCore

  /// Clamps `milliseconds` into `5...500`.
  public static func clampDebounceMs(_ milliseconds: Int) -> Int {
    min(max(milliseconds, Self.minDebounceMs), Self.maxDebounceMs)
  }

  /// Creates and arms a kernel file watcher on `roots` (resolved relative to `baseDirectory`).
  /// Kernel watches are registered synchronously before this initializer returns.
  public init(
    roots: [String],
    baseDirectory: String = ".",
    debounceMs: Int = defaultDebounceMs,
    maxWatchedDescriptors: Int = defaultMaxWatchedDescriptors,
    ignoredDirectories: Set<String> = SourceTreeSnapshot.ignoredDirectories,
    fallbackPollIntervalMs: Int = DevOptions.defaultPollIntervalMs
  ) {
    let clampedDebounce = Self.clampDebounceMs(debounceMs)
    let clampedMaxFDs = max(maxWatchedDescriptors, 1)
    let clampedPoll = DevOptions.clampPollInterval(fallbackPollIntervalMs)
    let resolvedRoots = Self.resolveRoots(roots, baseDirectory: baseDirectory)
    let (stream, continuation) = AsyncStream<NativeFileWatchEvent>.makeStream(
      bufferingPolicy: .bufferingNewest(64)
    )
    let core = WatcherCore(
      roots: resolvedRoots,
      debounceMs: clampedDebounce,
      maxWatchedDescriptors: clampedMaxFDs,
      ignoredDirectories: ignoredDirectories,
      fallbackPollIntervalMs: clampedPoll,
      continuation: continuation
    )
    continuation.onTermination = { _ in core.signalStopOnly() }
    self.events = stream
    self.debounceMs = clampedDebounce
    self.maxWatchedDescriptors = clampedMaxFDs
    self.core = core
    core.start()
  }

  deinit { core.stop() }

  public var backend: NativeFileWatcherBackend { core.backend }
  public var isPollingFallbackActive: Bool { core.isPollingFallbackActive }
  public var watchedDescriptorCount: Int { core.watchedDescriptorCount }
  public var isStopped: Bool { core.isStopped }
  internal var openOSDescriptorCount: Int { core.openOSDescriptorCount }

  /// Signals the watcher thread to stop without blocking on thread join. Safe to call from
  /// task cancellation handlers (`withTaskCancellationHandler.onCancel`).
  public func requestStop() { core.signalStopOnly() }

  /// Stops watching, immediately wakes the kernel wait loop, joins the worker thread, closes
  /// every OS file descriptor/handle, and finishes `events`. Idempotent and thread-safe.
  public func stop() { core.stop() }

  internal static func resolveRoots(_ roots: [String], baseDirectory: String) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for root in roots where POSIXFileIO.isValidPath(root) {
      let joined: String
      if root.hasPrefix("/") || root.hasPrefix("\\")
        || (root.count >= 2 && root[root.index(after: root.startIndex)] == ":")
      {
        joined = root
      } else if root == "." {
        joined = baseDirectory
      } else {
        let stripped = root.hasPrefix("./") ? String(root.dropFirst(2)) : root
        joined = PackageFileSystem.joinPath(baseDirectory, stripped)
      }
      let normalized = Self.trimTrailingSeparators(
        URL(fileURLWithPath: joined).standardizedFileURL.path
      )
      if seen.insert(normalized).inserted { result.append(normalized) }
    }
    return result
  }

  internal static func trimTrailingSeparators(_ rawPath: String) -> String {
    var path = rawPath
    while path.count > 1 && (path.hasSuffix("/") || path.hasSuffix("\\")) {
      if Self.isWindowsDriveRoot(path) { break }
      path.removeLast()
    }
    return path
  }

  private static func isWindowsDriveRoot(_ path: String) -> Bool {
    let bytes = Array(path.utf8)
    guard bytes.count == 3, bytes[1] == 0x3A, bytes[2] == 0x2F || bytes[2] == 0x5C else {
      return false
    }
    return (bytes[0] >= 0x41 && bytes[0] <= 0x5A) || (bytes[0] >= 0x61 && bytes[0] <= 0x7A)
  }
}

internal struct WatchTarget: Sendable {
  let path: String
  let rootPath: String
  let isDirectory: Bool
  var filterFileNames: Set<String>?
}

internal struct PendingWatchBatch: Sendable {
  var rootPath: String = ""
  var paths: Set<String> = []
  var kind: NativeFileWatchEventKind = .modified
  var deadline: ContinuousClock.Instant?

  mutating func record(
    path: String,
    rootPath: String,
    kind: NativeFileWatchEventKind,
    debounceMs: Int,
    clock: ContinuousClock,
    overrideKind: Bool = false
  ) {
    if self.rootPath.isEmpty { self.rootPath = rootPath }
    self.paths.insert(path)
    if self.deadline == nil {
      self.kind = kind
      self.deadline = clock.now.advanced(by: .milliseconds(debounceMs))
    } else if overrideKind || kind == .created || kind == .deleted || kind == .renamed {
      self.kind = kind
    }
  }

  mutating func takeEvent(usedPollingFallback: Bool) -> NativeFileWatchEvent? {
    guard deadline != nil else { return nil }
    let event = NativeFileWatchEvent(
      rootPath: rootPath,
      paths: paths.sorted(),
      kind: kind,
      usedPollingFallback: usedPollingFallback
    )
    rootPath = ""
    paths.removeAll(keepingCapacity: true)
    kind = .modified
    deadline = nil
    return event
  }

  func remainingMilliseconds(clock: ContinuousClock) -> Int32? {
    guard let deadline else { return nil }
    let remaining = clock.now.duration(to: deadline)
    if remaining <= .zero { return 0 }
    let ms =
      remaining.components.seconds * 1_000
      + (remaining.components.attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
    return Int32(max(min(ms, 60_000), 1))
  }
}

@safe
internal final class WatcherCore: @unchecked Sendable {
  struct ControlState: Sendable {
    var stopped: Bool = false
    var joinClaimed: Bool = false
    var backend: NativeFileWatcherBackend = .polling
    var pollingFallback: Bool = false
    var watchedCount: Int = 0
    var wakeWriteFD: Int32 = -1
    var workerThreadID: UInt64 = 0
  }

  let roots: [String]
  let debounceMs: Int
  let maxWatchedDescriptors: Int
  let ignoredDirectories: Set<String>
  let fallbackPollIntervalMs: Int
  let continuation: AsyncStream<NativeFileWatchEvent>.Continuation
  let control = Mutex(ControlState())
  let startupLock = OSConditionLock()
  var workerReady: Bool = false

  #if canImport(Darwin)
    var kqFD: Int32 = -1
    var wakeReadFD: Int32 = -1
    var pathByFD: [Int32: WatchTarget] = [:]
    var fdByPath: [String: Int32] = [:]
    var filteredFileStats: [String: POSIXFileStat] = [:]
    var workerThread: pthread_t?
  #elseif os(Linux)
    var inotifyFD: Int32 = -1
    var wakeReadFD: Int32 = -1
    var targetByWD: [Int32: WatchTarget] = [:]
    var wdByPath: [String: Int32] = [:]
    #if canImport(Musl)
      var workerThread: pthread_t?
    #else
      var workerThread: pthread_t = 0
      var hasWorkerThread: Bool = false
    #endif
  #elseif os(Windows)
    var wakeEventBits: UInt = 0
    var dirHandles: [(root: String, handleBits: UInt)] = []
    var workerThreadBits: UInt = 0
  #endif

  static let maxFallbackSnapshotEntries: Int = 8_192
  var fallbackSnapshot: [String: POSIXFileStat] = [:]

  init(
    roots: [String],
    debounceMs: Int,
    maxWatchedDescriptors: Int,
    ignoredDirectories: Set<String>,
    fallbackPollIntervalMs: Int,
    continuation: AsyncStream<NativeFileWatchEvent>.Continuation
  ) {
    self.roots = roots
    self.debounceMs = debounceMs
    self.maxWatchedDescriptors = maxWatchedDescriptors
    self.ignoredDirectories = ignoredDirectories
    self.fallbackPollIntervalMs = fallbackPollIntervalMs
    self.continuation = continuation
  }

  var backend: NativeFileWatcherBackend { control.withLock { $0.backend } }
  var isPollingFallbackActive: Bool { control.withLock { $0.pollingFallback } }
  var watchedDescriptorCount: Int { control.withLock { $0.watchedCount } }
  var isStopped: Bool { control.withLock { $0.stopped } }

  var openOSDescriptorCount: Int {
    let base = control.withLock { state -> Int in
      state.watchedCount + (state.wakeWriteFD >= 0 ? 1 : 0)
    }
    #if canImport(Darwin)
      return base + (kqFD >= 0 ? 1 : 0) + (wakeReadFD >= 0 ? 1 : 0)
    #elseif os(Linux)
      return base + (inotifyFD >= 0 ? 1 : 0) + (wakeReadFD >= 0 ? 1 : 0)
    #elseif os(Windows)
      let wakeCount = control.withLock { _ in wakeEventBits != 0 ? 1 : 0 }
      return base + wakeCount
    #else
      return base
    #endif
  }

  func start() {
    #if canImport(Darwin)
      setupDarwin()
      spawnPOSIXThread()
    #elseif os(Linux)
      setupLinux()
      spawnPOSIXThread()
    #elseif os(Windows)
      setupWindows()
      spawnWindowsThread()
    #else
      enablePollingFallback()
      continuation.finish()
    #endif
  }

  func signalStopOnly() {
    #if canImport(Darwin) || os(Linux)
      control.withLock { state in
        state.stopped = true
        if state.wakeWriteFD >= 0 {
          var byte: UInt8 = 1
          while true {
            let n = withUnsafePointer(to: &byte) { ptr in unsafe write(state.wakeWriteFD, ptr, 1) }
            if n < 0 && errno == EINTR { continue }
            break
          }
        }
      }
    #elseif os(Windows)
      control.withLock { state in
        state.stopped = true
        if wakeEventBits != 0, let ev = unsafe HANDLE(bitPattern: wakeEventBits) {
          _ = unsafe SetEvent(ev)
        }
      }
    #else
      control.withLock { $0.stopped = true }
    #endif
  }

  func stop() {
    signalStopOnly()
    #if canImport(Darwin) || os(Linux)
      joinPOSIXThreadAndClosePipe()
    #elseif os(Windows)
      joinWindowsThreadAndCloseEvent()
    #endif
    continuation.finish()
  }

  func enablePollingFallback() {
    fallbackSnapshot = captureStatSnapshot()
    control.withLock { state in
      state.pollingFallback = true
      state.backend = .polling
      state.watchedCount = 0
    }
  }

  func pollFallbackAndEmitIfChanged() {
    let next = captureStatSnapshot()
    guard next != fallbackSnapshot else { return }
    var changed: [String] = []
    var allKeys = Set(fallbackSnapshot.keys)
    allKeys.formUnion(next.keys)
    for key in allKeys.sorted() where fallbackSnapshot[key] != next[key] {
      changed.append(key)
    }
    fallbackSnapshot = next
    guard !changed.isEmpty else { return }
    continuation.yield(
      NativeFileWatchEvent(
        rootPath: roots.first ?? ".",
        paths: changed,
        kind: .rescan,
        usedPollingFallback: true
      )
    )
  }

  func enumerateTargets(includeFiles: Bool) -> (targets: [WatchTarget], exceededBudget: Bool) {
    var targets: [WatchTarget] = []
    var indexByPath: [String: Int] = [:]
    var visitedCanonicalDirs: Set<String> = []
    let dirRoots = roots.filter { PackageFileSystem.isDirectory(at: $0) }
    let fileRoots = roots.filter { !PackageFileSystem.isDirectory(at: $0) }

    for root in dirRoots {
      if !scanDirectory(
        root, rootPath: root, depth: 0, includeFiles: includeFiles,
        indexByPath: &indexByPath, visitedCanonicalDirs: &visitedCanonicalDirs, into: &targets
      ) {
        return ([], true)
      }
    }
    for root in fileRoots {
      let parent = PackageFileSystem.parentDirectory(of: root)
      let name = PackageFileSystem.lastPathComponent(of: root)
      if PackageFileSystem.isDirectory(at: parent) {
        if let existingIdx = indexByPath[parent] {
          if targets[existingIdx].filterFileNames != nil {
            targets[existingIdx].filterFileNames?.insert(name)
          }
        } else {
          indexByPath[parent] = targets.count
          targets.append(
            WatchTarget(path: parent, rootPath: root, isDirectory: true, filterFileNames: [name])
          )
        }
      }
      if includeFiles && PackageFileSystem.isRegularFile(at: root), indexByPath[root] == nil {
        indexByPath[root] = targets.count
        targets.append(
          WatchTarget(path: root, rootPath: root, isDirectory: false, filterFileNames: nil)
        )
      }
      if targets.count > maxWatchedDescriptors { return ([], true) }
    }
    return (targets, false)
  }

  private func scanDirectory(
    _ dir: String,
    rootPath: String,
    depth: Int,
    includeFiles: Bool,
    indexByPath: inout [String: Int],
    visitedCanonicalDirs: inout Set<String>,
    into targets: inout [WatchTarget]
  ) -> Bool {
    guard depth < 32 else { return true }
    let base = PackageFileSystem.lastPathComponent(of: dir)
    if depth > 0 && (ignoredDirectories.contains(base) || Self.isSymbolicLink(at: dir)) {
      return true
    }
    let canonical = Self.canonicalDirectoryPath(for: dir)
    guard visitedCanonicalDirs.insert(canonical).inserted else { return true }
    if indexByPath[dir] == nil {
      indexByPath[dir] = targets.count
      targets.append(
        WatchTarget(path: dir, rootPath: rootPath, isDirectory: true, filterFileNames: nil)
      )
      if targets.count > maxWatchedDescriptors { return false }
    }
    guard let children = try? PackageFileSystem.contentsOfDirectory(at: dir) else { return true }
    for child in children where !ignoredDirectories.contains(child) {
      let full = PackageFileSystem.joinPath(dir, child)
      if Self.isSymbolicLink(at: full) { continue }
      if PackageFileSystem.isDirectory(at: full) {
        if !scanDirectory(
          full, rootPath: rootPath, depth: depth + 1, includeFiles: includeFiles,
          indexByPath: &indexByPath, visitedCanonicalDirs: &visitedCanonicalDirs, into: &targets
        ) {
          return false
        }
      } else if includeFiles && PackageFileSystem.isRegularFile(at: full) {
        if indexByPath[full] == nil {
          indexByPath[full] = targets.count
          targets.append(
            WatchTarget(path: full, rootPath: rootPath, isDirectory: false, filterFileNames: nil)
          )
          if targets.count > maxWatchedDescriptors { return false }
        }
      }
    }
    return true
  }

  private func captureStatSnapshot() -> [String: POSIXFileStat] {
    var snapshot: [String: POSIXFileStat] = [:]
    var visitedCanonicalDirs: Set<String> = []
    for root in roots {
      collectStats(
        root, depth: 0, visitedCanonicalDirs: &visitedCanonicalDirs, into: &snapshot
      )
    }
    return snapshot
  }

  private func collectStats(
    _ path: String,
    depth: Int,
    visitedCanonicalDirs: inout Set<String>,
    into snapshot: inout [String: POSIXFileStat]
  ) {
    guard depth < 32, snapshot.count < Self.maxFallbackSnapshotEntries else { return }
    let base = PackageFileSystem.lastPathComponent(of: path)
    if depth > 0 && (ignoredDirectories.contains(base) || Self.isSymbolicLink(at: path)) { return }
    if PackageFileSystem.isRegularFile(at: path) {
      if let st = POSIXFileIO.fileStat(at: path) { snapshot[path] = st }
      return
    }
    guard PackageFileSystem.isDirectory(at: path) else { return }
    let canonical = Self.canonicalDirectoryPath(for: path)
    guard visitedCanonicalDirs.insert(canonical).inserted,
      let children = try? PackageFileSystem.contentsOfDirectory(at: path)
    else { return }
    for child in children where !ignoredDirectories.contains(child) {
      if snapshot.count >= Self.maxFallbackSnapshotEntries { break }
      let full = PackageFileSystem.joinPath(path, child)
      if Self.isSymbolicLink(at: full) { continue }
      collectStats(
        full, depth: depth + 1, visitedCanonicalDirs: &visitedCanonicalDirs, into: &snapshot
      )
    }
  }

  private static func isSymbolicLink(at path: String) -> Bool {
    guard POSIXFileIO.isValidPath(path),
      let attrs = try? FileManager.default.attributesOfItem(atPath: path)
    else { return false }
    return (attrs[.type] as? FileAttributeType) == .typeSymbolicLink
  }

  private static func canonicalDirectoryPath(for path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }
}
