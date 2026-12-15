#if (os(Linux) || os(Windows)) && canImport(Dispatch)
  private import Dispatch
  private import Foundation
  private import SerenaCore
  package import SerenaHostSPI
  private import Synchronization
  #if os(Linux) && canImport(Musl)
    private import Musl
  #endif

  /// Non-Sendable initial-thread event-loop owner backed by public `Foundation.RunLoop.main`
  /// and `DispatchQueue.main` on Linux and Windows.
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
    private let ownerReleased = Atomic<Bool>(false)
    private var isShutDown = false

    /// Physical OS thread identifier verified as the process initial thread at initialization.
    package let initialThreadID: UInt64

    /// Thread-safe wake sink for background actors, bridges, and host producers.
    package var wakeSink: any MainLoopWakeSink { wakeCoordinator }

    /// Returns `true` while any retired display source awaits asynchronous cancellation.
    package var hasPendingRetirements: Bool { displaySources.hasPendingRetirements }

    /// Number of active POSIX read sources registered with this owner.
    package var activeDisplaySourceCount: Int { displaySources.activeSourceCount }

    /// Verifies physical initial-thread identity, non-task execution, exclusive ownership,
    /// non-nested RunLoop state, and `.default` mode availability before establishing the owner.
    package init() throws(MainLoopError) {
      if Self.isInsideSwiftTask() {
        throw MainLoopError.invalidThread(
          platform: Self.platformName,
          detail: "MainLoopOwner cannot be initialized from inside a Swift concurrency task",
          remedy: "Start the desktop launch synchronously on the initial thread outside any Task"
        )
      }

      guard Thread.isMainThread, RunLoop.current === RunLoop.main else {
        throw MainLoopError.invalidThread(
          platform: Self.platformName,
          detail: "MainLoopOwner must be initialized on the process initial thread",
          remedy: "Start the desktop launch synchronously from main() on Thread 0"
        )
      }

      #if os(Linux)
        if let mismatch = Self.linuxThreadIDMismatch() {
          throw MainLoopError.invalidThread(
            platform: Self.platformName,
            detail: mismatch,
            remedy: "Start the desktop launch on the initial OS thread (tid == pid)"
          )
        }
      #endif

      guard RunLoop.main.currentMode == nil else {
        throw MainLoopError.invalidThread(
          platform: Self.platformName,
          detail: "MainLoopOwner cannot be initialized inside a nested RunLoop or main callback",
          remedy: "Launch the desktop session from top-level synchronous main()"
        )
      }

      let (claimed, _) = Self.activeOwnerClaimed.compareExchange(
        expected: false,
        desired: true,
        ordering: .acquiringAndReleasing
      )
      guard claimed else {
        throw MainLoopError.invalidThread(
          platform: Self.platformName,
          detail: "Another MainLoopOwner is already active in this process",
          remedy: "Shut down the active desktop session before starting another launch"
        )
      }

      guard RunLoop.main.run(mode: .default, before: Date()) else {
        Self.activeOwnerClaimed.store(false, ordering: .releasing)
        throw MainLoopError.modeUnavailable(
          platform: Self.platformName,
          detail: "RunLoop.main default mode returned false during availability verification",
          remedy:
            "Ensure the initial thread owns RunLoop.main without conflicting process event loops"
        )
      }

      let coordinator = MainLoopWakeCoordinator { block in
        DispatchQueue.main.async(execute: block)
      }
      self.initialThreadID = NativeWorker.currentThreadID
      self.wakeCoordinator = coordinator
      self.displaySources = MainLoopDisplaySourceRegistry(wakeCoordinator: coordinator)
    }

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
      guard RunLoop.main.run(mode: .default, before: Date()) else {
        return .modeUnavailable
      }
      let reasons = wakeCoordinator.consumeReasons()
      return reasons.isEmpty ? .mainQueueServiced : .signaled(reasons)
    }

    /// Rearms suspended display sources and blocks once in `RunLoop.main` until a signal,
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

      let limitDate: Date
      if let remainingSeconds = deadline.remainingSeconds(now: start) {
        limitDate = Date(timeIntervalSinceNow: remainingSeconds)
      } else {
        limitDate = Date.distantFuture
      }

      guard RunLoop.main.run(mode: .default, before: limitDate) else {
        return .modeUnavailable
      }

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

    /// Retires remaining display sources, drains pending retirements with bounded non-spinning
    /// turns, invalidates the wake coordinator, and releases the active-owner guard. Idempotent.
    package func shutdown() {
      guard !isShutDown else { return }
      isShutDown = true

      defer {
        wakeCoordinator.invalidate()
        if !ownerReleased.exchange(true, ordering: .acquiringAndReleasing) {
          Self.activeOwnerClaimed.store(false, ordering: .releasing)
        }
      }

      displaySources.retireAll()
      guard displaySources.hasPendingRetirements else { return }
      guard NativeWorker.currentThreadID == initialThreadID, RunLoop.main.currentMode == nil else {
        return
      }

      drainPendingRetirements()
    }

    private func isOwnerReadyForRunLoopTurn() -> Bool {
      !isShutDown
        && NativeWorker.currentThreadID == initialThreadID
        && RunLoop.main.currentMode == nil
    }

    private func drainPendingRetirements() {
      guard RunLoop.main.run(mode: .default, before: Date()) else { return }
      _ = wakeCoordinator.consumeReasons()
      guard displaySources.hasPendingRetirements else { return }

      let deadline = MainLoopDeadline(
        timeoutMilliseconds: Self.shutdownDrainBudgetMilliseconds,
        now: ContinuousClock.now
      )
      var turns = 0
      while displaySources.hasPendingRetirements && turns < Self.shutdownMaxDrainTurns {
        let now = ContinuousClock.now
        guard let remainingSeconds = deadline.remainingSeconds(now: now), remainingSeconds > 0
        else {
          break
        }
        let limitDate = Date(timeIntervalSinceNow: remainingSeconds)
        guard RunLoop.main.run(mode: .default, before: limitDate) else { break }
        _ = wakeCoordinator.consumeReasons()
        turns += 1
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
