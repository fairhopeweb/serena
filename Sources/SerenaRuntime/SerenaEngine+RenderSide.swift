public import SerenaCore
import SerenaGPU
import SerenaLayout
public import SerenaMotion
public import SerenaRender

internal struct PreparedRenderFrame {
  let frameStart: ContinuousClock.Instant
  let sceneEncodeMs: Double
  let timestamp: Double
  let activeScrollCount: Int
  let exitedIDs: [MotionNodeID]
  let traceNodes: [PresentedNode]
  let globals: GlobalsUniform
}

/// `@RenderActor`-isolated presentation pipeline pinned to Serena's dedicated render thread.
///
/// Owns `MotionScene`, per-node `ScrollPhysics`, `RenderPipelineBackend`, `MotionTrace`, retained
/// node payloads, and live hit-testing state. Advances springs, scrolls, and lock-free `Live<T>`
/// bindings at 120 Hz without calling back into `@AppActor`.
@RenderActor
public final class RenderPipeline {
  internal var motionScene: MotionScene
  internal var scrollStates: [NodeID: ScrollPhysics] = [:]
  internal var scrollAnimations: [NodeID: ScrollSpringTarget] = [:]
  internal var scrollGestures: [NodeID: ScrollGestureState] = [:]
  internal var scrollGestureEndTimestamps: [NodeID: Double] = [:]
  internal var scrollBars: [NodeID: ScrollBarOverlayState] = [:]
  internal var virtualScrollBaseOffsets: [NodeID: Double] = [:]
  internal var lastSyncedVirtualOffsets: [NodeID: Double] = [:]
  internal let backend: any RenderPipelineBackend
  internal var surfaceTarget: GPUSurfaceTarget?
  internal var motionTrace: MotionTrace
  internal var payloadsByID = PayloadTable()
  internal var lastPresentedByID: [NodeID: PresentedNode] = [:]
  internal var rootNodeID: NodeID?
  internal var committedNodeIDs: Set<NodeID> = []
  internal var committedOrder: [NodeID] = []
  internal var committedOrderValid: Bool = true
  internal var exitingNodeIDs: [NodeID] = []
  internal var latestHitEntries: [HitEntry] = []
  internal var hitEntriesNeedRebuild: Bool = false
  internal var nextHitsScratch: [HitEntry] = []
  internal var emitStackScratch: [EmitFrame] = []
  internal var activePathScratch: Set<NodeID> = []
  internal var scrollOriginsScratch: [(id: NodeID, originY: Float)] = []
  internal var deferredScreenTravelScratch: [DeferredScreenTravelEntry] = []
  internal var activeLoopNodeIDs: Set<MotionNodeID> = []
  internal var gradientStopsScratch: [GradientStop] = []
  internal var effectPayloadsScratch: [GPUEffectPayload] = []
  internal var pendingGlassByContainerScratch: [NodeID: PendingGlassPairSlot] = [:]
  internal var activePointerPositionPt: SIMD2<Float>? = nil
  internal var hasAnimatedEffects: Bool = false
  internal var instanceBuffer: UniqueArray<GPUInstance>
  internal var profilerRing = FrameProfilerRing(capacity: 120)
  internal var pendingLowerMs = 0.0
  internal var pendingLayoutMs = 0.0

  internal var latestCommitID: UInt64 = 0
  private var frameCounter: UInt64 = 0
  internal var lastTimestamp: Double?
  internal var viewport: SIMD2<Float>
  internal var scale: Float = 1.0
  internal var clearColor: Color
  private var installedGlyphPages: [GlyphPage] = []
  private var installedAtlasRevision: UInt64 = 0
  private var installedOutlineCount: Int = 0
  private var installedOutlineGeneration: UInt64 = 0
  internal let liveWakeRegistry = LiveWakeRegistry()
  private let traceLaunch: String
  private let traceHz: Double

