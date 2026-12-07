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
      inExitingSubtree: false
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
      state.activePath.insert(nodeID).inserted,
      let payload = payloadsByID[nodeID],
      let (presented, fromMotionScene) = resolvePresented(
        for: payload,
        inExitingSubtree: context.inExitingSubtree
      )
    else {
      return
    }
    defer { state.activePath.remove(nodeID) }

    let ownLiveOffset = payload.visual.liveOffset?.value ?? .zero
    let (rect, stickyDeltaY) = resolveSubtreeRect(
      payload: payload,
      presented: presented,
      fromMotionScene: fromMotionScene,
      context: context,
      ownLiveOffset: ownLiveOffset,
      scrollOrigins: state.scrollOrigins
    )
    if state.recordTrace && fromMotionScene {
      var traced = presented
      traced.rect = rect
      state.traceNodes.append(traced)
    }

    let opacity = combinedOpacity(
      for: payload.visual,
      presented: presented,
      inherited: context.inheritedOpacity
    )
    guard opacity > 0.001 else {
      return
    }

    let isNodeExiting = context.inExitingSubtree || presented.phase == .exiting
    let hasChildren =
      !payload.childIDs.isEmpty || !(state.exitingByParent[nodeID]?.isEmpty ?? true)
    let (openedLayer, clipState, drawOpacity) = emitSelfAndRecordHit(
      payload: payload,
      presented: presented,
      rect: rect,
      hasChildren: hasChildren,
      context: context,
      opacity: opacity,
      isNodeExiting: isNodeExiting,
      hits: &state.hits
    )
    let childContext = makeChildContext(
      payload: payload,
      presented: presented,
      fromMotionScene: fromMotionScene,
      parentContext: context,
      ownLiveOffset: SIMD2(ownLiveOffset.x, ownLiveOffset.y + stickyDeltaY),
      clipState: clipState,
      drawOpacity: drawOpacity,
      isNodeExiting: isNodeExiting
    )
    let pushedScrollOrigin = scrollStates[nodeID] != nil
    if pushedScrollOrigin { state.scrollOrigins.append((id: nodeID, originY: rect.y)) }
    emitNodeChildren(payload: payload, childContext: childContext, depth: depth + 1, state: &state)
    if pushedScrollOrigin {
      state.scrollOrigins.removeLast()
      emitOverlayScrollBarsIfNeeded(
        nodeID: nodeID, payload: payload, rect: rect, clipState: clipState, opacity: drawOpacity
      )
    }
    if openedLayer { instanceBuffer.append(GPUInstance.layerEnd()) }
  }

  private func emitSelfAndRecordHit(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    hasChildren: Bool,
    context: EmitContext,
    opacity: Float,
    isNodeExiting: Bool,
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
    if !isNodeExiting {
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
    let liveOpacity = visual.liveOpacity.map { min(max($0.value, 0.0), 1.0) } ?? 1.0
    return inherited * min(max(Float(presented.opacity) * liveOpacity, 0.0), 1.0)
  }

  private func makeChildContext(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    parentContext: EmitContext,
    ownLiveOffset: SIMD2<Float>,
    clipState: NodeClipState,
    drawOpacity: Float,
    isNodeExiting: Bool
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
    return EmitContext(
      inheritedOffset: parentContext.inheritedOffset + ownLiveOffset - scrollOffset,
      ancestorExitDelta: nextExitDelta,
      clipPt: clipState.childClipPt,
      clipFade: clipState.childClipFade,
      inheritedOpacity: drawOpacity,
      inExitingSubtree: isNodeExiting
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

  private func emitNodeShadowIfNeeded(
    visual: NodeVisual,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 && visual.shadowColor.alpha > 0,
      visual.shadowSigma > 0 || visual.shadowOffset != .zero
    else {
      return
    }
    let shadowRect = SIMD4<Float>(
      rectPx.x + visual.shadowOffset.x * scale,
      rectPx.y + visual.shadowOffset.y * scale,
      rectPx.z,
      rectPx.w
    )
    let sigma = max(visual.shadowSigma * scale, 0.01)
    instanceBuffer.append(
      GPUInstance(
        rect: shadowRect,
        radii: radiiPx,
        fill: visual.shadowColor.scaledOpacity(by: opacity).simd,
        border: .zero,
        params: SIMD4(0, PrimitiveKind.shadow.shaderValue, sigma, 1.0),
        uv: .zero,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  private func emitNodeVisuals(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipState: NodeClipState,
    openedLayer: Bool,
    opacity: Float
  ) {
    let visual = payload.visual
    let clipPx = clipState.clipPx
    let selfFade: SIMD4<UInt32> = openedLayer ? .zero : clipState.clipFade
    emitNodeShadowIfNeeded(
      visual: visual,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipPx: clipPx,
      clipFade: selfFade,
      opacity: opacity
    )

    let hasImage = payload.resolvedImage != nil
    let hasCanvas = !visual.canvasPrimitives.isEmpty
    let deferBorder = hasImage || hasCanvas
    emitNodeBackground(
      visual: visual,
      presented: presented,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipPx: clipPx,
      clipFade: selfFade,
      opacity: opacity,
      deferBorder: deferBorder
    )
    if let resolvedImage = payload.resolvedImage {
      emitNodeImage(
        resolvedImage,
        rectPx: rectPx,
        radiiPx: radiiPx,
        clipPx: clipPx,
        clipFade: selfFade,
        opacity: opacity
      )
    }
    emitNodeCanvas(
      payload: payload,
      rect: rect,
      clipPx: clipState.contentClipPx,
      clipFade: clipState.contentFade,
      opacity: opacity
    )
    if deferBorder {
      let borderWidthPx = max(visual.borderWidth, 0) * scale
      let borderColor = visual.borderColor.scaledOpacity(by: opacity)
      if rectPx.z > 0 && rectPx.w > 0 && borderWidthPx > 0 && borderColor.alpha > 0 {
        emitBorderRect(
          rectPx: rectPx,
          radiiPx: radiiPx,
          borderColor: borderColor,
          borderWidthPx: borderWidthPx,
          clipPx: clipPx,
          clipFade: selfFade,
          opacity: opacity
        )
      }
    }
    emitNodeText(
      payload: payload,
      rect: rect,
      rectPx: rectPx,
      clipPx: clipState.contentClipPx,
      clipFade: clipState.contentFade,
      opacity: opacity
    )
  }

  private func resolvedRadiiPx(visual: NodeVisual, presented: PresentedNode) -> SIMD4<Float> {
    if visual.hasUniformCornerRadii {
      let magnitude = Float(max(presented.cornerRadius, 0.0)) * scale
      let signed = visual.cornerRadii.x < 0 ? -magnitude : magnitude
      return SIMD4(repeating: signed)
    }
    return visual.cornerRadii * scale
  }

  private func scaledRect(_ rect: LayoutRect) -> SIMD4<Float> {
    SIMD4(rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale)
  }

  internal func scaledClip(_ clip: LayoutRect) -> SIMD4<Float> {
    SIMD4(
      clip.x * scale,
      clip.y * scale,
      (clip.x + clip.width) * scale,
      (clip.y + clip.height) * scale
    )
  }
}
