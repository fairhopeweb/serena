private import SerenaA11y
public import SerenaCore
private import SerenaGPU
public import SerenaHostSPI
public import SerenaLayout
private import SerenaMotion
public import SerenaRender
public import SerenaRuntime
public import SerenaUI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// Deterministic `@AppActor` verification and `Swift Testing` harness driving `SerenaAppHost`
/// with a `VirtualClock` across both `@AppActor` and `@RenderActor`.
@AppActor
public final class HeadlessSession<Root: View> {
  /// Maximum duration advanced in a single `advance(by:)` or `recordTrace(for:)` call (24 hours).
  package static var maxAdvanceSeconds: Double { 86_400.0 }
  /// Maximum deterministic simulation steps executed in one `advance(by:)` or `recordTrace(for:)`.
  package static var maxStepCount: Int { 1_000_000 }

  public let host: SerenaAppHost<Root>

  /// Wraps an already constructed `SerenaAppHost`.
  package init(host: SerenaAppHost<Root>) {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    self.host = host
  }

  /// Starts a headless session for `root` and performs the initial layout commit and render.
  public init(
    width: Int = 800,
    height: Int = 600,
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    preferNativeWebGPU: Bool = false,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    appStorageProvider: (any AppStorageProvider)? = nil,
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)? = nil,
    root: () -> Root
  ) async throws {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    var resolvedTheme = theme
    var resolvedReducedMotion = reducedMotion
    if let applyEnvironment {
      var preview = EnvironmentValues(theme: theme, reducedMotion: reducedMotion)
      applyEnvironment(&preview)
      resolvedTheme = preview.theme
      resolvedReducedMotion = preview.reducedMotion
    }
    let createdHost = await SerenaAppHost.start(
      root: root(),
      width: width,
      height: height,
      scale: scale,
      theme: resolvedTheme,
      reducedMotion: resolvedReducedMotion,
      clock: clock,
      preferNativeWebGPU: preferNativeWebGPU,
      traceLaunch: traceLaunch,
      traceHz: traceHz,
      appStorageProvider: appStorageProvider ?? MemoryAppStorageProvider()
    )
    createdHost.applySceneEnvironment { env in
      env.isHeadlessSession = true
      applyEnvironment?(&env)
    }
    self.host = createdHost
    _ = try await createdHost.commitAndRender(at: clock.now.seconds, recordTrace: false)
  }

  /// Convenience initializer accepting a `(width, height)` tuple.
  public convenience init(
    size: (Int, Int),
    scale: Float = 1.0,
    theme: Theme = .light,
    reducedMotion: Bool = false,
    clock: VirtualClock = VirtualClock(),
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)? = nil,
    root: () -> Root
  ) async throws {
    try await self.init(
      width: size.0,
      height: size.1,
      scale: scale,
      theme: theme,
      reducedMotion: reducedMotion,
      clock: clock,
      applyEnvironment: applyEnvironment,
      root: root
    )
  }

  public var clock: VirtualClock { host.clock }
  public var viewport: SIMD2<Float> { host.environment.viewportSize }
  public var scale: Float { host.scale }
  public var theme: Theme { host.environment.theme }

  /// Returns the cumulative evaluation count of an `ObservedSubtree` debug ID, including its
  /// initial evaluation. Subtract a baseline to measure re-evaluations over an interaction.
  /// IDs that have never been evaluated return zero.
  public func subtreeEvaluationCount(for id: String) -> Int {
    host.evaluationCount(forSubtree: id)
  }

  /// Post-layout native surface placements published by the underlying `SerenaAppHost`.
  package var nativeSurfacePlacements: [NativeSurfacePlacement] {
    host.nativeSurfacePlacements
  }

  /// Updates the active theme and flushes a fresh commit + render immediately.
  public func setTheme(_ theme: Theme) async throws {
    host.setTheme(theme)
    _ = try await host.commitAndRender(at: clock.now.seconds, recordTrace: false)
  }

  /// Dispatches an incoming deep-link URL string through `HostEvent.openURL`, settles any
  /// resulting UI mutations into a rendered frame, and returns the `OpenURLAction.Result`.
  @discardableResult
  public func openURL(_ urlString: String) async throws -> OpenURLAction.Result {
    try await flushIfNeeded()
    let now = clock.now.seconds
    try await host.dispatch(.openURL(urlString), at: now)
    let result = host.lastOpenURLResult ?? .systemAction
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
    return result
  }

  /// Dispatches an incoming deep-link `URL` through `HostEvent.openURL`, settles any resulting
  /// UI mutations into a rendered frame, and returns the `OpenURLAction.Result`.
  @discardableResult
  public func openURL(_ url: URL) async throws -> OpenURLAction.Result {
    try await openURL(url.absoluteString)
  }

  /// Invokes semantic `.press` on the node identified by `id` and commits any resulting update.
  @discardableResult
  public func press(id key: String) async throws -> Bool {
    try await invokeAction(.press, on: key)
  }

  /// Invokes semantic `.focus` on the node identified by `id` and commits any resulting update.
  @discardableResult
  public func focus(id key: String) async throws -> Bool {
    try await invokeAction(.focus, on: key)
  }

  private func invokeAction(_ action: SemanticAction, on key: String) async throws -> Bool {
    try await flushIfNeeded()
    let applied = await host.invokeSemanticAction(action, on: key)
    if applied || host.needsCommit {
      _ = try await host.commitAndRender(at: clock.now.seconds, recordTrace: false)
    }
    return applied
  }

  /// Types UTF-8 `text` into the currently focused view by dispatching synthetic key events.
  public func type(_ text: String) async throws {
    try await flushIfNeeded()
    let now = clock.now.seconds
    for character in text {
      let event: KeyEvent
      if character == "\n" || character == "\r" || character == "\r\n" {
        event = KeyEvent(code: .enter, text: nil, isDown: true, timestamp: now)
      } else if character == "\t" {
        event = KeyEvent(code: .tab, text: nil, isDown: true, timestamp: now)
      } else {
        event = KeyEvent(
          code: KeyCode.printable(character) ?? .unknown,
          text: String(character),
          isDown: true,
          timestamp: now
        )
      }
      try await host.dispatch(.key(event), at: now)
    }
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
  }

  /// Dispatches a key press + release pair for `code` and commits any resulting update.
  public func key(
    _ code: KeyCode,
    modifiers: KeyModifiers = [],
    text: String? = nil
  ) async throws {
    try await flushIfNeeded()
    let now = clock.now.seconds
    try await host.dispatch(
      .key(KeyEvent(code: code, text: text, modifiers: modifiers, isDown: true, timestamp: now)),
      at: now
    )
    try await host.dispatch(
      .key(KeyEvent(code: code, text: text, modifiers: modifiers, isDown: false, timestamp: now)),
      at: now
    )
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
  }

  /// Dispatches a synthetic pointer press + release click at logical `point`.
  public func click(
    at point: SIMD2<Float>,
    button: PointerButton = .primary,
    clickCount: Int = 1,
    modifiers: KeyModifiers = []
  ) async throws {
    try await flushIfNeeded()
    let now = clock.now.seconds
    let down = PointerEvent(
      position: point, button: button, phase: .down, clickCount: clickCount,
      modifiers: modifiers, timestamp: now
    )
    let up = PointerEvent(
      position: point, button: button, phase: .up, clickCount: clickCount,
      modifiers: modifiers, timestamp: now
    )
    try await host.dispatch(.pointer(down), at: now)
    try await host.dispatch(.pointer(up), at: now)
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
  }

  /// Delivers a pinch phase at a logical window position. Deltas are relative to the last scale.
  public func magnify(
    at point: SIMD2<Float>, delta: Float, phase: GestureInputPhase = .changed
  ) async throws {
    try await flushIfNeeded()
    let now = clock.now.seconds
    let event = MagnifyEvent(delta: delta, position: point, phase: phase)
    try await host.dispatch(.magnify(event), at: now)
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
  }

  /// Dispatches a synthetic scroll gesture at logical `point` with `delta`.
  public func scroll(
    at point: SIMD2<Float>,
    delta: SIMD2<Float>,
    phase: ScrollInputPhase = .changed,
    modifiers: KeyModifiers = []
  ) async throws {
    try await flushIfNeeded()
    let now = clock.now.seconds
    let event = ScrollEvent(
      position: point, delta: delta, phase: phase, modifiers: modifiers, timestamp: now
    )
    try await host.dispatch(.scroll(event), at: now)
    if host.needsCommit {
      _ = try await host.commitAndRender(at: now, recordTrace: false)
    }
  }
}