  public init(
    width: Int = 800,
    height: Int = 600,
    clearColor: Color = .black,
    preferNativeWebGPU: Bool = true,
    reducedMotion: Bool = false,
    traceLaunch: String = "serena",
    traceHz: Double = 120.0,
    backend: (any RenderPipelineBackend)? = nil
  ) {
    let safeW = min(max(width, 0), 8_192)
    let safeH = min(max(height, 0), 8_192)
    self.viewport = SIMD2(Float(safeW), Float(safeH))
    self.clearColor = clearColor
    self.traceLaunch = traceLaunch
    self.traceHz = traceHz
    self.motionScene = MotionScene(capacity: 64, reducedMotion: reducedMotion)
    self.backend =
      backend
      ?? RenderBackendRegistry.makeBackend(
        width: safeW,
        height: safeH,
        clearColor: clearColor.simd,
        preferNativeGPU: preferNativeWebGPU
      )
      ?? SerenaGPUBackend(
        width: safeW,
        height: safeH,
        clearColor: clearColor.simd,
        preferNativeWebGPU: preferNativeWebGPU
      )
    self.surfaceTarget = nil
    self.motionTrace = MotionTrace(
      launch: traceLaunch,
      width: Double(safeW),
      height: Double(safeH),
      hz: traceHz,
      scale: 1.0
    )
    self.instanceBuffer = UniqueArray<GPUInstance>(capacity: 128)
  }

  public var lastCommitID: UInt64 { latestCommitID }
  public var renderedFrameCount: UInt64 { frameCounter }
  public var trace: MotionTrace { motionTrace }
  public var hitEntries: [HitEntry] {
    rebuildCommittedHitEntriesIfNeeded()
    return latestHitEntries
  }
  public var mountedMotionNodeCount: Int { motionScene.mountedCount }
  public var exitingMotionNodeCount: Int { motionScene.exitingCount }
  public var hasPendingMotionCompletions: Bool { motionScene.completionEventCount > 0 }
  public var adapterInfo: WebGPUAdapterInfo { backend.adapterInfo }
  public var lastFramePlan: GPUFramePlan { backend.lastFramePlan }
  public var lastSubmitTimings: GPUSubmitTimings { backend.lastSubmitTimings }
  public var glyphPageCount: Int { backend.glyphPageCount }
  public var imageCount: Int { backend.imageCount }

  public var effectRegistry: EffectRegistry? {
    get { backend.effectRegistry }
    set { backend.effectRegistry = newValue }
  }

  public func presentedNode(for nodeID: NodeID) -> PresentedNode? {
    motionScene.presentedNode(id: nodeID.motionID)
  }

  public func presencePhase(for nodeID: NodeID) -> PresencePhase? {
    motionScene.phase(of: nodeID.motionID)
  }

  /// Drains accumulated `MotionCompletionEvent`s emitted by `MotionScene` since the last call.
  public func drainMotionCompletions() -> [MotionCompletionEvent] {
    motionScene.drainCompletionEvents()
  }

  public func scrollOffset(for nodeID: NodeID) -> SIMD2<Double>? {
    scrollStates[nodeID]?.offset
  }

  public func resetTrace(hz: Double? = nil) {
    motionTrace = MotionTrace(
      launch: traceLaunch,
      width: Double(viewport.x),
      height: Double(viewport.y),
      hz: hz ?? traceHz,
      scale: Double(scale)
    )
  }

