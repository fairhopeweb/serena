import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRender

private struct EncodeState {
  let exitingByParent: [NodeID: [NodeID]]
  let recordTrace: Bool
  var activePath: Set<NodeID> = []
  var scrollOrigins: [(id: NodeID, originY: Float)] = []
  var hits: [HitEntry]
  var traceNodes: [PresentedNode]
}

extension RenderPipeline {
  private static let maxEmitDepth = 256

  internal func encodeSceneInstances(
    recordTrace: Bool,
    hits: inout [HitEntry],
    traceNodes: inout [PresentedNode]
  ) {
    instanceBuffer.removeAll()
    hits.reserveCapacity(committedOrder.count + exitingNodeIDs.count)
    if recordTrace {
      traceNodes.reserveCapacity(committedOrder.count + exitingNodeIDs.count)
    }

    let (exitingByParent, exitingRoots) = partitionExitingNodes()
    let rootContext = EmitContext(
      inheritedOffset: .zero,
      ancestorExitDelta: .zero,
      clipPt: LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y),
      clipFade: .none,
      inheritedOpacity: 1.0,
      inExitingSubtree: false,
      allowsHitTesting: true,
      isVisuallyHidden: false
    )
    var state = EncodeState(
      exitingByParent: exitingByParent,
      recordTrace: recordTrace,
      hits: [],
      traceNodes: []
    )
    swap(&state.hits, &hits)
    swap(&state.traceNodes, &traceNodes)
    if let rootID = rootNodeID {
      emitNodeSubtree(nodeID: rootID, context: rootContext, depth: 0, state: &state)
    }
    for exitingRootID in exitingRoots {
      emitNodeSubtree(nodeID: exitingRootID, context: rootContext, depth: 0, state: &state)
    }
    swap(&state.hits, &hits)
    swap(&state.traceNodes, &traceNodes)
  }

  private func partitionExitingNodes() -> ([NodeID: [NodeID]], [NodeID]) {
    guard !exitingNodeIDs.isEmpty else {
      return ([:], [])
    }
    var byParent: [NodeID: [NodeID]] = [:]
    var roots: [NodeID] = []
    let exitingSet = Set(exitingNodeIDs)
    for id in exitingNodeIDs {
      guard let payload = payloadsByID[id] else {
        continue
      }
      if let parentID = payload.parentID, committedNodeIDs.contains(parentID) {
        if payloadsByID[parentID]?.childIDs.contains(id) != true {
          byParent[parentID, default: []].append(id)
        }
      } else if let parentID = payload.parentID,
        exitingSet.contains(parentID),
        payloadsByID[parentID]?.childIDs.contains(id) == true
      {
        continue
      } else {
        roots.append(id)
      }
    }
    return (byParent, roots)
  }

  private func emitNodeSubtree(
    nodeID: NodeID,
    context: EmitContext,
    depth: Int,
    state: inout EncodeState
  ) {
    guard depth < Self.maxEmitDepth,
      let payload = payloadsByID[nodeID],
      !(context.isVisuallyHidden || payload.visual.isVisuallyHidden),
      let (presented, fromMotionScene) = resolvePresented(
        for: payload, inExitingSubtree: context.inExitingSubtree
      ),
      state.activePath.insert(nodeID).inserted
    else {
      return
    }
    defer { state.activePath.remove(nodeID) }

    let ownOffset = payload.visual.combinedOffset
    let (rect, stickyDeltaY) = resolveSubtreeRect(
      payload: payload,
      presented: presented,
      fromMotionScene: fromMotionScene,
      context: context,
      ownOffset: ownOffset,
      scrollOrigins: state.scrollOrigins
    )
    if state.recordTrace && fromMotionScene {
      var traced = presented
      traced.rect = rect
      state.traceNodes.append(traced)
    }

    let opacity = combinedOpacity(
      for: payload.visual, presented: presented, inherited: context.inheritedOpacity
    )
    let isNodeExiting = context.inExitingSubtree || presented.phase == .exiting
    let effectiveAllowsHitTesting = context.allowsHitTesting && payload.visual.allowsHitTesting
    let canPaint = opacity > 0.001
    guard canPaint || (!isNodeExiting && effectiveAllowsHitTesting) else {
      return
    }

    let hasChildren =
      !payload.childIDs.isEmpty || !(state.exitingByParent[nodeID]?.isEmpty ?? true)
    let (openedLayer, clipState, drawOpacity): (Bool, NodeClipState, Float)
    if canPaint {
      (openedLayer, clipState, drawOpacity) = emitSelfAndRecordHit(
        payload: payload, presented: presented, rect: rect, hasChildren: hasChildren,
        context: context, opacity: opacity, isNodeExiting: isNodeExiting,
        allowsHitTesting: effectiveAllowsHitTesting, hits: &state.hits
      )
    } else if let hitClip = emitHitOnlySelf(
      payload: payload, rect: rect, context: context, hits: &state.hits
    ) {
      (openedLayer, clipState, drawOpacity) = (false, hitClip, 0.0)
    } else {
      return
    }

    let childContext = makeChildContext(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      parentContext: context, ownOffset: SIMD2(ownOffset.x, ownOffset.y + stickyDeltaY),
      clipState: clipState, drawOpacity: drawOpacity,
      isNodeExiting: isNodeExiting, allowsHitTesting: effectiveAllowsHitTesting
    )
    let pushedScrollOrigin = scrollStates[nodeID] != nil
    if pushedScrollOrigin { state.scrollOrigins.append((id: nodeID, originY: rect.y)) }
    emitNodeChildren(payload: payload, childContext: childContext, depth: depth + 1, state: &state)
    if pushedScrollOrigin {
      state.scrollOrigins.removeLast()
      if canPaint {
        emitOverlayScrollBarsIfNeeded(
          nodeID: nodeID, payload: payload, rect: rect, clipState: clipState, opacity: drawOpacity
        )
      }
    }
    if openedLayer { instanceBuffer.append(GPUInstance.layerEnd()) }
  }

  private func emitHitOnlySelf(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    context: EmitContext,
    hits: inout [HitEntry]
  ) -> NodeClipState? {
    if payload.visual.contentShapeRect {
      let idx = instanceBuffer.count
      recordHit(
        payload: payload, rect: rect, clipPt: context.clipPt,
        instanceRange: idx..<idx, into: &hits
      )
    }
    guard !payload.childIDs.isEmpty else {
      return nil
    }
    let clips = payload.visual.clipToBounds || payload.scrollSpec != nil
    let childClip = clips ? AppSession.intersectRect(context.clipPt, rect) : context.clipPt
    return .hitOnly(childClipPt: childClip)
  }

  private func emitSelfAndRecordHit(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    hasChildren: Bool,
    context: EmitContext,
    opacity: Float,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    hits: inout [HitEntry]
  ) -> (openedLayer: Bool, clipState: NodeClipState, drawOpacity: Float) {
    let rectPx = scaledRect(rect)
    let radiiPx = resolvedRadiiPx(visual: payload.visual, presented: presented)
    let selfStartIdx = instanceBuffer.count
    let clipPx = scaledClip(context.clipPt)
    let clipFade = context.clipFade.packed(for: clipPx)
    emitBackdropBlurIfNeeded(
      visual: payload.visual,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipPx: clipPx,
      clipFade: clipFade,
      opacity: opacity
    )
    let needsClipLayer = needsNestedClipLayer(
      payload: payload,
      rect: rect,
      rectPx: rectPx,
      radiiPx: radiiPx,
      parentClipPx: clipPx,
      context: context
    )
    let openedLayer = beginLayerIfNeeded(
      payload: payload,
      presented: presented,
      hasChildren: hasChildren,
      needsClipLayer: needsClipLayer,
      rectPx: rectPx,
      clipPx: clipPx,
      clipFade: clipFade,
      opacity: opacity
    )
    let drawOpacity: Float = openedLayer ? 1.0 : opacity
    let clipState = resolveNodeClipState(
      payload: payload,
      rect: rect,
      rectPx: rectPx,
      radiiPx: radiiPx,
      openedLayer: openedLayer,
      context: context
    )
    emitNodeVisuals(
      payload: payload,
      presented: presented,
      rect: rect,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipState: clipState,
      openedLayer: openedLayer,
      opacity: drawOpacity
    )
    // All visible non-exiting nodes with hit testing enabled emit a HitEntry for their bounds
    // (including transparent or zero-instance nodes and explicit `contentShapeRect` targets).
    if !isNodeExiting && allowsHitTesting {
      recordHit(
        payload: payload,
        rect: rect,
        clipPt: context.clipPt,
        instanceRange: selfStartIdx..<instanceBuffer.count,
        into: &hits
      )
    }
    return (openedLayer, clipState, drawOpacity)
  }

  private func combinedOpacity(
    for visual: NodeVisual, presented: PresentedNode, inherited: Float
  ) -> Float {
    let rawPresented = Float(presented.opacity)
    let baseOpacity: Float = rawPresented.isFinite ? min(max(rawPresented, 0.0), 1.0) : 1.0
    let liveOpacity: Float =
      visual.liveOpacity.map { live in
        let v = live.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    let safeInherited: Float = inherited.isFinite ? min(max(inherited, 0.0), 1.0) : 1.0
    return safeInherited * min(max(baseOpacity * liveOpacity, 0.0), 1.0)
  }

  private func makeChildContext(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    parentContext: EmitContext,
    ownOffset: SIMD2<Float>,
    clipState: NodeClipState,
    drawOpacity: Float,
    isNodeExiting: Bool,
    allowsHitTesting: Bool
  ) -> EmitContext {
    let nextExitDelta: SIMD2<Float> =
      (presented.phase == .exiting && fromMotionScene)
      ? SIMD2(presented.rect.x - payload.layoutRect.x, presented.rect.y - payload.layoutRect.y)
      : parentContext.ancestorExitDelta
    let scrollOffset =
      scrollStates[payload.nodeID].map { state -> SIMD2<Float> in
        let baseY = virtualScrollBaseOffsets[payload.nodeID] ?? 0.0
        return SIMD2(Float(state.offset.x), Float(state.offset.y - baseY))
      } ?? .zero
    let rawInheritedOffset = parentContext.inheritedOffset + ownOffset - scrollOffset
    let nextInheritedOffset = SIMD2<Float>(
      rawInheritedOffset.x.isFinite ? rawInheritedOffset.x : 0.0,
      rawInheritedOffset.y.isFinite ? rawInheritedOffset.y : 0.0
    )
    return EmitContext(
      inheritedOffset: nextInheritedOffset,
      ancestorExitDelta: nextExitDelta,
      clipPt: clipState.childClipPt,
      clipFade: clipState.childClipFade,
      inheritedOpacity: drawOpacity,
      inExitingSubtree: isNodeExiting,
      allowsHitTesting: allowsHitTesting,
      isVisuallyHidden: false
    )
  }

  private func emitBackdropBlurIfNeeded(
    visual: NodeVisual,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard visual.backdropBlurSigma > 0.05 && rectPx.z > 0 && rectPx.w > 0 else {
      return
    }
    instanceBuffer.append(
      GPUInstance.backdropBlur(
        rect: rectPx,
        radii: radiiPx,
        sigma: visual.backdropBlurSigma * scale,
        opacity: opacity,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  private func resolvePresented(
    for payload: PresentedNodePayload,
    inExitingSubtree: Bool
  ) -> (PresentedNode, Bool)? {
    if let live = motionScene.presentedNode(id: payload.nodeID.motionID) {
      lastPresentedByID[payload.nodeID] = live
      return (live, true)
    }
    guard inExitingSubtree else {
      return nil
    }
    if var cached = lastPresentedByID[payload.nodeID] {
      cached.phase = .exiting
      return (cached, false)
    }
    let fallback = PresentedNode(
      id: payload.nodeID.motionID,
      rect: payload.layoutRect,
      opacity: Double(payload.visual.opacity),
      scale: 1.0,
      rotation: 0.0,
      cornerRadius: Double(abs(payload.visual.cornerRadii.x)),
      blur: Double(payload.visual.layerBlurSigma),
      fill: payload.visual.background,
      phase: .exiting
    )
    return (fallback, false)
  }
}

extension RenderPipeline {
  private func beginLayerIfNeeded(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    hasChildren: Bool,
    needsClipLayer: Bool,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) -> Bool {
    let visual = payload.visual
    let effectiveBlur = max(Float(presented.blur), 0.0)
    let rotation = Float(presented.rotation)
    let needsGroupOpacityLayer =
      opacity < 0.999
      && (hasChildren
        || Self.hasMultipleSelfVisualLayers(payload: payload, presented: presented))
    let needsLayer =
      visual.layerIsolation || effectiveBlur > 0.05 || abs(rotation) > 1e-4
      || needsGroupOpacityLayer || needsClipLayer
    guard needsLayer else {
      return false
    }
    instanceBuffer.append(
      GPUInstance.layerBegin(
        rect: rectPx,
        opacity: opacity,
        blurSigma: effectiveBlur * scale,
        isAdditive: false,
        rotation: rotation,
        pivot: SIMD2(rectPx.x + rectPx.z * 0.5, rectPx.y + rectPx.w * 0.5),
        clip: clipPx,
        fade: clipFade
      )
    )
    return true
  }

  private func recordHit(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    clipPt: LayoutRect,
    instanceRange: Range<Int>,
    into hits: inout [HitEntry]
  ) {
    hits.append(
      HitEntry(
        nodeID: payload.nodeID,
        key: payload.key,
        role: payload.role,
        label: payload.label,
        rect: rect,
        clipRect: clipPt,
        instanceRange: instanceRange,
        provenance: payload.provenance
      )
    )
  }

  private func emitNodeChildren(
    payload: PresentedNodePayload,
    childContext: EmitContext,
    depth: Int,
    state: inout EncodeState
  ) {
    let exitingChildren = state.exitingByParent[payload.nodeID]
    if let ordered = orderedChildIDs(for: payload, exitingChildren: exitingChildren) {
      for childID in ordered {
        emitNodeSubtree(nodeID: childID, context: childContext, depth: depth, state: &state)
      }
      return
    }
    for childID in payload.childIDs {
      emitNodeSubtree(nodeID: childID, context: childContext, depth: depth, state: &state)
    }
    if let exitingChildren {
      for exitingChildID in exitingChildren {
        emitNodeSubtree(nodeID: exitingChildID, context: childContext, depth: depth, state: &state)
      }
    }
  }
}
