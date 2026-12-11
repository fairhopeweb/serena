internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaInspector
internal import SerenaLayout
private import SerenaMotion
public import SerenaRender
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
  public var inspectorTCPHost: String?
  public var inspectorTCPPort: Int?
  public var hotTokensPath: String?
  public var videoDriverOverride: String?
  public var visible: Bool
  public var maxFrames: Int?
  public var traceLaunch: String
  public var traceHz: Double
  public var enableAccessibility: Bool
  public var maxDurationSeconds: Double?
  public var applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)?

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
    inspectorTCPHost: String? = nil,
    inspectorTCPPort: Int? = nil,
    hotTokensPath: String? = nil,
    videoDriverOverride: String? = nil,
    visible: Bool = true,
    maxFrames: Int? = nil,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    enableAccessibility: Bool = true,
    maxDurationSeconds: Double? = nil,
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)? = nil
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
    self.inspectorTCPHost = inspectorTCPHost
    self.inspectorTCPPort = inspectorTCPPort
    self.hotTokensPath = hotTokensPath
    self.videoDriverOverride = videoDriverOverride
    self.visible = visible
    self.maxFrames = maxFrames
    self.traceLaunch = traceLaunch
    self.traceHz = (traceHz.isFinite && traceHz > 0.0) ? traceHz : 120.0
    self.enableAccessibility = enableAccessibility
    if let duration = maxDurationSeconds, duration.isFinite, duration > 0.0 {
      self.maxDurationSeconds = duration
    } else {
      self.maxDurationSeconds = nil
    }
    self.applyEnvironment = applyEnvironment
  }

  internal var hasInspector: Bool {
    inspectorSocketPath != nil || inspectorTCPPort != nil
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
    var onStop: (@Sendable () -> Void)?
  }

  private let state = Mutex(State())

  public init() {}

  /// Whether `requestStop()` has been called on this controller.
  public var isStopRequested: Bool {
    state.withLock { $0.stopRequested }
  }

  /// Requests graceful exit of the live window loop and immediately wakes OS Thread 0.
  public func requestStop() {
    let (wakeHandle, onStop): ((any WindowWakeHandle)?, (@Sendable () -> Void)?) = state.withLock {
      current in
      current.stopRequested = true
      return (current.wakeHandle, current.onStop)
    }
    onStop?()
    wakeHandle?.wake()
  }

  /// Wakes OS Thread 0 from an idle `waitEvents` sleep without stopping the session.
  public func wake() {
    let wakeHandle = state.withLock { $0.wakeHandle }
    wakeHandle?.wake()
  }

  internal func attachWakeHandle(
    _ handle: any WindowWakeHandle,
    onStop: (@Sendable () -> Void)? = nil
  ) {
    let alreadyStopped: Bool = state.withLock { current in
      current.wakeHandle = handle
      current.onStop = onStop
      return current.stopRequested
    }
    if alreadyStopped {
      onStop?()
      handle.wake()
    }
  }

  internal func detachWakeHandle() {
    state.withLock { current in
      current.wakeHandle = nil
      current.onStop = nil
    }
  }
}

// MARK: - Internal Live Session Coordination Primitives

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
    switch method {
    case "capture.png", "layout.overlay", "pixel.diff", "capture.strip":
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
    default:
      break
    }
    let result = try await wrapped.handle(method: method, params: params)
    switch method {
    case "action.invoke", "input.dispatch", "knob.set", "tokens.patch", "theme.set",
      "window.resize", "scene.switch":
      redrawFlag.markNeeded()
      wakeHandle.wake()
    default:
      break
    }
    return result
  }
}

internal struct LiveAppReadiness: Sendable {
  let needsCommit: Bool
  let hasUnobservedCommit: Bool
  let needsPresent: Bool
  let isCloseRequested: Bool
}

internal struct LiveShellControls: Sendable {
  let activeTextInputRect: LayoutRect?
  let activeCursorStyle: CursorStyle
  let nativeSurfacePlacements: [NativeSurfacePlacement]