  /// Applies a linearly transferred `SceneCommit`, reconciling `MotionScene`, scroll containers,
  /// glyph atlas resources, and retained node payloads on the dedicated render thread.
  @discardableResult
  public func apply(_ commit: consuming SceneCommit) -> UInt64 {
    if let baseID = commit.incrementalBaseCommitID, baseID == latestCommitID {
      return applyIncrementalCommit(commit)
    }
    let safeViewport = SceneCommit.sanitizeViewport(commit.viewport)
    let safeScale = SceneCommit.sanitizeScale(commit.scale)
    let safeTimestamp = SceneCommit.sanitizeTimestamp(
      commit.timestamp, fallback: lastTimestamp ?? 0.0
    )
    latestCommitID = commit.commitID
    viewport = safeViewport
    scale = safeScale
    clearColor = commit.clearColor
    pendingLowerMs = commit.lowerMs
    pendingLayoutMs = commit.layoutMs

    syncBackendResources(
      clearColor: commit.clearColor,
      glyphPages: commit.atlasGlyphPages,
      atlasRevision: commit.atlasRevision,
      imagePages: commit.atlasImagePages,
      outlineStore: commit.outlineStore,
      outlineStoreGeneration: commit.outlineStoreGeneration
    )
    syncMotionTraceHeaderIfNeeded()

    let previousOrder: [NodeID] =
      committedOrderValid
      ? committedOrder
      : Array(committedNodeIDs).sorted { $0.rawValue < $1.rawValue }
    let previousExiting = exitingNodeIDs
    do {
      let incomingNodes = commit.nodes
      commit.nodes = []
      updateCommittedPayloads(incomingNodes)
    }
    committedOrderValid = true
    snapshotRemovedAndActiveNodesBeforeCommit(
      previousOrder: previousOrder, previousExiting: previousExiting
    )

    do {
      let incomingTargets = commit.targets
      commit.targets = []
      motionScene.commit(
        targets: incomingTargets,
        at: safeTimestamp,
        animateInsertions: commit.animateInsertions,
        exitAnimation: commit.commitExitAnimation,
        completionTokens: commit.commitCompletionTokens
      )
    }
    reconcileLoopAttachments(
      commit.loopAttachments,
      isIncremental: false,
      updatedNodeIDs: [],
      removedNodeIDs: [],
      at: safeTimestamp
    )
    _ = motionScene.drainExitedNodes()
    rebuildExitingOrder(previousOrder: previousOrder, previousExiting: previousExiting)
    if commit.hitEntries.isEmpty && !committedOrder.isEmpty {
      latestHitEntries.removeAll(keepingCapacity: true)
      hitEntriesNeedRebuild = true
    } else {
      latestHitEntries = commit.hitEntries
      hitEntriesNeedRebuild = false
    }
    return DedicatedThreadExecutor.currentThreadNumericID()
  }

  /// Advances `MotionScene` and `ScrollPhysics` to `timestamp`, samples lock-free `Live<T>`
  /// bindings, encodes `UniqueArray<GPUInstance>`, submits `Span<GPUInstance>` to
  /// `RenderPipelineBackend`, updates presented hit-test entries, and returns `FrameStats`.
  ///
  /// Pass `readback: false` to execute GPU work into the GPU-resident offscreen target without
  /// copying pixels back to CPU memory on every frame.
  public func renderFrame(
    at timestamp: Double,
    recordTrace: Bool = false,
    readback: Bool = true
  ) throws(SerenaGPUError) -> FrameStats {
    let prepared = prepareRenderFrame(at: timestamp, recordTrace: recordTrace)
    let hadSurface = surfaceTarget != nil
    if hadSurface {
      backend.invalidateDamage()
    }
    defer {
      if hadSurface {
        backend.invalidateDamage()
      }
    }
    try Self.submitInstances(
      backend: backend, globals: prepared.globals, instances: instanceBuffer,
      effectPayloads: effectPayloadsScratch, readback: readback
    )
    return finishRenderFrame(prepared, recordTrace: recordTrace)
  }

  /// Performs top-to-bottom pixel-to-provenance picking at `point` (in logical points).
  public func pick(at point: SIMD2<Float>) -> PickResult {
    rebuildCommittedHitEntriesIfNeeded()
    guard point.x.isFinite && point.y.isFinite else {
      return PickResult(point: point, hits: [])
    }
    var hits: [PickHit] = []
    for entry in latestHitEntries.reversed() where entry.contains(point) {
      hits.append(
        PickHit(
          nodeID: entry.nodeID,
          key: entry.key,
          role: entry.role,
          label: entry.label,
          provenance: entry.provenance,
          instanceIndices: entry.instanceRange,
          rect: entry.rect
        )
      )
    }
    return PickResult(point: point, hits: hits)
  }

  /// Encodes the current rendered framebuffer into a valid RGBA8 PNG byte stream.
  public func capturePNG(
    compression: PNGCodec.Compression = .fixedHuffman
  ) throws(PNGError) -> [UInt8] {
    let fb = backend.framebuffer
    guard fb.width > 0 && fb.height > 0 else {
      throw .invalidIHDR
    }
    return PNGCodec.encode(fb, compression: compression)
  }

