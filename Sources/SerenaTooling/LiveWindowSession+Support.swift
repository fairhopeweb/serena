internal import SerenaA11y
public import SerenaGPU
internal import SerenaHost
internal import SerenaInspector
internal import SerenaLayout
internal import SerenaRuntime
public import SerenaUI
internal import ServiceLifecycle
private import Synchronization

/// Configuration for running a live interactive desktop window via `LiveWindowSession`.
public struct LiveWindowConfig: Sendable {
  public var title: String
  public var width: Int
  public var height: Int
  public var scale: Float
  public var presentMode: SurfacePresentMode
  public var theme: Theme
  public var baseTheme: Theme?
  public var reducedMotion: Bool
  public var preferNativeWebGPU: Bool
  public var inspectorSocketPath: String?
  public var hotTokensPath: String?
  public var videoDriverOverride: String?
  public var visible: Bool
  public var maxFrames: Int?
  public var traceLaunch: String
  public var traceHz: Double
  public var enableAccessibility: Bool

  public init(
    title: String = "Serena",
    width: Int = 800,
    height: Int = 600,
    scale: Float = 1.0,
    presentMode: SurfacePresentMode = .fifo,
    theme: Theme = .light,
    baseTheme: Theme? = nil,
    reducedMotion: Bool = false,
    preferNativeWebGPU: Bool = true,
    inspectorSocketPath: String? = nil,
    hotTokensPath: String? = nil,
    videoDriverOverride: String? = nil,
    visible: Bool = true,
    maxFrames: Int? = nil,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    enableAccessibility: Bool = true
  ) {
    self.title = title
    self.width = max(width, 1)
    self.height = max(height, 1)
    self.scale = (scale.isFinite && scale > 0.0) ? min(max(scale, 0.25), 16.0) : 1.0
    self.presentMode = presentMode
    self.theme = theme
    self.baseTheme = baseTheme
    self.reducedMotion = reducedMotion
    self.preferNativeWebGPU = preferNativeWebGPU
    self.inspectorSocketPath = inspectorSocketPath
    self.hotTokensPath = hotTokensPath
    self.videoDriverOverride = videoDriverOverride
    self.visible = visible
    self.maxFrames = maxFrames
    self.traceLaunch = traceLaunch
    self.traceHz = (traceHz.isFinite && traceHz > 0.0) ? traceHz : 120.0
    self.enableAccessibility = enableAccessibility
  }
}

/// Telemetry summary returned when `LiveWindowSession.run(...)` exits cleanly.
public struct LiveWindowStats: Sendable, Equatable {
  public let framesPresented: Int
  public let idleWaits: Int
  public let eventsDispatched: Int
  public let usedHardwareSurface: Bool
  public let videoDriver: String
  public let a11yUpdatesSubmitted: Int
  public let a11yActionsDispatched: Int

  public init(
    framesPresented: Int,
    idleWaits: Int,
    eventsDispatched: Int,
    usedHardwareSurface: Bool,
    videoDriver: String,
    a11yUpdatesSubmitted: Int = 0,
    a11yActionsDispatched: Int = 0
  ) {
    self.framesPresented = framesPresented
    self.idleWaits = idleWaits
    self.eventsDispatched = eventsDispatched
    self.usedHardwareSurface = usedHardwareSurface
    self.videoDriver = videoDriver
    self.a11yUpdatesSubmitted = a11yUpdatesSubmitted
    self.a11yActionsDispatched = a11yActionsDispatched
  }
}

/// Thread-safe handle allowing tests, signals, or background services to stop or wake a running
/// `LiveWindowSession` from any task or OS thread without lock inversion.
public final class LiveWindowController: Sendable {
  private struct State: Sendable {
    var stopRequested: Bool = false
    var wakeHandle: (any WindowWakeHandle)?
  }

  private let state = Mutex(State())

  public init() {}

  /// Whether `requestStop()` has been called on this controller.
  public var isStopRequested: Bool {
    state.withLock { $0.stopRequested }
  }

  /// Requests graceful exit of the live window loop and immediately wakes OS Thread 0.
  public func requestStop() {
    let wakeHandle: (any WindowWakeHandle)? = state.withLock { current in
      current.stopRequested = true
      return current.wakeHandle
    }
    wakeHandle?.wake()
  }

  /// Wakes OS Thread 0 from an idle `waitEvents` sleep without stopping the session.
  public func wake() {
    let wakeHandle = state.withLock { $0.wakeHandle }
    wakeHandle?.wake()
  }