  init(
    activeTextInputRect: LayoutRect?,
    activeCursorStyle: CursorStyle,
    nativeSurfacePlacements: [NativeSurfacePlacement] = []
  ) {
    self.activeTextInputRect = activeTextInputRect
    self.activeCursorStyle = activeCursorStyle
    self.nativeSurfacePlacements = nativeSurfacePlacements
  }
}

internal struct LiveBatchOutcome: Sendable {
  let closeRequested: Bool
  let surfaceResized: Bool
  let needsPresent: Bool

  static let empty = Self(closeRequested: false, surfaceResized: false, needsPresent: false)
}

/// Type-erased `@AppActor` host bridge decoupling the non-generic OS Thread 0 event pump and
/// `@RenderActor` presentation pacer from `Root: View` conformances under Swift 6.4
/// `InferIsolatedConformances`.
internal protocol LiveAppHostDriver: Sendable {
  nonisolated var inspectorTarget: (any InspectorTarget)? { get }
  nonisolated var renderPipeline: RenderPipeline { get }
  nonisolated func recordFrameStats(_ stats: FrameStats)
  nonisolated func virtualScrollThresholdSnapshot() -> [NodeID: Double]
  func isUsingHardwareGPU() async -> Bool
  func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor, width: Int, height: Int, presentMode: SurfacePresentMode
  ) async throws
  func setNativeSurfaceParentWindow(_ handle: NativeSurfaceHandle?) async
  func detachWindowSurface() async
  func clearWake() async
  func queryAppReadiness() async -> LiveAppReadiness
  func queryShellControls() async -> LiveShellControls
  func dispatchBatch(
    _ events: [HostEvent],
    elapsedSeconds: @escaping @Sendable () -> Double
  ) async throws -> LiveBatchOutcome
  func dispatchAccessibilityActions(_ actions: [AccessKitIncomingAction]) async -> Int
  func commitScene(at timestamp: Double, collectSemanticTree: Bool) async -> SemanticTree?
  func consumeUnobservedSemanticTree(collectSemanticTree: Bool) async -> SemanticTree?
  func consumePendingPresent() async -> Bool
  func syncVirtualScrollIfNeeded() async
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
  private nonisolated let virtualScrollThresholds = Mutex<[NodeID: Double]>([:])
  internal nonisolated let inspectorTarget: (any InspectorTarget)?
  internal nonisolated let renderPipeline: RenderPipeline

  internal init(
    host: SerenaAppHost<Root>,
    adapter: AppHostInspectorAdapter<Root>?,
    surfaceAttachedCheck: (@AppActor () async -> Bool)? = nil
  ) {
    self.host = host
    self.adapter = adapter
    self.surfaceAttachedCheck = surfaceAttachedCheck
    self.inspectorTarget = adapter
    self.renderPipeline = host.pipeline
  }

  internal nonisolated func recordFrameStats(_ stats: FrameStats) {
    adapter?.recordFrameStats(stats)
  }

  internal nonisolated func virtualScrollThresholdSnapshot() -> [NodeID: Double] {
    virtualScrollThresholds.withLock { $0 }
  }

  @AppActor
  internal func isUsingHardwareGPU() async -> Bool {
    await host.isUsingHardwareGPU
  }

  @AppActor
  internal func attachWindowSurface(
    _ descriptor: NativeSurfaceDescriptor, width: Int, height: Int, presentMode: SurfacePresentMode
  ) async throws {
    try await host.attachWindowSurface(
      descriptor, width: width, height: height, presentMode: presentMode
    )
  }

  @AppActor
  internal func setNativeSurfaceParentWindow(_ handle: NativeSurfaceHandle?) async {
    host.nativeSurfaceParentWindow = handle
  }

  @AppActor
  internal func detachWindowSurface() async {
    await host.detachWindowSurface()
  }

  @AppActor
  internal func clearWake() async {
    host.teardownNativeSurfaces()
    host.setOnWakeNeeded(nil)
    await renderPipeline.setLiveWakeHandler(nil)
  }

  @AppActor
  internal func queryAppReadiness() -> LiveAppReadiness {
    LiveAppReadiness(
      needsCommit: host.needsCommit,
      hasUnobservedCommit: host.session.commitCount != lastObservedCommitID,
      needsPresent: host.needsPresent || pendingSwapchainPresentFromSnapshot,
      isCloseRequested: host.isCloseRequested
    )
  }

  @AppActor
  internal func queryShellControls() -> LiveShellControls {
    LiveShellControls(
      activeTextInputRect: host.activeTextInputRect,
      activeCursorStyle: host.activeCursorStyle,
      nativeSurfacePlacements: host.nativeSurfacePlacements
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
  internal func commitScene(
    at timestamp: Double,
    collectSemanticTree: Bool
  ) async -> SemanticTree? {
    let commitID = await host.commit(at: timestamp)
    publishVirtualScrollThresholds()
    let changed = commitID > 0 && commitID != lastObservedCommitID
    if commitID > 0 {
      lastObservedCommitID = commitID
    }
    return (collectSemanticTree && changed) ? host.semanticTree : nil
  }

  @AppActor
  internal func consumeUnobservedSemanticTree(collectSemanticTree: Bool) -> SemanticTree? {
    let commitID = host.session.commitCount
    guard commitID > 0 && commitID != lastObservedCommitID else { return nil }
    lastObservedCommitID = commitID
    publishVirtualScrollThresholds()
    return collectSemanticTree ? host.semanticTree : nil
  }

  @AppActor
  internal func consumePendingPresent() -> Bool {
    let pending = host.consumeNeedsPresent() || pendingSwapchainPresentFromSnapshot
    pendingSwapchainPresentFromSnapshot = false
    return pending
  }

  @AppActor
  internal func syncVirtualScrollIfNeeded() async {
    await host.syncVirtualScrollOffsetsIfNeeded()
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

  @AppActor
  private func publishVirtualScrollThresholds() {
    let next = host.virtualScrollSyncThresholds
    virtualScrollThresholds.withLock { $0 = next }
  }
}

/// Dedicated-thread shell pump actor running `LiveWindowSession.runShellPumpLoop` off `@MainActor`
/// and off Swift's cooperative pool for async `LiveWindowSession.run(...)` callers.
internal actor ShellPumpThread {
  nonisolated let executor: DedicatedThreadExecutor

  init() {
    self.executor = DedicatedThreadExecutor(name: "serena.shell.pump")
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  nonisolated func stop() {
    executor.stop()
  }

  func runPump(
    context: LiveWindowSession.LoopContext,
    initialShellSync: LiveWindowSession.ShellSyncState
  ) -> LiveWindowSession.ShellSyncState {
    var shellSync = initialShellSync
    LiveWindowSession.runShellPumpLoop(context: context, shellSync: &shellSync)
    return shellSync
  }
}

extension LiveWindowSession {
  internal static func setLiveWakeHandler<Root: View>(
    on host: SerenaAppHost<Root>,
    _ handler: @escaping @Sendable () -> Void
  ) async {
    await host.pipeline.setLiveWakeHandler(handler)
  }

  internal static func renderAndPresentInitialFrame(
    driver: any LiveAppHostDriver,
    at timestamp: Double
  ) async throws -> SurfaceFrameStatus {
    let (stats, status) = try await driver.renderPipeline.renderAndPresentFrame(
      at: timestamp,
      recordTrace: false
    )
    driver.recordFrameStats(stats)
    return status
  }
}

extension HeadlessSession {
  internal func resetTrace(hz: Double) async {
    await host.pipeline.resetTrace(hz: hz)
  }

  internal func traceSummary() async -> (frameCount: Int, hasHitch: Bool) {
    let trace = await host.pipeline.trace
    return (trace.frameCount, trace.hasHitch())
  }
}