  /// Returns a snapshot of the current rendered `RGBA8Framebuffer`.
  public func framebuffer() -> RGBA8Framebuffer {
    backend.framebuffer
  }

  /// Exports recorded `MotionTrace` frames as motion-lint JSONL.
  public func exportTraceJSONL() -> String {
    motionTrace.toJSONL()
  }

  /// Applies an immediate scroll delta and optional release velocity to a scrollable node.
  public func scroll(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    velocity: SIMD2<Double> = .zero
  ) {
    guard var physics = scrollStates[nodeID] else {
      return
    }
    scrollAnimations.removeValue(forKey: nodeID)
    scrollGestures.removeValue(forKey: nodeID)
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if delta != .zero {
      physics.beginDrag()
      physics.drag(by: delta)
      physics.endDrag(velocity: velocity)
    } else if velocity != .zero {
      physics.fling(velocity: velocity)
    }
    scrollStates[nodeID] = physics
  }

  /// Launches inertial fling scrolling on `nodeID` with initial `velocity` (points per second).
  public func fling(nodeID: NodeID, velocity: SIMD2<Double>) {
    guard var physics = scrollStates[nodeID] else {
      return
    }
    scrollAnimations.removeValue(forKey: nodeID)
    scrollGestures.removeValue(forKey: nodeID)
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    physics.fling(velocity: velocity)
    scrollStates[nodeID] = physics
  }
}

extension RenderPipeline {
  internal func prepareRenderFrame(
    at timestamp: Double,
    recordTrace: Bool
  ) -> PreparedRenderFrame {
    let frameStart = FrameProfilerClock.now()
    let safeTimestamp = SceneCommit.sanitizeTimestamp(timestamp, fallback: lastTimestamp ?? 0.0)
    let dt = advanceTimestamp(to: safeTimestamp)
    _ = motionScene.tick(at: safeTimestamp)
    let exitedIDs = motionScene.drainExitedNodes()
    removeUnmountedNodes(exitedIDs)
    let activeScrollCount = stepScrollPhysics(dt: dt, now: safeTimestamp)

    nextHitsScratch.removeAll(keepingCapacity: true)
    var traceNodes: [PresentedNode] = []
    encodeSceneInstances(
      recordTrace: recordTrace, hits: &nextHitsScratch, traceNodes: &traceNodes
    )
    swap(&latestHitEntries, &nextHitsScratch)
    hitEntriesNeedRebuild = false

    let maxDim = backend.adapterInfo.maxTextureDimension2D
    let pixelW = SceneCommit.clampedPixelDimension(
      Float(min(Double(viewport.x) * Double(scale), Double(maxDim))), maxDimension: maxDim
    )
    let pixelH = SceneCommit.clampedPixelDimension(
      Float(min(Double(viewport.y) * Double(scale), Double(maxDim))), maxDimension: maxDim
    )
    let pixelViewport = SIMD2<Float>(Float(pixelW), Float(pixelH))
    let globals = GlobalsUniform(viewport: pixelViewport, splitTime: .zero)
    let sceneEncodeMs = FrameProfilerClock.elapsedMs(since: frameStart)
    return PreparedRenderFrame(
      frameStart: frameStart,
      sceneEncodeMs: sceneEncodeMs,
      timestamp: safeTimestamp,
      activeScrollCount: activeScrollCount,
      exitedIDs: exitedIDs,
      traceNodes: traceNodes,
      globals: globals
    )
  }

  internal func finishRenderFrame(
    _ prepared: PreparedRenderFrame,
    recordTrace: Bool
  ) -> FrameStats {
    frameCounter &+= 1
    if recordTrace {
      motionTrace.recordFrame(
        at: prepared.timestamp,
        nodes: prepared.traceNodes,
        exited: prepared.exitedIDs
      )
    }
    recordFrameProfile(prepared: prepared)
    return buildFrameStats(
      timestamp: prepared.timestamp,
      activeScrollCount: prepared.activeScrollCount
    )
  }

