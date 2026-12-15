internal import SerenaHost
internal import SerenaHostSPI

/// Identifies a specific primary window host incarnation so same-ID reopens, host switches,
/// and mid-turn closes are detected reliably.
internal struct DesktopPrimaryIdentity: Sendable, Equatable {
  let windowID: String
  let hostObjectID: ObjectIdentifier?
  let generation: UInt64
  let isOpen: Bool

  init(windowID: String, host: any LiveWindowHost, generation: UInt64) {
    self.windowID = windowID
    self.hostObjectID = (host as? any LiveWindowHost & AnyObject).map { ObjectIdentifier($0) }
    self.generation = generation
    self.isOpen = host.windowState.isOpen
  }

  init(windowID: String, hostObjectID: ObjectIdentifier?, generation: UInt64, isOpen: Bool) {
    self.windowID = windowID
    self.hostObjectID = hostObjectID
    self.generation = generation
    self.isOpen = isOpen
  }
}

/// Non-Sendable initial-thread event-loop owner interface consumed by `DesktopLifecycle`.
/// Backed by `SerenaMainLoop.MainLoopOwner` on live Linux and Windows launches.
internal protocol DesktopMainLoopOwner: AnyObject {
  var wakeSink: any MainLoopWakeSink { get }
  var hasPendingRetirements: Bool { get }

  func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason)
  func shouldSkipSleep(since epoch: UInt64) -> Bool
  func serviceReadyMainJobs() -> MainLoopWaitResult
  func rearmDisplaySources()
  func waitOnce(timeoutMilliseconds: Int32) -> MainLoopWaitResult
  func registerDisplaySource(_ descriptor: DisplaySourceDescriptor) throws(MainLoopError)
  func releaseDisplaySource(_ descriptor: DisplaySourceDescriptor)
  func shutdown()
}

/// Host capability exposing borrowed OS display descriptors, external wake sinks, external
/// event-wait leases, and bounded nonblocking event draining for native main-loop sessions.
internal protocol DesktopDisplaySourceHost: AnyObject {
  var videoDriverName: String { get }
  func desktopDisplaySourceDescriptor() throws -> DisplaySourceDescriptor
  func attachDesktopExternalWakeSink(_ sink: (any MainLoopWakeSink)?)
  func beginDesktopExternalEventWait() -> Bool
  func endDesktopExternalEventWait()
  func drainDesktopNonBlockingBatch(maxBatch: Int) -> NativeEventBatchResult
  var hasNonEmptyDesktopDisplayBacklog: Bool { get }
}

extension DesktopDisplaySourceHost {
  func beginDesktopExternalEventWait() -> Bool { true }
  func endDesktopExternalEventWait() {}
}

extension SDL3WindowHost: DesktopDisplaySourceHost {
  func desktopDisplaySourceDescriptor() throws -> DisplaySourceDescriptor {
    try displaySourceDescriptor()
  }

  func attachDesktopExternalWakeSink(_ sink: (any MainLoopWakeSink)?) {
    attachExternalWakeSink(sink)
  }

  func beginDesktopExternalEventWait() -> Bool {
    beginExternalEventWait()
  }

  func endDesktopExternalEventWait() {
    endExternalEventWait()
  }

  func drainDesktopNonBlockingBatch(maxBatch: Int) -> NativeEventBatchResult {
    drainNonBlockingBatch(maxBatch: maxBatch)
  }

  var hasNonEmptyDesktopDisplayBacklog: Bool {
    hasNonEmptyDisplayBacklog
  }
}

/// Adapts a `MainLoopWakeSink` to `WindowWakeHandle` with a specific durable wake reason.
internal struct MainLoopReasonWakeHandle: WindowWakeHandle, Sendable {
  let sink: any MainLoopWakeSink
  let reason: MainLoopWakeReason

  func wake() {
    sink.signal(reason)
  }
}

/// Portable planner separating deadline calculation, runnable-work detection, timeout caps,
/// and blocking strategy selection across macOS, Linux, Windows, and mock hosts.
internal enum DesktopTurnPlanner {
  internal static let overlayFadeTimeoutCapMilliseconds: Int32 = 8
  internal static let activeProviderTimeoutCapMilliseconds: Int32 = 16
  internal static let defaultCommandSliceLimit = 64
  internal static let defaultNativeEventBatchLimit = 512

  /// Snapshot of turn state used to decide whether to continue immediately or enter a wait.
  internal struct Input: Sendable, Equatable {
    var hasSession: Bool = false
    var isLive: Bool = false
    var isAvailableActive: Bool = false
    var hasStartupTask: Bool = false
    var isStopRequested: Bool = false
    var hasPendingStopOrLifecycleWork: Bool = false
    var isReadyToExit: Bool = false
    var maxDurationSeconds: Double? = nil
    var elapsedSeconds: Double = 0
    var previousPrimary: DesktopPrimaryIdentity? = nil
    var currentPrimary: DesktopPrimaryIdentity? = nil
    var hasPendingCommands: Bool = false
    var hasBufferedWindowEvents: Bool = false
    var hasPendingWindowBridgeRequests: Bool = false
    var hasPendingShellUpdates: Bool = false
    var hasPendingOpenURLs: Bool = false
    var hasPendingOpenWindowRequests: Bool = false
    var hasPendingPanelRequests: Bool = false
    var hasPendingNativeBacklog: Bool = false
    var hasPendingRetirements: Bool = false
    var hasActiveOverlayFade: Bool = false
    var providerTimeoutCapMilliseconds: Int32? = nil
    var hasActiveMainLoop: Bool = false
    var usesMacCocoaRunLoop: Bool = false
  }

