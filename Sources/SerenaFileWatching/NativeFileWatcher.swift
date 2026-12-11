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
package enum NativeFileWatcherBackend: String, Sendable, Equatable, Hashable {
  case kqueue
  case inotify
  case win32
  case polling
}

/// High-level filesystem event category emitted by `NativeFileWatcher`.
package enum NativeFileWatchEventKind: String, Sendable, Equatable, Hashable {
  case created
  case modified
  case deleted
  case renamed
  case attributeChanged
  case rescan
}

/// Coalesced filesystem change batch emitted on `NativeFileWatcher.events`.
package struct NativeFileWatchEvent: Sendable, Equatable, Hashable {
  package let rootPath: String
  package let paths: [String]
  package let kind: NativeFileWatchEventKind
  package let usedPollingFallback: Bool

  package init(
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
package final class NativeFileWatcher: Sendable {
  package static let defaultPollIntervalMs = 250
  package static let minPollIntervalMs = 50
  package static let maxPollIntervalMs = 5_000
  package static let defaultDebounceMs: Int = 20
  package static let minDebounceMs: Int = 5
  package static let maxDebounceMs: Int = 500
  package static let defaultMaxWatchedDescriptors: Int = 512

  /// Stream of coalesced filesystem change events; finishes cleanly when `stop()` is called.
  package let events: AsyncStream<NativeFileWatchEvent>
  package let debounceMs: Int
  package let maxWatchedDescriptors: Int

  private let core: WatcherCore

  package static func clampPollInterval(_ milliseconds: Int) -> Int {
    min(max(milliseconds, minPollIntervalMs), maxPollIntervalMs)
  }

  /// Clamps `milliseconds` into `5...500`.
  package static func clampDebounceMs(_ milliseconds: Int) -> Int {
    min(max(milliseconds, Self.minDebounceMs), Self.maxDebounceMs)
  }

  /// Creates and arms a kernel file watcher on `roots` (resolved relative to `baseDirectory`).
  /// Kernel watches are registered synchronously before this initializer returns.
  package init(
    roots: [String],
    baseDirectory: String = ".",
    debounceMs: Int = defaultDebounceMs,
    maxWatchedDescriptors: Int = defaultMaxWatchedDescriptors,
    ignoredDirectories: Set<String> = [],
    fallbackPollIntervalMs: Int = defaultPollIntervalMs
  ) {
    let clampedDebounce = Self.clampDebounceMs(debounceMs)
    let clampedMaxFDs = max(maxWatchedDescriptors, 1)
    let clampedPoll = Self.clampPollInterval(fallbackPollIntervalMs)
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

  package var backend: NativeFileWatcherBackend { core.backend }
  package var isPollingFallbackActive: Bool { core.isPollingFallbackActive }
  package var watchedDescriptorCount: Int { core.watchedDescriptorCount }
  package var isStopped: Bool { core.isStopped }
  internal var openOSDescriptorCount: Int { core.openOSDescriptorCount }

  /// Signals the watcher thread to stop without blocking on thread join. Safe to call from
  /// task cancellation handlers (`withTaskCancellationHandler.onCancel`).
  package func requestStop() { core.signalStopOnly() }

  /// Stops watching, immediately wakes the kernel wait loop, joins the worker thread, closes
  /// every OS file descriptor/handle, and finishes `events`. Idempotent and thread-safe.
  package func stop() { core.stop() }

  internal static func resolveRoots(_ roots: [String], baseDirectory: String) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for root in roots where POSIXFileIO.isValidPath(root) {
      let joined = WatchPath.resolveRoot(root, baseDirectory: baseDirectory)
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
  var logicalFilePaths: [String: String] = [:]
}

@safe
internal final class WatcherCore: @unchecked Sendable {
  struct ControlState: Sendable {
    var lifecycle: FileWatcherMachine.State = .starting
    var sequence = AttemptSequence()
    var watchedCount: Int = 0
    var wakeWriteFD: Int32 = -1
    var workerThreadID: UInt64 = 0

    mutating func step(_ event: FileWatcherMachine.Event) -> Effects<FileWatcherMachine.Effect> {
      FileWatcherMachine.step(state: &lifecycle, sequence: &sequence, event: event)
    }
  }

  let roots: [String]
  let debounceMs: Int
  let maxWatchedDescriptors: Int
  let ignoredDirectories: Set<String>
  let fallbackPollIntervalMs: Int
  let continuation: AsyncStream<NativeFileWatchEvent>.Continuation
  let control = Mutex(ControlState())
  let startupLock = OSConditionLock()
  let joinLock = Mutex<Void>(())
  var workerReady: Bool = false
  // Called under startupLock immediately before the polling wait.
  private let onPollWait: (@Sendable () -> Void)?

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
  // Only the worker owns batch payloads and the polling baseline.
  var pending = PendingWatchBatch()
  var fallbackSnapshot: [String: POSIXFileStat] = [:]

  init(
    roots: [String],
    debounceMs: Int,
    maxWatchedDescriptors: Int,
    ignoredDirectories: Set<String>,
    fallbackPollIntervalMs: Int,
    continuation: AsyncStream<NativeFileWatchEvent>.Continuation,
    onPollWait: (@Sendable () -> Void)? = nil
  ) {
    self.onPollWait = onPollWait
    self.roots = roots
    self.debounceMs = debounceMs
    self.maxWatchedDescriptors = maxWatchedDescriptors
    self.ignoredDirectories = ignoredDirectories
    self.fallbackPollIntervalMs = fallbackPollIntervalMs
    self.continuation = continuation
  }

  var backend: NativeFileWatcherBackend { control.withLock { $0.lifecycle.backend } }
  var activeBackend: NativeFileWatcherBackend? {
    control.withLock { $0.lifecycle.isStopped ? nil : $0.lifecycle.backend }
  }
  var isPollingFallbackActive: Bool { control.withLock { $0.lifecycle.isPollingFallbackActive } }
  var watchedDescriptorCount: Int { control.withLock { $0.watchedCount } }
  var isStopped: Bool { control.withLock { $0.lifecycle.isStopped } }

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
    let wakePoll = control.withLock { state in
      let polling = state.lifecycle.isPollingFallbackActive
      guard case .one(.wakeAndStop) = state.step(.stopRequested) else { return false }
      if polling { return true }
      #if canImport(Darwin) || os(Linux)
        if state.wakeWriteFD >= 0 {
          var byte: UInt8 = 1
          while true {
            let n = withUnsafePointer(to: &byte) { ptr in unsafe write(state.wakeWriteFD, ptr, 1) }
            if n < 0 && errno == EINTR { continue }
            break
          }
        }
      #elseif os(Windows)
        if wakeEventBits != 0, let ev = unsafe HANDLE(bitPattern: wakeEventBits) {
          _ = unsafe SetEvent(ev)
        }
      #endif
      return false
    }
    if wakePoll { startupLock.withLock { startupLock.broadcast() } }
  }

  func stop() {
    signalStopOnly()
    // A second stop must not return while a peer is still joining the worker.
    joinLock.withLock { _ in
      #if canImport(Darwin) || os(Linux)
        joinPOSIXThreadAndClosePipe()
      #elseif os(Windows)
        joinWindowsThreadAndCloseEvent()
      #endif
    }
    continuation.finish()
  }

  /// Polling is interruptible even when the kernel failed to allocate a wake pipe or event.
  func waitAndPoll() {
    let stopped = startupLock.withLock {
      onPollWait?()
      return startupLock.wait(timeoutMilliseconds: Int32(fallbackPollIntervalMs)) { !isStopped }
    }
    if !stopped { pollFallbackAndEmitIfChanged() }
  }

  func enablePollingFallback() {
    let effects = control.withLock { $0.step(.fallbackToPolling) }
    effects.forEachEffect { effect in
      switch effect {
      case .emitBatch:
        emitBatch()
      case .enterPollingFallback:
        #if canImport(Darwin) || os(Linux)
          closeBackendResources()
        #elseif os(Windows)
          closeWindowsHandles()
        #endif
        fallbackSnapshot = captureStatSnapshot()
      default:
        preconditionFailure("Unexpected fallback effect: \(effect)")
      }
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
    let effects = control.withLock { $0.step(.pollChanged) }
    guard case .one(.emitRescan) = effects else { return }
    continuation.yield(
      NativeFileWatchEvent(
        rootPath: roots.first ?? ".",
        paths: changed,
        kind: .rescan,
        usedPollingFallback: true
      )
    )
  }

}

extension WatcherCore {
  func enumerateTargets(includeFiles: Bool) -> (targets: [WatchTarget], exceededBudget: Bool) {
    var targets: [WatchTarget] = []
    var files: Set<String> = []
    var directories: [WatchPath.DirectoryIdentity: Int] = [:]
    let dirRoots = roots.filter { WatchPath.isDirectory(at: $0) }
    let fileRoots = roots.filter { !WatchPath.isDirectory(at: $0) }

    for root in dirRoots {
      if !scanDirectory(
        root, rootPath: root, depth: 0, includeFiles: includeFiles,
        files: &files, directories: &directories, into: &targets
      ) {
        return ([], true)
      }
    }
    for root in fileRoots {
      // Keep both parents armed even when the destination vnode disappears entirely.
      for location in WatchPath.linkChain(from: root) {
        let parent = WatchPath.parentDirectory(of: location)
        let name = WatchPath.lastPathComponent(of: location)
        guard WatchPath.isDirectory(at: parent) else { continue }
        // Directory roots are registered first. An alias must never narrow their filters.
        let identity = WatchPath.directoryIdentity(at: parent)
        let index = directories[identity] ?? targets.count
        if index == targets.count {
          directories[identity] = index
          targets.append(
            WatchTarget(path: parent, rootPath: root, isDirectory: true, filterFileNames: [])
          )
        }
        targets[index].filterFileNames?.insert(name)
        if location != root || targets[index].path != parent {
          targets[index].logicalFilePaths[name] = root
        }
        if targets.count > maxWatchedDescriptors { return ([], true) }
      }
      if includeFiles && WatchPath.isRegularFile(at: root), files.insert(root).inserted {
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
    files: inout Set<String>,
    directories: inout [WatchPath.DirectoryIdentity: Int],
    into targets: inout [WatchTarget]
  ) -> Bool {
    guard depth < 32 else { return true }
    let base = WatchPath.lastPathComponent(of: dir)
    if depth > 0 && (ignoredDirectories.contains(base) || WatchPath.isSymbolicLink(at: dir)) {
      return true
    }
    let identity = WatchPath.directoryIdentity(at: dir)
    guard directories[identity] == nil else { return true }
    directories[identity] = targets.count
    targets.append(
      WatchTarget(path: dir, rootPath: rootPath, isDirectory: true, filterFileNames: nil)
    )
    if targets.count > maxWatchedDescriptors { return false }
    guard let children = try? WatchPath.contentsOfDirectory(at: dir) else { return true }
    for child in children where !ignoredDirectories.contains(child) {
      let full = WatchPath.joinPath(dir, child)
      if WatchPath.isSymbolicLink(at: full) { continue }
      if WatchPath.isDirectory(at: full) {
        if !scanDirectory(
          full, rootPath: rootPath, depth: depth + 1, includeFiles: includeFiles,
          files: &files, directories: &directories, into: &targets
        ) {
          return false
        }
      } else if includeFiles && WatchPath.isRegularFile(at: full) {
        if files.insert(full).inserted {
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
    let base = WatchPath.lastPathComponent(of: path)
    if depth > 0 && (ignoredDirectories.contains(base) || WatchPath.isSymbolicLink(at: path)) {
      return
    }
    if WatchPath.isRegularFile(at: path) {
      if let st = POSIXFileIO.fileStat(at: path) { snapshot[path] = st }
      return
    }
    guard WatchPath.isDirectory(at: path) else { return }
    let canonical = WatchPath.canonicalPath(for: path)
    guard visitedCanonicalDirs.insert(canonical).inserted,
      let children = try? WatchPath.contentsOfDirectory(at: path)
    else { return }
    for child in children where !ignoredDirectories.contains(child) {
      if snapshot.count >= Self.maxFallbackSnapshotEntries { break }
      let full = WatchPath.joinPath(path, child)
      if WatchPath.isSymbolicLink(at: full) { continue }
      collectStats(
        full, depth: depth + 1, visitedCanonicalDirs: &visitedCanonicalDirs, into: &snapshot
      )
    }
  }
}