  private static func submitInstances(
    backend: any RenderPipelineBackend,
    globals: GlobalsUniform,
    instances: borrowing UniqueArray<GPUInstance>,
    effectPayloads: [GPUEffectPayload],
    readback: Bool
  ) throws(SerenaGPUError) {
    if readback {
      try backend.submit(
        globals: globals, instances: instances.span, effectPayloads: effectPayloads)
    } else {
      try backend.submitWithoutReadback(
        globals: globals, instances: instances.span, effectPayloads: effectPayloads
      )
    }
  }

  private func advanceTimestamp(to timestamp: Double) -> Double {
    guard timestamp.isFinite else {
      return 0.0
    }
    if let previous = lastTimestamp {
      let dt = max(0.0, timestamp - previous)
      lastTimestamp = max(previous, timestamp)
      return dt
    }
    lastTimestamp = timestamp
    return 0.0
  }

  private func buildFrameStats(timestamp: Double, activeScrollCount: Int) -> FrameStats {
    let plan = backend.lastFramePlan
    let damageRectCount: Int
    switch plan.keptDraw {
    case .partial(let rects):
      damageRectCount = rects.count
    case .whole:
      damageRectCount = 1
    }
    let activeMotion = max(
      max(motionScene.store.activeTrackCount, motionScene.exitingCount),
      motionScene.hasActiveLoops ? 1 : 0
    )
    return FrameStats(
      frameIndex: frameCounter,
      timestamp: timestamp,
      commitID: latestCommitID,
      instanceCount: instanceBuffer.count,
      activeAnimations: activeMotion + activeScrollCount,
      renderThreadID: DedicatedThreadExecutor.currentThreadNumericID(),
      damageRectCount: damageRectCount,
      stagedBytes: plan.stagedBytes,
      wasWholeRedraw: plan.keptDraw.isWhole
    )
  }

  internal func syncBackendResources(
    clearColor: Color,
    glyphPages: [GlyphPage],
    atlasRevision: UInt64,
    imagePages: [RGBA8Framebuffer]?,
    outlineStore: WindfoilOutlineStore?,
    outlineStoreGeneration: UInt64 = 0
  ) {
    backend.clearColor = clearColor.simd
    syncGlyphPages(glyphPages, atlasRevision: atlasRevision)
    syncImagePages(imagePages)

    let nextOutlineCount = outlineStore?.records.count ?? 0
    if outlineStoreGeneration != installedOutlineGeneration
      || nextOutlineCount != installedOutlineCount
    {
      backend.outlineStore = outlineStore
      installedOutlineCount = nextOutlineCount
      installedOutlineGeneration = outlineStoreGeneration
      backend.invalidateDamage()
    } else if outlineStore != nil && backend.outlineStore == nil {
      backend.outlineStore = outlineStore
    }
  }

  internal func syncMotionTraceHeaderIfNeeded() {
    if motionTrace.frameCount == 0 {
      motionTrace = MotionTrace(
        launch: traceLaunch,
        width: Double(viewport.x),
        height: Double(viewport.y),
        hz: traceHz,
        scale: Double(scale)
      )
    }
  }

  private func syncGlyphPages(_ glyphPages: [GlyphPage], atlasRevision: UInt64) {
    if atlasRevision != 0 && atlasRevision == installedAtlasRevision {
      return
    }
    if atlasRevision != 0 && glyphPages.isEmpty {
      return
    }
    if atlasRevision == 0 && glyphPages == installedGlyphPages {
      return
    }

    if glyphPages.count < installedGlyphPages.count {
      installedGlyphPages.removeLast(installedGlyphPages.count - glyphPages.count)
      backend.truncateGlyphPages(to: glyphPages.count)
    }

    for idx in 0..<glyphPages.count {
      let page = glyphPages[idx]
      if idx < installedGlyphPages.count {
        if installedGlyphPages[idx] != page {
          backend.replaceGlyphPage(at: idx, page)
          installedGlyphPages[idx] = page
        }
      } else {
        _ = backend.registerGlyphPage(page)
        installedGlyphPages.append(page)
      }
    }
    installedAtlasRevision = atlasRevision
  }
}