extension HeadlessSession {
  /// Advances `VirtualClock` by `duration` in deterministic `fps` steps and renders each step.
  @discardableResult
  public func advance(
    by duration: Duration,
    fps: Double = 120.0,
    recordTrace: Bool = false
  ) async throws -> FrameStats {
    let safeFPS = Self.sanitizeFPS(fps)
    let clampedSeconds = Self.clampedAdvanceSeconds(duration)
    try await flushIfNeeded()
    if clampedSeconds <= 1e-12 {
      return try await stepFrame(at: clock.now.seconds, recordTrace: recordTrace)
    }

    let (stepCount, targetInstant, stepDuration) = Self.stepPlan(
      duration: duration,
      clampedSeconds: clampedSeconds,
      start: clock.now,
      fps: safeFPS
    )
    var lastStats: FrameStats?
    for step in 1...stepCount {
      let nextInstant =
        step == stepCount
        ? targetInstant
        : min(clock.now.advanced(by: stepDuration), targetInstant)
      if nextInstant > clock.now {
        clock.advance(to: nextInstant)
      }
      lastStats = try await stepFrame(at: clock.now.seconds, recordTrace: recordTrace)
    }
    if let lastStats {
      return lastStats
    }
    return try await stepFrame(at: clock.now.seconds, recordTrace: recordTrace)
  }

