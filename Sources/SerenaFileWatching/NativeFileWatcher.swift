internal import SerenaCore
internal import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if os(Windows)
  internal import WinSDK
#endif

/// Active kernel or fallback backend used by `NativeFileWatcher`.
package enum NativeFileWatcherBackend: String, Sendable, Equatable, Hashable {
  case kqueue
  case inotify
  case win32
  case polling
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

  /// Rescan all roots on each wake. Edits during a scan leave one more wake queued.
  package var events: AsyncStream<Void> { core.events }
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
    let core = WatcherCore(
      roots: resolvedRoots,
      debounceMs: clampedDebounce,
      maxWatchedDescriptors: clampedMaxFDs,
      ignoredDirectories: ignoredDirectories,
      fallbackPollIntervalMs: clampedPoll
    )
    core.continuation.onTermination = { [weak core] _ in core?.signalStopOnly() }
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
    var wakeReadFD: Int32 = -1
    var backendFD: Int32 = -1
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
  let events: AsyncStream<Void>
  let continuation: AsyncStream<Void>.Continuation
  let control = Mutex(ControlState())
  let startupLock = OSConditionLock()
  private let worker = Mutex<NativeWorker?>(nil)
  private var workerReady = false
  // Called under startupLock immediately before the polling wait.
  private let onPollWait: (@Sendable (WatcherCore) -> Void)?

  #if canImport(Darwin) || os(Linux)
    var wakeReadFD: Int32 {
      get { control.withLock { $0.wakeReadFD } }
      set { control.withLock { $0.wakeReadFD = newValue } }
    }
  #endif

  #if canImport(Darwin)
    var kqFD: Int32 {
      get { control.withLock { $0.backendFD } }
      set { control.withLock { $0.backendFD = newValue } }
    }
    var pathByFD: [Int32: WatchTarget] = [:]
    var fdByPath: [String: Int32] = [:]
    var filteredFileStats: [String: POSIXFileStat] = [:]
  #elseif os(Linux)
    var inotifyFD: Int32 {
      get { control.withLock { $0.backendFD } }
      set { control.withLock { $0.backendFD = newValue } }
    }
    var targetByWD: [Int32: WatchTarget] = [:]
    var wdByPath: [String: Int32] = [:]
  #elseif os(Windows)
    var wakeEventBits: UInt = 0
    var dirHandles: [UInt] = []
  #endif

  private let maxFallbackSnapshotEntries: Int
  private var fallbackSnapshot: [String: POSIXFileStat]?

  init(
    roots: [String],
    debounceMs: Int,
    maxWatchedDescriptors: Int,
    ignoredDirectories: Set<String>,
    fallbackPollIntervalMs: Int,
    maxFallbackSnapshotEntries: Int = 8_192,
    onPollWait: (@Sendable (WatcherCore) -> Void)? = nil
  ) {
    self.onPollWait = onPollWait
    self.maxFallbackSnapshotEntries = maxFallbackSnapshotEntries
    self.roots = roots
    self.debounceMs = debounceMs
    self.maxWatchedDescriptors = maxWatchedDescriptors
    self.ignoredDirectories = ignoredDirectories
    self.fallbackPollIntervalMs = fallbackPollIntervalMs
    (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  var backend: NativeFileWatcherBackend { control.withLock { $0.lifecycle.backend } }
  var activeBackend: NativeFileWatcherBackend? {
    control.withLock { $0.lifecycle.isStopped ? nil : $0.lifecycle.backend }
  }
  var isPollingFallbackActive: Bool { control.withLock { $0.lifecycle.isPollingFallbackActive } }
  var watchedDescriptorCount: Int { control.withLock { $0.watchedCount } }
  var isStopped: Bool { control.withLock { $0.lifecycle.isStopped } }

  var openOSDescriptorCount: Int {
    control.withLock { state in
      #if os(Windows)
        return state.watchedCount + (wakeEventBits != 0 ? 1 : 0)
      #else
        return state.watchedCount + (state.wakeWriteFD >= 0 ? 1 : 0)
          + (state.wakeReadFD >= 0 ? 1 : 0) + (state.backendFD >= 0 ? 1 : 0)
      #endif
    }
  }

  func start() {
    #if canImport(Darwin)
      setupDarwin()
    #elseif os(Linux)
      setupLinux()
    #elseif os(Windows)
      setupWindows()
    #else
      enablePollingFallback()
    #endif
    let started = worker.withLock { thread in
      thread = NativeWorker(name: "serena-watch") { self.runWorker() }
      return thread != nil
    }
    guard started else {
      finishWorker()
      return
    }
    startupLock.withLock { startupLock.wait(while: { !workerReady }) }
  }

  private func runWorker() {
    control.withLock { $0.workerThreadID = NativeWorker.currentThreadID }
    startupLock.withLock {
      workerReady = true
      startupLock.broadcast()
    }
    #if canImport(Darwin)
      runDarwinLoop()
    #elseif os(Linux)
      runLinuxLoop()
    #elseif os(Windows)
      runWindowsLoop()
    #endif
    finishWorker()
    control.withLock { $0.workerThreadID = 0 }
  }

  private func finishWorker() {
    #if canImport(Darwin) || os(Linux)
      closeBackendResources()
      closeWakePipe()
    #elseif os(Windows)
      closeWindowsHandles()
      closeWakeEvent()
    #endif
    continuation.finish()
  }

  func signalStopOnly() {
    let wakePoll = control.withLock { state in
      let polling = state.lifecycle.isPollingFallbackActive
      guard case .one(.wakeAndStop) = state.step(.stopRequested) else { return false }
      if polling { return true }
      #if canImport(Darwin) || os(Linux)
        POSIXWakePipe.signal(state.wakeWriteFD)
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
    // The worker can be inside a polling callback with startupLock held, or a peer may
    // already be joining it. Let the loop unwind without acquiring either lock.
    let caller = NativeWorker.currentThreadID
    let onWorker = control.withLock { state in
      guard caller != 0, caller == state.workerThreadID else { return false }
      _ = state.step(.stopRequested)
      return true
    }
    if onWorker { return }
    signalStopOnly()
    // A second stop must not return while a peer is still joining the worker.
    worker.withLock { thread in
      thread?.join()
      thread = nil
    }
    continuation.finish()
  }

  /// Polling is interruptible even when the kernel failed to allocate a wake pipe or event.
  func waitAndPoll() {
    let stopped = startupLock.withLock {
      onPollWait?(self)
      return startupLock.wait(timeoutMilliseconds: Int32(fallbackPollIntervalMs)) { !isStopped }
    }
    if !stopped { pollFallbackAndEmitIfChanged() }
  }

  func enablePollingFallback() {
    let effects = control.withLock { $0.step(.fallbackToPolling) }
    effects.forEachEffect { effect in
      switch effect {
      case .invalidate:
        continuation.yield(())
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
    // A truncated scan cannot establish that nothing changed outside its budget.
    guard next == nil || next != fallbackSnapshot else { return }
    fallbackSnapshot = next
    let effects = control.withLock { $0.step(.pollChanged) }
    if case .one(.invalidate) = effects { continuation.yield(()) }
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
        root, depth: 0, includeFiles: includeFiles,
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
          targets.append(WatchTarget(path: parent, isDirectory: true, filterFileNames: []))
        }
        targets[index].filterFileNames?.insert(name)
        if location != root || targets[index].path != parent {
          targets[index].logicalFilePaths[name] = root
        }
        if targets.count > maxWatchedDescriptors { return ([], true) }
      }
      if includeFiles && WatchPath.isRegularFile(at: root), files.insert(root).inserted {
        targets.append(WatchTarget(path: root, isDirectory: false, filterFileNames: nil))
      }
      if targets.count > maxWatchedDescriptors { return ([], true) }
    }
    return (targets, false)
  }

  private func scanDirectory(
    _ dir: String,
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
    targets.append(WatchTarget(path: dir, isDirectory: true, filterFileNames: nil))
    if targets.count > maxWatchedDescriptors { return false }
    guard let children = try? WatchPath.contentsOfDirectory(at: dir) else { return true }
    for child in children where !ignoredDirectories.contains(child) {
      let full = WatchPath.joinPath(dir, child)
      if WatchPath.isSymbolicLink(at: full) { continue }
      if WatchPath.isDirectory(at: full) {
        if !scanDirectory(
          full, depth: depth + 1, includeFiles: includeFiles,
          files: &files, directories: &directories, into: &targets
        ) {
          return false
        }
      } else if includeFiles && WatchPath.isRegularFile(at: full) {
        if files.insert(full).inserted {
          targets.append(WatchTarget(path: full, isDirectory: false, filterFileNames: nil))
          if targets.count > maxWatchedDescriptors { return false }
        }
      }
    }
    return true
  }

  private func captureStatSnapshot() -> [String: POSIXFileStat]? {
    var snapshot: [String: POSIXFileStat] = [:]
    var visitedCanonicalDirs: Set<String> = []
    for root in roots {
      guard
        collectStats(
          root, depth: 0, visitedCanonicalDirs: &visitedCanonicalDirs, into: &snapshot
        )
      else { return nil }
    }
    return snapshot
  }

  private func collectStats(
    _ path: String,
    depth: Int,
    visitedCanonicalDirs: inout Set<String>,
    into snapshot: inout [String: POSIXFileStat]
  ) -> Bool {
    guard depth < 32 else { return false }
    let base = WatchPath.lastPathComponent(of: path)
    if depth > 0 && (ignoredDirectories.contains(base) || WatchPath.isSymbolicLink(at: path)) {
      return true
    }
    if WatchPath.isRegularFile(at: path) {
      guard snapshot.count < maxFallbackSnapshotEntries else { return false }
      if let st = POSIXFileIO.fileStat(at: path) { snapshot[path] = st }
      return true
    }
    guard WatchPath.isDirectory(at: path) else { return true }
    let canonical = WatchPath.canonicalPath(for: path)
    guard visitedCanonicalDirs.insert(canonical).inserted,
      let children = try? WatchPath.contentsOfDirectory(at: path)
    else { return true }
    for child in children where !ignoredDirectories.contains(child) {
      let full = WatchPath.joinPath(path, child)
      if WatchPath.isSymbolicLink(at: full) { continue }
      guard
        collectStats(
          full, depth: depth + 1, visitedCanonicalDirs: &visitedCanonicalDirs, into: &snapshot
        )
      else { return false }
    }
    return true
  }
}
