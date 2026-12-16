#if (os(Linux) || os(Windows)) && canImport(Dispatch)
  private import Dispatch
  #if os(Linux)
    private import Foundation
  #elseif os(Windows)
    private import CSerenaWindowsMainLoop
  #endif
  private import SerenaCore
  package import SerenaHostSPI
  private import Synchronization
  #if os(Linux) && canImport(Musl)
    private import Musl
  #endif

  /// Exclusive initial-thread owner. Linux runs Foundation's default mode. Windows waits on
  /// the Dispatch event and the Win32 queue without removing messages during a main job turn.
  package final class MainLoopOwner: MainLoopOwnerProtocol {
    private static let activeOwnerClaimed = Atomic<Bool>(false)
    private static let shutdownDrainBudgetMilliseconds: Int32 = 500
    private static let shutdownMaxDrainTurns = 64

    #if os(Linux) && canImport(Glibc)
      private typealias GetTIDFn = @convention(c) () -> Int32
      private static let cachedGetTID: GetTIDFn? = {
        unsafe DynamicLibrary.unsafeProcessSymbol(named: "gettid", as: GetTIDFn.self)
      }()
    #endif

    private let wakeCoordinator: MainLoopWakeCoordinator
    private let displaySources: MainLoopDisplaySourceRegistry
    #if os(Linux)
      private let terminationSignals: MainLoopLinuxSignals?
    #endif
    private var isShutDown = false

    /// Physical OS thread identifier verified as the process initial thread at initialization.
    package let initialThreadID: UInt64

    /// Thread-safe wake sink for background actors, bridges, and host producers.
    package var wakeSink: any MainLoopWakeSink { wakeCoordinator }

    /// Returns `true` while any retired display source awaits asynchronous cancellation.
    package var hasPendingRetirements: Bool { displaySources.hasPendingRetirements }

    /// Number of active POSIX read sources registered with this owner.
    package var activeDisplaySourceCount: Int { displaySources.activeSourceCount }

    package init(onTerminationSignal: (@Sendable () -> Void)? = nil) throws(MainLoopError) {
      guard !Self.isInsideSwiftTask(), Self.isValidEntryThread else {
        throw Self.invalidEntry(
          "Expected the initial process thread outside a Swift task or nested run loop")
      }
      #if os(Linux)
        if let mismatch = Self.linuxThreadIDMismatch() { throw Self.invalidEntry(mismatch) }
      #endif
      let (claimed, _) = Self.activeOwnerClaimed.compareExchange(
        expected: false, desired: true, ordering: .acquiringAndReleasing)
      guard claimed else { throw Self.invalidEntry("Another main loop is already active") }
      do throws(MainLoopError) {
        #if os(Linux)
          guard RunLoop.main.run(mode: .default, before: Date()) else {
            throw .modeUnavailable(
              platform: Self.platformName, detail: "Default run loop mode is unavailable",
              remedy: "Check the Swift runtime and ownership of the main queue")
          }
          if let onTerminationSignal {
            terminationSignals = try MainLoopLinuxSignals(onTerminationSignal: onTerminationSignal)
          } else {
            terminationSignals = nil
          }
        #elseif os(Windows)
          try Self.prepareWindowsQueue()
        #endif
      } catch {
        Self.activeOwnerClaimed.store(false, ordering: .releasing)
        throw error
      }
      let coordinator = MainLoopWakeCoordinator { block in
        DispatchQueue.main.async(execute: block)
      }
      initialThreadID = NativeWorker.currentThreadID
      wakeCoordinator = coordinator
      displaySources = MainLoopDisplaySourceRegistry(wakeCoordinator: coordinator)
    }

    private static func invalidEntry(_ detail: String) -> MainLoopError {
      .invalidThread(
        platform: platformName, detail: detail,
        remedy: "Launch synchronously from top-level main() before any other event loop starts")
    }

    private static var isValidEntryThread: Bool {
      #if os(Linux)
        Thread.isMainThread && RunLoop.current === RunLoop.main && RunLoop.main.currentMode == nil
      #elseif os(Windows)
        serena_windows_is_initial_thread()
      #endif
    }

    #if os(Windows)
      private final class WindowsQueueMarker: Sendable {
        let ran = Mutex(false)
      }

      private static func prepareWindowsQueue() throws(MainLoopError) {
        let status = serena_windows_loop_begin()
        guard status == 0 else {
          throw .modeUnavailable(
            platform: platformName, detail: "Cannot open the Swift main queue (code \(status))",
            remedy: "Use the matching Swift 6.4.4 x64 dispatch.dll on the initial thread")
        }
        // The Dispatch callback refuses to recurse. A marker must run in this snapshot, or
        // someone is already draining the queue. Never publish an unusable session.
        let marker = WindowsQueueMarker()
        DispatchQueue.main.async { marker.ran.withLock { $0 = true } }
        guard serena_windows_service_queue(), marker.ran.withLock({ $0 }) else {
          serena_windows_loop_end()
          throw invalidEntry("Main queue is already draining or unavailable")
        }
      }

      /// Called only in the native event phase. While SDL owns the queue it remains the sole
      /// reader. The windowless pump drives SDK windows and timers during resolve and teardown.
      package func finishWindowsMessages(hasNativePump: Bool) -> Bool {
        guard isOwnerReadyForRunLoopTurn() else { return false }
        return serena_windows_finish_messages(hasNativePump)
      }
    #endif

    deinit {
      shutdown()
    }

    /// Captures the current wake epoch and consumes durable wake reasons before queue scans.
    package func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason) {
      wakeCoordinator.captureEpochAndConsumeReasons()
    }

    /// Returns `true` when any wake arrived after `epoch` or durable reasons remain unread.
    package func shouldSkipSleep(since epoch: UInt64) -> Bool {
      wakeCoordinator.shouldSkipSleep(since: epoch)
    }

    /// Gives ready `@MainActor` and `DispatchQueue.main` jobs one nonblocking turn.
    package func serviceReadyMainJobs() -> MainLoopWaitResult {
      guard isOwnerReadyForRunLoopTurn() else {
        return .modeUnavailable
      }
      guard Self.runOnce(.immediate) else { return .modeUnavailable }
      let reasons = wakeCoordinator.consumeReasons()
      return reasons.isEmpty ? .mainQueueServiced : .signaled(reasons)
    }

    /// Rearms suspended display sources and waits once for native readiness, a signal,
    /// main-queue item, or monotonic timeout elapses.
    package func waitOnce(timeoutMilliseconds: Int32) -> MainLoopWaitResult {
      guard isOwnerReadyForRunLoopTurn() else {
        return .modeUnavailable
      }
      if timeoutMilliseconds == 0 {
        return serviceReadyMainJobs()
      }

      let start = ContinuousClock.now
      let deadline = MainLoopDeadline(timeoutMilliseconds: timeoutMilliseconds, now: start)

      displaySources.rearmBeforeSleep()

      guard Self.runOnce(deadline) else { return .modeUnavailable }
      return deadline.classifyWaitOutcome(
        reasons: wakeCoordinator.consumeReasons(),
        now: ContinuousClock.now
      )
    }

    /// Rearms any suspended active display sources prior to the owner's final pre-sleep check.
    package func rearmDisplaySources() {
      guard !isShutDown, NativeWorker.currentThreadID == initialThreadID else { return }
      displaySources.rearmBeforeSleep()
    }

    /// Registers a borrowed display source with this owner.
    package func registerDisplaySource(
      _ descriptor: DisplaySourceDescriptor
    ) throws(MainLoopError) {
      guard !isShutDown else {
        throw MainLoopError.modeUnavailable(
          platform: Self.platformName,
          detail: "Cannot register display source after MainLoopOwner shutdown",
          remedy: "Register display sources only while the session owner is active"
        )
      }
      guard NativeWorker.currentThreadID == initialThreadID else {
        throw MainLoopError.invalidThread(
          platform: Self.platformName,
          detail: "registerDisplaySource must be called on the initial owner thread",
          remedy: "Invoke display source registration exclusively on Thread 0"
        )
      }
      try displaySources.register(descriptor)
    }

    /// Releases a previously registered display source and initiates asynchronous retirement when
    /// its reference count reaches zero.
    package func releaseDisplaySource(_ descriptor: DisplaySourceDescriptor) {
      guard !isShutDown, NativeWorker.currentThreadID == initialThreadID else { return }
      displaySources.release(descriptor)
    }

    /// Keep the exclusive claim through cancellation. A live reader can still touch the
    /// borrowed descriptor until the platform acknowledges retirement.
    package func shutdown() {
      guard !isShutDown else { return }
      precondition(NativeWorker.currentThreadID == initialThreadID)
      isShutDown = true
      displaySources.retireAll()
      #if os(Linux)
        terminationSignals?.shutdown()
      #elseif os(Windows)
        serena_windows_loop_end()
      #endif
      if displaySources.hasPendingRetirements {
        drainPendingRetirements()
        guard !displaySources.hasPendingRetirements else {
          fatalError("[\(Self.platformName)] Display cancellation was never acknowledged")
        }
      }
      wakeCoordinator.invalidate()
      Self.activeOwnerClaimed.store(false, ordering: .releasing)
    }

    private func isOwnerReadyForRunLoopTurn() -> Bool {
      !isShutDown && NativeWorker.currentThreadID == initialThreadID && Self.isValidEntryThread
    }

    private static func runOnce(_ deadline: MainLoopDeadline) -> Bool {
      #if os(Linux)
        let limit = deadline.remainingSeconds().map { Date(timeIntervalSinceNow: $0) }
        return RunLoop.main.run(mode: .default, before: limit ?? Date.distantFuture)
      #elseif os(Windows)
        if deadline == .immediate { return serena_windows_service_queue() }
        return serena_windows_wait(deadline.remainingMilliseconds())
      #endif
    }

    private func drainPendingRetirements() {
      let deadline = MainLoopDeadline(timeoutMilliseconds: Self.shutdownDrainBudgetMilliseconds)
      for _ in 0..<Self.shutdownMaxDrainTurns {
        guard displaySources.hasPendingRetirements, !deadline.isExpired(),
          Self.isValidEntryThread, Self.runOnce(deadline)
        else { break }
        _ = wakeCoordinator.consumeReasons()
      }
    }

    @safe
    private static func isInsideSwiftTask() -> Bool {
      unsafe withUnsafeCurrentTask { unsafe $0 != nil }
    }

    #if os(Linux)
      @safe
      private static func linuxThreadIDMismatch() -> String? {
        #if canImport(Glibc)
          let tid = Self.cachedGetTID.map { $0() }
          let pid = CoreAtomicFileIO.currentProcessID()
          return MainLoopThreadValidation.validateLinuxThreadIdentity(tid: tid, pid: pid)
        #elseif canImport(Musl)
          let tid = Int32(gettid())
          let pid = Int32(getpid())
          return MainLoopThreadValidation.validateLinuxThreadIdentity(tid: tid, pid: pid)
        #else
          return MainLoopThreadValidation.validateLinuxThreadIdentity(
            tid: nil,
            pid: CoreAtomicFileIO.currentProcessID()
          )
        #endif
      }
    #endif

    private static var platformName: String {
      #if os(Linux)
        return "Linux"
      #elseif os(Windows)
        return "Windows"
      #endif
    }
  }
#endif