  /// Steps frames at `fps` until all commits, springs, and scroll physics settle or `maxFrames`
  /// is reached. Returns the number of frames rendered.
  @discardableResult
  public func settle(
    maxFrames: Int = 240,
    fps: Double = 120.0,
    recordTrace: Bool = false
  ) async throws -> Int {
    let limit = max(maxFrames, 1)
    let safeFPS = Self.sanitizeFPS(fps)
    let dt = Duration.seconds(1.0 / safeFPS)

    let existingTraceFrames = await host.pipeline.trace.frameCount
    let recordInitial = recordTrace && existingTraceFrames == 0
    var stats = try await stepFrame(at: clock.now.seconds, recordTrace: recordInitial)
    var rendered = 1

    while rendered < limit && (host.needsCommit || stats.activeAnimations > 0) {
      clock.advance(by: dt)
      stats = try await stepFrame(at: clock.now.seconds, recordTrace: recordTrace)
      rendered += 1
    }
    return rendered
  }

  /// Captures the current presented framebuffer encoded as a valid RGBA8 PNG.
  public func snapPNG(
    compression: PNGCodec.Compression = .fixedHuffman
  ) async throws -> [UInt8] {
    try await flushIfNeeded()
    return try await host.pipeline.capturePNG(compression: compression)
  }

  /// Returns a snapshot of the current presented `RGBA8Framebuffer`.
  public func framebuffer() async throws -> RGBA8Framebuffer {
    try await flushIfNeeded()
    return await host.pipeline.framebuffer()
  }

  /// Exports the current semantic + layout + `#fileID:#line` provenance tree as JSON.
  public func treeJSON(
    includeProvenance: Bool = true,
    includeBounds: Bool = true
  ) async throws -> String {
    try await flushIfNeeded()
    return host.semanticTreeJSON(
      includeProvenance: includeProvenance,
      includeBounds: includeBounds
    )
  }

  /// Performs pixel-to-provenance hit testing at logical `point`.
  package func pick(at point: SIMD2<Float>) async throws -> PickResult {
    try await flushIfNeeded()
    return await host.pick(at: point)
  }

  /// Returns the structured `LayoutExplanation` for the node with author `key`.
  public func explainLayout(key: String) async throws -> LayoutExplanation? {
    try await flushIfNeeded()
    return host.explainLayout(key: key)
  }

  /// Records a fresh deterministic `MotionTrace` across `duration` at `fps` and audits velocity
  /// jumps and frame pacing.
  public func recordTrace(
    for duration: Duration,
    fps: Double = 120.0
  ) async throws -> MotionAuditReport {
    let safeFPS = Self.sanitizeFPS(fps)
    let clampedSeconds = Self.clampedAdvanceSeconds(duration)
    try await flushIfNeeded()

    await host.pipeline.resetTrace(hz: safeFPS)
    var seenNodes: Set<NodeID> = []
    var keyMap: [String: NodeID] = [:]

    _ = try await stepFrame(at: clock.now.seconds, recordTrace: true)
    collectKnownNodes(into: &seenNodes, keyMap: &keyMap)

    if clampedSeconds > 1e-12 {
      let (stepCount, targetInstant, stepDuration) = Self.stepPlan(
        duration: duration,
        clampedSeconds: clampedSeconds,
        start: clock.now,
        fps: safeFPS
      )
      for step in 1...stepCount {
        let nextInstant =
          step == stepCount
          ? targetInstant
          : min(clock.now.advanced(by: stepDuration), targetInstant)
        if nextInstant > clock.now {
          clock.advance(to: nextInstant)
        }
        _ = try await stepFrame(at: clock.now.seconds, recordTrace: true)
        collectKnownNodes(into: &seenNodes, keyMap: &keyMap)
      }
    }

    let trace = await host.pipeline.trace
    let worstJump = Self.aggregateMaxVelocityJump(trace: trace, nodeIDs: seenNodes)
    return MotionAuditReport(
      trace: trace,
      keyToNodeID: keyMap,
      maxVelocityJump: worstJump,
      hasHitch: trace.hasHitch(),
      fps: safeFPS,
      durationSeconds: clampedSeconds
    )
  }