  internal func attachWakeHandle(_ handle: any WindowWakeHandle) {
    let alreadyStopped: Bool = state.withLock { current in
      current.wakeHandle = handle
      return current.stopRequested
    }
    if alreadyStopped {
      handle.wake()
    }
  }

  internal func detachWakeHandle() {
    state.withLock { $0.wakeHandle = nil }
  }
}

// MARK: - Internal Live Session Coordination Primitives

internal final class LiveRedrawFlag: Sendable {
  private let pending = Mutex(false)

  internal func markNeeded() {
    pending.withLock { $0 = true }
  }

  internal func consume() -> Bool {
    pending.withLock { flag in
      let value = flag
      flag = false
      return value
    }
  }
}

internal final class LiveErrorBox: Sendable {
  private struct State: Sendable {
    var error: (any Error)?
    var teardownStarted: Bool = false
  }

  private let storage = Mutex(State())

  internal func markTeardownStarted() {
    storage.withLock { $0.teardownStarted = true }
  }

  internal func storeCallbackError(_ error: any Error) {
    if error is CancellationError {
      return
    }
    storage.withLock { current in
      guard !current.teardownStarted, current.error == nil else {
        return
      }
      current.error = error
    }
  }

  internal func take() -> (any Error)? {
    storage.withLock { current in
      let existing = current.error
      current.error = nil
      return existing
    }
  }
}

/// Thin `InspectorTarget` decorator forwarding mutating inspector RPCs into a live window wakeup
/// and ensuring `capture.png` reads a fresh framebuffer even when presenting to a hardware surface.
internal final class WakeForwardingInspectorTarget: InspectorTarget, Sendable {
  private let wrapped: any InspectorTarget
  private let wakeHandle: any WindowWakeHandle
  private let redrawFlag: LiveRedrawFlag
  private let prepareCapturePNG: @Sendable () async throws -> Void
  private let hasUnobservedCommit: @Sendable () async -> Bool

  internal init(
    wrapped: any InspectorTarget,
    wakeHandle: any WindowWakeHandle,
    redrawFlag: LiveRedrawFlag,
    prepareCapturePNG: @escaping @Sendable () async throws -> Void,
    hasUnobservedCommit: @escaping @Sendable () async -> Bool = { false }
  ) {
    self.wrapped = wrapped
    self.wakeHandle = wakeHandle
    self.redrawFlag = redrawFlag
    self.prepareCapturePNG = prepareCapturePNG
    self.hasUnobservedCommit = hasUnobservedCommit
  }

  internal func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    if method == "capture.png" {
      do {
        try await prepareCapturePNG()
        let result = try await wrapped.handle(method: method, params: params)
        if await hasUnobservedCommit() {
          redrawFlag.markNeeded()
          wakeHandle.wake()
        }
        return result
      } catch {
        if await hasUnobservedCommit() {
          redrawFlag.markNeeded()
          wakeHandle.wake()
        }
        throw error
      }
    }
    let result = try await wrapped.handle(method: method, params: params)
    switch method {
    case "action.invoke", "input.dispatch", "knob.set":
      redrawFlag.markNeeded()
      wakeHandle.wake()
    default:
      break
    }
    return result
  }
}

/// `ServiceLifecycle.Service` translating `ServiceGroup` graceful shutdown signals (`SIGINT` /
/// `SIGTERM`) into `LiveWindowController.requestStop()` so OS Thread 0 exits cleanly.
internal final class LiveShutdownBridgeService: Service, Sendable {
  private let controller: LiveWindowController

  internal init(controller: LiveWindowController) {
    self.controller = controller
  }

  internal func run() async throws {
    try? await gracefulShutdown()
    controller.requestStop()
  }
}

internal struct LiveLoopReadiness: Sendable {
  let needsCommit: Bool
  let needsPresent: Bool
  let hasActiveAnimations: Bool
  let isCloseRequested: Bool
}

internal struct LiveShellControls: Sendable {
  let activeTextInputRect: LayoutRect?
  let activeCursorStyle: CursorStyle
}

internal struct LiveBatchOutcome: Sendable {
  let closeRequested: Bool
  let surfaceResized: Bool
  let needsPresent: Bool

  static let empty = Self(closeRequested: false, surfaceResized: false, needsPresent: false)
}

internal struct LivePresentOutcome: Sendable {
  let status: SurfaceFrameStatus
  let committedSemanticTree: SemanticTree?
}