  /// Classified wait or continuation action for the end of a desktop loop turn.
  internal enum BlockingStrategy: Sendable, Equatable {
    case stopDueToDurationExpiry
    case continueImmediately
    case waitMainLoop(timeoutMilliseconds: Int32)
    case waitPrimaryHost(timeoutMilliseconds: Int32)
    case waitMacCocoaAppLoop(timeoutMilliseconds: Int32)
    case waitDaemonGate(timeoutMilliseconds: Int32)
  }

  /// Planned outcome for a single turn's wait phase.
  internal struct Plan: Sendable, Equatable {
    let strategy: BlockingStrategy
    let timeoutMilliseconds: Int32
    let shouldRecordIdleWait: Bool
  }

  /// Computes remaining wait milliseconds from `maxDurationSeconds` and `elapsedSeconds`.
  /// Returns `-1` for indefinite waits, `nil` when expired, or `1...Int32.max` rounded up.
  internal static func resolveDeadlineMilliseconds(
    maxDurationSeconds: Double?,
    elapsedSeconds: Double
  ) -> Int32? {
    guard let maxDurationSeconds else { return -1 }
    let remaining = maxDurationSeconds - elapsedSeconds
    guard remaining.isFinite else {
      return (remaining.isNaN || remaining <= 0.0) ? nil : Int32.max
    }
    guard remaining > 0.0 else { return nil }
    let rawMillis = (remaining * 1000.0).rounded(.up)
    if !rawMillis.isFinite || rawMillis >= Double(Int32.max) {
      return Int32.max
    }
    return Int32(max(rawMillis, 1.0))
  }

  /// Applies a non-negative millisecond cap without loosening an already tighter timeout.
  internal static func applyTimeoutCap(_ timeout: Int32, cap: Int32) -> Int32 {
    guard cap >= 0 else { return timeout }
    if timeout < 0 || timeout > cap {
      return cap
    }
    return timeout
  }

  /// Returns `true` when any runnable queue or lifecycle prerequisite requires another turn
  /// without sleeping. Staged startup input awaiting activation is excluded.
  internal static func hasRunnableWork(_ input: Input) -> Bool {
    if input.isReadyToExit || input.hasPendingCommands || input.hasPendingNativeBacklog
      || input.hasPendingRetirements || input.hasPendingStopOrLifecycleWork
    {
      return true
    }
    guard input.hasSession && input.isLive else { return false }
    if input.hasBufferedWindowEvents || input.hasPendingWindowBridgeRequests
      || input.hasPendingShellUpdates || input.hasPendingOpenURLs
    {
      return true
    }
    if input.isAvailableActive
      && (input.hasPendingOpenWindowRequests || input.hasPendingPanelRequests)
    {
      return true
    }
    return false
  }

  /// Produces the turn's blocking plan from deadlines, handoff/generation checks, runnable work,
  /// timeout caps, and active platform loop backend.
  internal static func plan(_ input: Input) -> Plan {
    if input.previousPrimary != input.currentPrimary {
      return Plan(
        strategy: .continueImmediately, timeoutMilliseconds: 0, shouldRecordIdleWait: false)
    }

    var timeout: Int32 = -1
    if input.hasSession && (input.isLive || input.hasStartupTask) && !input.isStopRequested {
      guard
        let remaining = resolveDeadlineMilliseconds(
          maxDurationSeconds: input.maxDurationSeconds,
          elapsedSeconds: input.elapsedSeconds
        )
      else {
        return Plan(
          strategy: .stopDueToDurationExpiry, timeoutMilliseconds: 0, shouldRecordIdleWait: false)
      }
      timeout = remaining
    }

    if hasRunnableWork(input) {
      timeout = 0
    }
    if input.hasActiveOverlayFade {
      timeout = applyTimeoutCap(timeout, cap: overlayFadeTimeoutCapMilliseconds)
    }
    if let providerCap = input.providerTimeoutCapMilliseconds {
      timeout = applyTimeoutCap(timeout, cap: providerCap)
    }

    let shouldRecordIdleWait = input.isAvailableActive && timeout != 0

    if input.hasActiveMainLoop {
      if timeout == 0 {
        return Plan(
          strategy: .continueImmediately, timeoutMilliseconds: 0, shouldRecordIdleWait: false)
      }
      return Plan(
        strategy: .waitMainLoop(timeoutMilliseconds: timeout),
        timeoutMilliseconds: timeout,
        shouldRecordIdleWait: shouldRecordIdleWait
      )
    }

    if input.currentPrimary != nil {
      return Plan(
        strategy: .waitPrimaryHost(timeoutMilliseconds: timeout),
        timeoutMilliseconds: timeout,
        shouldRecordIdleWait: shouldRecordIdleWait
      )
    }

    guard timeout != 0 else {
      return Plan(
        strategy: .continueImmediately, timeoutMilliseconds: 0, shouldRecordIdleWait: false)
    }
    if input.usesMacCocoaRunLoop {
      return Plan(
        strategy: .waitMacCocoaAppLoop(timeoutMilliseconds: timeout),
        timeoutMilliseconds: timeout,
        shouldRecordIdleWait: shouldRecordIdleWait
      )
    }
    return Plan(
      strategy: .waitDaemonGate(timeoutMilliseconds: timeout),
      timeoutMilliseconds: timeout,
      shouldRecordIdleWait: shouldRecordIdleWait
    )
  }
}