  /// Captures `count` sequential framebuffers spaced by `1 / fps`.
  public func captureFrames(
    count: Int,
    fps: Double = 30.0
  ) async throws -> [RGBA8Framebuffer] {
    let frameCount = max(count, 1)
    let safeFPS = Self.sanitizeFPS(fps)
    let dt = Duration.seconds(1.0 / safeFPS)

    try await flushIfNeeded()
    var frames: [RGBA8Framebuffer] = []
    frames.reserveCapacity(frameCount)
    frames.append(await host.pipeline.framebuffer())

    if frameCount > 1 {
      for _ in 1..<frameCount {
        clock.advance(by: dt)
        _ = try await stepFrame(at: clock.now.seconds, recordTrace: false)
        frames.append(await host.pipeline.framebuffer())
      }
    }
    return frames
  }

  /// Captures `frames` snapshots at `fps` and composes them into a PNG contact strip.
  public func captureStrip(
    frames count: Int,
    fps: Double = 30.0,
    columns: Int = 4,
    separatorWidth: Int = 1
  ) async throws -> [UInt8] {
    let captured = try await captureFrames(count: count, fps: fps)
    return try ContactStripComposer.encodePNG(
      captured,
      columns: columns,
      separatorWidth: separatorWidth
    )
  }
}

extension HeadlessSession {
  package func resetTrace(hz: Double) async {
    await host.pipeline.resetTrace(hz: hz)
  }

  package func traceSummary() async -> (frameCount: Int, hasHitch: Bool) {
    let trace = await host.pipeline.trace
    return (trace.frameCount, trace.hasHitch())
  }

  package func flushIfNeeded() async throws {
    let rendered = await host.pipeline.renderedFrameCount
    if host.needsCommit || rendered == 0 {
      _ = try await host.commitAndRender(at: clock.now.seconds, recordTrace: false)
    }
  }

  @discardableResult
  package func stepFrame(at timestamp: Double, recordTrace: Bool) async throws -> FrameStats {
    let rendered = await host.pipeline.renderedFrameCount
    if host.needsCommit || rendered == 0 {
      return try await host.commitAndRender(at: timestamp, recordTrace: recordTrace)
    }
    return try await host.renderFrame(at: timestamp, recordTrace: recordTrace)
  }

  private func collectKnownNodes(
    into seenNodes: inout Set<NodeID>,
    keyMap: inout [String: NodeID]
  ) {
    for (semID, semNode) in host.semanticTree.nodes {
      let nodeID = NodeID(semID.rawValue)
      seenNodes.insert(nodeID)
      if let key = semNode.key {
        keyMap[key] = nodeID
      }
    }
  }

  private static func aggregateMaxVelocityJump(
    trace: MotionTrace,
    nodeIDs: Set<NodeID>
  ) -> Double {
    var worst = 0.0
    for nodeID in nodeIDs {
      for prop in MotionAuditReport.trackedProperties {
        let jump = trace.maxVelocityJump(node: nodeID.motionID, property: prop)
        if !jump.isFinite { return .infinity }
        worst = max(worst, jump)
      }
    }
    return worst
  }

  private static func sanitizeFPS(_ fps: Double) -> Double {
    (fps.isFinite && fps > 0.0) ? min(max(fps, 1.0), 1_000.0) : 120.0
  }

  private static func durationSeconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) + Double(c.attoseconds) * 1e-18
  }

  private static func clampedAdvanceSeconds(_ duration: Duration) -> Double {
    let raw = Self.durationSeconds(duration)
    guard raw.isFinite && raw > 0.0 else { return 0.0 }
    return min(raw, Self.maxAdvanceSeconds)
  }

  private static func stepPlan(
    duration: Duration,
    clampedSeconds: Double,
    start: VirtualClock.Instant,
    fps: Double
  ) -> (stepCount: Int, target: VirtualClock.Instant, stepDuration: Duration) {
    let rawSteps = (clampedSeconds * fps).rounded(.up)
    let stepCount =
      (!rawSteps.isFinite || rawSteps >= Double(Self.maxStepCount))
      ? Self.maxStepCount : max(1, Int(rawSteps))
    let rawSeconds = Self.durationSeconds(duration)
    let effective: Duration =
      (rawSeconds.isFinite && rawSeconds <= Self.maxAdvanceSeconds)
      ? duration : .seconds(clampedSeconds)
    return (
      stepCount,
      start.advanced(by: effective),
      Duration.seconds(clampedSeconds / Double(stepCount))
    )
  }
}