/// Type-erased `@AppActor` host bridge decoupling the non-generic `@MainActor` (OS Thread 0)
/// event pump from `Root: View` conformances under Swift 6.4 `InferIsolatedConformances`.
internal protocol LiveAppHostDriver: Sendable {
  nonisolated var inspectorTarget: (any InspectorTarget)? { get }
  func isUsingHardwareGPU() async -> Bool
  func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode
  ) async throws
  func resizeWindowSurface(width: Int, height: Int) async throws
  func detachWindowSurface() async
  func clearWake() async
  func queryReadiness() async -> LiveLoopReadiness
  func queryShellControls() async -> LiveShellControls
  func dispatchBatch(
    _ events: [HostEvent],
    elapsedSeconds: @escaping @Sendable () -> Double
  ) async throws -> LiveBatchOutcome
  func dispatchAccessibilityActions(_ actions: [AccessKitIncomingAction]) async -> Int
  func presentFrame(
    at timestamp: Double,
    collectSemanticTree: Bool
  ) async throws -> LivePresentOutcome
  func applyHotTokens(loader: TokenPatchLoader, baseTheme: Theme) async throws -> Bool
  func renderOffscreenSnapshotIfSurfaceAttached(at timestamp: Double) async throws
  func hasUnobservedCommit() async -> Bool
}

@AppActor
internal final class LiveAppHostDriverBox<Root: View>: LiveAppHostDriver {
  private let host: SerenaAppHost<Root>
  private let adapter: AppHostInspectorAdapter<Root>?
  private let surfaceAttachedCheck: (@AppActor () async -> Bool)?
  private var lastObservedCommitID: UInt64 = 0
  private var pendingSwapchainPresentFromSnapshot: Bool = false
  internal nonisolated let inspectorTarget: (any InspectorTarget)?

  internal init(
    host: SerenaAppHost<Root>,
    adapter: AppHostInspectorAdapter<Root>?,
    surfaceAttachedCheck: (@AppActor () async -> Bool)? = nil
  ) {
    self.host = host
    self.adapter = adapter
    self.surfaceAttachedCheck = surfaceAttachedCheck
    self.inspectorTarget = adapter
  }

  @AppActor
  internal func isUsingHardwareGPU() async -> Bool {
    await host.isUsingHardwareGPU
  }

  @AppActor
  internal func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor,
    width: Int,
    height: Int,
    presentMode: SurfacePresentMode
  ) async throws {
    try await host.attachWindowSurface(
      descriptor, width: width, height: height, presentMode: presentMode
    )
  }

  @AppActor
  internal func resizeWindowSurface(width: Int, height: Int) async throws {
    try await host.resizeWindowSurface(width: width, height: height)
  }

  @AppActor
  internal func detachWindowSurface() async {
    await host.detachWindowSurface()
  }

  @AppActor
  internal func clearWake() async {
    host.setOnWakeNeeded(nil)
  }

  @AppActor
  internal func queryReadiness() async -> LiveLoopReadiness {
    let needsCommit = host.needsCommit || (host.session.commitCount != lastObservedCommitID)
    let needsPresent = host.needsPresent || pendingSwapchainPresentFromSnapshot
    let closeRequested = host.isCloseRequested
    let animating = await host.hasActiveAnimations
    return LiveLoopReadiness(
      needsCommit: needsCommit,
      needsPresent: needsPresent,
      hasActiveAnimations: animating,
      isCloseRequested: closeRequested
    )
  }

  @AppActor
  internal func queryShellControls() async -> LiveShellControls {
    LiveShellControls(
      activeTextInputRect: host.activeTextInputRect,
      activeCursorStyle: host.activeCursorStyle
    )
  }

  @AppActor
  internal func dispatchBatch(
    _ events: [HostEvent],
    elapsedSeconds: @escaping @Sendable () -> Double
  ) async throws -> LiveBatchOutcome {
    let coalesced = LiveWindowSession.coalesceScrollEvents(events)
    var closeRequested = false
    var surfaceResized = false
    for event in coalesced {
      try await host.dispatch(event, at: elapsedSeconds())
      switch event {
      case .closeRequested:
        closeRequested = true
      case .resize, .scaleChange:
        surfaceResized = true
      default:
        break
      }
    }
    return LiveBatchOutcome(
      closeRequested: closeRequested || host.isCloseRequested,
      surfaceResized: surfaceResized,
      needsPresent: host.needsPresent || pendingSwapchainPresentFromSnapshot
    )
  }

  @AppActor
  internal func dispatchAccessibilityActions(_ actions: [AccessKitIncomingAction]) async -> Int {
    for action in actions {
      _ = await host.invokeSemanticAction(
        action.action,
        on: action.targetID,
        value: action.stringValue
      )
    }
    return actions.count
  }

  @AppActor
  internal func presentFrame(
    at timestamp: Double,
    collectSemanticTree: Bool
  ) async throws -> LivePresentOutcome {
    let didCommit = host.needsCommit
    pendingSwapchainPresentFromSnapshot = false
    let (stats, status) = try await host.presentCurrentFrame(at: timestamp, recordTrace: false)
    adapter?.recordFrameStats(stats)
    let commitChanged = didCommit || (stats.commitID != lastObservedCommitID)
    if commitChanged && stats.commitID > 0 {
      lastObservedCommitID = stats.commitID
    }
    let committedTree =
      (collectSemanticTree && commitChanged && stats.commitID > 0) ? host.semanticTree : nil
    return LivePresentOutcome(status: status, committedSemanticTree: committedTree)
  }

  @AppActor
  internal func applyHotTokens(loader: TokenPatchLoader, baseTheme: Theme) async throws -> Bool {
    try loader.applyIfChanged(to: host, baseTheme: baseTheme)
  }

  @AppActor
  internal func renderOffscreenSnapshotIfSurfaceAttached(at timestamp: Double) async throws {
    let isAttached: Bool
    if let surfaceAttachedCheck {
      isAttached = await surfaceAttachedCheck()
    } else {
      isAttached = await host.hasAttachedWindowSurface
    }
    guard isAttached else { return }
    if host.needsPresent {
      pendingSwapchainPresentFromSnapshot = true
    }
    if host.needsCommit {
      _ = try await host.commitAndRender(at: timestamp, recordTrace: false)
    } else {
      _ = try await host.renderFrame(at: timestamp, recordTrace: false)
    }
  }

  @AppActor
  internal func hasUnobservedCommit() async -> Bool {
    host.session.commitCount != lastObservedCommitID || pendingSwapchainPresentFromSnapshot
  }
}

extension LiveWindowSession {
  /// Coalesces consecutive incremental `.scroll` events with matching `position`, `modifiers`,
  /// `phase`, and `isPrecise` when their summed `delta` remains finite, keeping the latest
  /// `timestamp` and preserving exact ordering across panes, phases, and non-scroll events.
  internal static func coalesceScrollEvents(_ events: [HostEvent]) -> [HostEvent] {
    guard events.count > 1 else { return events }
    var coalesced: [HostEvent] = []
    coalesced.reserveCapacity(events.count)
    for event in events {
      if case .scroll(let next) = event,
        case .scroll(let previous)? = coalesced.last,
        Self.canCoalesceScroll(previous, with: next),
        let mergedDelta = Self.finiteScrollDeltaSum(previous.delta, next.delta)
      {
        let merged = ScrollEvent(
          position: next.position,
          delta: mergedDelta,
          phase: next.phase,
          momentumPhase: next.momentumPhase,
          isPrecise: next.isPrecise,
          hasNativePhases: next.hasNativePhases,
          modifiers: next.modifiers,
          timestamp: next.timestamp
        )
        coalesced[coalesced.count - 1] = .scroll(merged)
      } else {
        coalesced.append(event)
      }
    }
    return coalesced
  }

  private static func canCoalesceScroll(_ previous: ScrollEvent, with next: ScrollEvent) -> Bool {
    let isIncremental: Bool
    switch previous.phase {
    case .changed, .discrete:
      isIncremental = true
    case .momentum:
      isIncremental = previous.momentumPhase == .changed
    case .mayBegin, .began, .ended, .cancelled:
      isIncremental = false
    }
    return isIncremental
      && previous.position == next.position
      && previous.modifiers == next.modifiers
      && previous.phase == next.phase
      && previous.momentumPhase == next.momentumPhase
      && previous.isPrecise == next.isPrecise
      && previous.hasNativePhases == next.hasNativePhases
  }

  private static func finiteScrollDeltaSum(
    _ lhs: SIMD2<Float>,
    _ rhs: SIMD2<Float>
  ) -> SIMD2<Float>? {
    guard lhs.x.isFinite, lhs.y.isFinite, rhs.x.isFinite, rhs.y.isFinite else { return nil }
    let sumX = lhs.x + rhs.x
    let sumY = lhs.y + rhs.y
    guard sumX.isFinite, sumY.isFinite else { return nil }
    return SIMD2(sumX, sumY)
  }
}
