import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  private static let maxEmitDepth = 256

  internal func encodeSceneInstances(
    recordTrace: Bool,
    hits: inout [HitEntry],
    traceNodes: inout [PresentedNode]
  ) {
    instanceBuffer.removeAll()
    effectPayloadsScratch.removeAll(keepingCapacity: true)
    pendingGlassByContainerScratch.removeAll(keepingCapacity: true)
    hasAnimatedEffects = false
    hits.reserveCapacity(committedNodeIDs.count + exitingNodeIDs.count)
    if recordTrace {
      traceNodes.reserveCapacity(committedNodeIDs.count + exitingNodeIDs.count)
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
    activePathScratch.removeAll(keepingCapacity: true)
    scrollOriginsScratch.removeAll(keepingCapacity: true)
    deferredScreenTravelScratch.removeAll(keepingCapacity: true)
    var state = EncodeState(
      exitingByParent: exitingByParent,
      recordTrace: recordTrace,
      hits: [],
      traceNodes: []
    )
    swap(&state.activePath, &activePathScratch)
    swap(&state.scrollOrigins, &scrollOriginsScratch)
    swap(&state.deferredScreenTravel, &deferredScreenTravelScratch)
    swap(&state.hits, &hits)
    swap(&state.traceNodes, &traceNodes)
    defer {
      state.activePath.removeAll(keepingCapacity: true)
      state.scrollOrigins.removeAll(keepingCapacity: true)
      state.deferredScreenTravel.removeAll(keepingCapacity: true)
      swap(&state.activePath, &activePathScratch)
      swap(&state.scrollOrigins, &scrollOriginsScratch)
      swap(&state.deferredScreenTravel, &deferredScreenTravelScratch)
      swap(&state.hits, &hits)
      swap(&state.traceNodes, &traceNodes)
    }
    if let rootID = rootNodeID {
      emitNodeSubtree(nodeID: rootID, context: rootContext, depth: 0, state: &state)
    }
    for exitingRootID in exitingRoots {
      emitNodeSubtree(nodeID: exitingRootID, context: rootContext, depth: 0, state: &state)
    }
    if !state.deferredScreenTravel.isEmpty {
      emitDeferredScreenTravelNodes(rootClip: rootContext.clipPt, state: &state)
    }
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
        let parentPayload = payloadsByID[parentID]
        if parentPayload?.childIDs.contains(id) != true
          && parentPayload?.maskChildIDs.contains(id) != true
        {
          byParent[parentID, default: []].append(id)
        }
      } else if let parentID = payload.parentID,
        exitingSet.contains(parentID),
        payloadsByID[parentID]?.childIDs.contains(id) == true
          || payloadsByID[parentID]?.maskChildIDs.contains(id) == true
      {
        continue
      } else {
        roots.append(id)
      }
    }
    return (byParent, roots)
  }

  internal func emitNodeSubtree(
    nodeID: NodeID,
    context: EmitContext,
    depth: Int,
    state: inout EncodeState
  ) {
    guard
      let rootFrame = enterEmitFrame(nodeID: nodeID, context: context, depth: depth, state: &state)
    else {
      return
    }
    emitStackScratch.removeAll(keepingCapacity: true)
    defer { emitStackScratch.removeAll(keepingCapacity: true) }
    emitStackScratch.append(rootFrame)
    while !emitStackScratch.isEmpty {
      let topIdx = emitStackScratch.count - 1
      if emitStackScratch[topIdx].maskStage == 0 {
        if emitStackScratch[topIdx].nextChildIndex < emitStackScratch[topIdx].childIDs.count {
          let idx = emitStackScratch[topIdx].nextChildIndex
          emitStackScratch[topIdx].nextChildIndex = idx + 1
          let childID = emitStackScratch[topIdx].childIDs[idx]
          let childCtx = emitStackScratch[topIdx].childContext
          let nextDepth = emitStackScratch[topIdx].depth + 1
          if let frame = enterEmitFrame(
            nodeID: childID, context: childCtx, depth: nextDepth, state: &state
          ) {
            emitStackScratch.append(frame)
          }
          continue
        }
        transitionEmitFrameToMaskStage(&emitStackScratch[topIdx], state: &state)
      } else if emitStackScratch[topIdx].nextMaskIndex
        < emitStackScratch[topIdx].payload.maskChildIDs.count
      {
        let idx = emitStackScratch[topIdx].nextMaskIndex
        emitStackScratch[topIdx].nextMaskIndex = idx + 1
        let maskID = emitStackScratch[topIdx].payload.maskChildIDs[idx]
        let maskCtx = emitStackScratch[topIdx].maskContext
        let nextDepth = emitStackScratch[topIdx].depth + 1
        if let maskCtx,
          let frame = enterEmitFrame(
            nodeID: maskID, context: maskCtx, depth: nextDepth, state: &state
          )
        {
          emitStackScratch.append(frame)
        }
      } else {
        let finished = emitStackScratch.removeLast()
        emitDeferredFocusRingAndFinish(finished, state: &state)
      }
    }
  }

  private func enterEmitFrame(
    nodeID: NodeID,
    context: EmitContext,
    depth: Int,
    state: inout EncodeState
  ) -> EmitFrame? {
    guard depth < Self.maxEmitDepth,
      let payload = payloadsByID[nodeID],
      !(context.isVisuallyHidden || payload.visual.isVisuallyHidden),
      let (presented, fromMotionScene) = resolvePresented(
        for: payload, inExitingSubtree: context.inExitingSubtree
      ),
      !state.activePath.contains(nodeID)
    else {
      return nil
    }
    if presented.isScreenSpaceTraveling && !context.isDeferredScreenTravel {
      enqueueDeferredScreenTravel(nodeID: nodeID, context: context, state: &state)
      return nil
    }
    let ownOffset = Self.resolvedOwnOffset(visual: payload.visual, presented: presented)
    let (rect, stickyDeltaY) = resolveSubtreeRect(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      context: context, ownOffset: ownOffset, scrollOrigins: state.scrollOrigins
    )
    let effectiveContext = applyRevealClipIfNeeded(
      presented: presented, rect: rect, context: context
    )
    if state.recordTrace && fromMotionScene {
      var traced = presented
      traced.rect = rect
      state.traceNodes.append(traced)
    }
    let transformInfo = resolveNodeTransform(
      visual: payload.visual, presented: presented, rect: rect, context: effectiveContext
    )
    let opacity = combinedOpacity(
      for: payload.visual, presented: presented, inherited: effectiveContext.inheritedOpacity
    )
    let isNodeExiting = effectiveContext.inExitingSubtree || presented.phase == .exiting
    let effectiveAllowsHitTesting =
      effectiveContext.allowsHitTesting && payload.visual.allowsHitTesting
    let canPaint = opacity > 0.001
    let isEnteringInteractive =
      !isNodeExiting && (presented.phase == .entering || effectiveContext.inEnteringSubtree)
      && payload.visual.opacity > 0.001 && effectiveAllowsHitTesting
    guard !transformInfo.isDegenerate,
      canPaint || (!isNodeExiting && effectiveAllowsHitTesting)
    else {
      return nil
    }
    return emitAndBuildFrame(
      nodeID: nodeID, payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      rect: rect, stickyDeltaY: stickyDeltaY, ownOffset: ownOffset, context: effectiveContext,
      transformInfo: transformInfo, opacity: opacity, canPaint: canPaint,
      isNodeExiting: isNodeExiting, allowsHitTesting: effectiveAllowsHitTesting,
      isEnteringInteractive: isEnteringInteractive, depth: depth, state: &state
    )
  }

  private func emitAndBuildFrame(
    nodeID: NodeID,
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    rect: LayoutRect,
    stickyDeltaY: Float,
    ownOffset: SIMD2<Float>,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    opacity: Float,
    canPaint: Bool,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    isEnteringInteractive: Bool,
    depth: Int,
    state: inout EncodeState
  ) -> EmitFrame? {
    let hasExitingChildren =
      !state.exitingByParent.isEmpty && !(state.exitingByParent[nodeID]?.isEmpty ?? true)
    let hasChildren = !payload.childIDs.isEmpty || hasExitingChildren
    let hasMasks = !payload.maskChildIDs.isEmpty
    let (openedLayer, clipState, drawOpacity): (Bool, NodeClipState, Float)
    if canPaint {
      (openedLayer, clipState, drawOpacity) = emitSelfAndRecordHit(
        payload: payload, presented: presented, rect: rect, hasChildren: hasChildren,
        context: context, transformInfo: transformInfo, opacity: opacity,
        isNodeExiting: isNodeExiting, allowsHitTesting: allowsHitTesting, hits: &state.hits
      )
    } else if let hitClip = emitHitOnlySelf(
      payload: payload, rect: rect, context: context, transformInfo: transformInfo,
      isEnteringInteractive: isEnteringInteractive, hits: &state.hits
    ) {
      (openedLayer, clipState, drawOpacity) = (false, hitClip, 0.0)
    } else {
      return nil
    }
    let isScrollContainer = !scrollStates.isEmpty && scrollStates[nodeID] != nil
    if !hasChildren && !hasMasks && !openedLayer && !isScrollContainer {
      return nil
    }
    return buildEmitFrame(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene, rect: rect,
      stickyDeltaY: stickyDeltaY, ownOffset: ownOffset, context: context,
      transformInfo: transformInfo, clipState: clipState, drawOpacity: drawOpacity,
      canPaint: canPaint, isNodeExiting: isNodeExiting,
      allowsHitTesting: allowsHitTesting, openedLayer: openedLayer,
      isScrollContainer: isScrollContainer, depth: depth, state: &state
    )
  }
}

extension RenderPipeline {
  private func emitHitOnlySelf(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    isEnteringInteractive: Bool,
    hits: inout [HitEntry]
  ) -> NodeClipState? {
    let baseClip = transformInfo.hasTransform ? Self.unclippedLayoutRect : context.clipPt
    if payload.visual.contentShapeRect || isEnteringInteractive {
      let idx = instanceBuffer.count
      recordHit(
        payload: payload, rect: rect, clipPt: baseClip,
        transform: transformInfo.worldTransform, ancestorClips: transformInfo.ancestorClips,
        instanceRange: idx..<idx, into: &hits
      )
    }
    guard !payload.childIDs.isEmpty else {
      return nil
    }
    let clips =
      payload.visual.clipToBounds || payload.scrollSpec != nil
      || !payload.visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    let childClip = clips ? AppSession.intersectRect(baseClip, rect) : baseClip
    return .hitOnly(childClipPt: childClip)
  }

  private func emitSelfAndRecordHit(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    hasChildren: Bool,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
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
    if let eff = payload.visual.effectSpec, eff.kind == .liquidGlass || eff.phase == .backdrop {
      emitNodeEffectIfNeeded(
        visual: payload.visual, presented: presented, rect: rect, rectPx: rectPx,
        radiiPx: radiiPx, clipPx: clipPx, clipFade: clipFade, opacity: opacity,
        context: context, beforeBackground: true
      )
    } else {
      emitBackdropBlurIfNeeded(
        presented: presented, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity
      )
    }
    let needsClipLayer = needsNestedClipLayer(
      payload: payload, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
      parentClipPx: clipPx, context: context
    )
    let openedLayer = beginLayerIfNeeded(
      payload: payload, presented: presented, hasChildren: hasChildren,
      needsClipLayer: needsClipLayer, transformInfo: transformInfo,
      rectPx: rectPx, clipPx: clipPx, clipFade: clipFade, opacity: opacity
    )
    let drawOpacity: Float = openedLayer ? 1.0 : opacity
    let clipState = resolveNodeClipState(
      payload: payload, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
      openedLayer: openedLayer, hasTransform: transformInfo.hasTransform, context: context
    )
    let hasMasks =
      !payload.visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    emitNodeVisuals(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
      clipState: clipState, openedLayer: openedLayer, opacity: drawOpacity,
      context: context, deferFocusRing: hasChildren || hasMasks
    )
    if !isNodeExiting && allowsHitTesting {
      let hitClipPt = transformInfo.hasTransform ? Self.unclippedLayoutRect : context.clipPt
      recordHit(
        payload: payload,
        rect: rect,
        clipPt: hitClipPt,
        transform: transformInfo.worldTransform,
        ancestorClips: transformInfo.ancestorClips,
        instanceRange: selfStartIdx..<instanceBuffer.count,
        into: &hits
      )
    }
    return (openedLayer, clipState, drawOpacity)
  }
}

extension RenderPipeline {
  private func emitDeferredFocusRingAndFinish(_ frame: EmitFrame, state: inout EncodeState) {
    let visual = frame.payload.visual
    let hasMasks = !visual.clipShapePrimitives.isEmpty || !frame.payload.maskChildIDs.isEmpty
    let hasChildren = !frame.childIDs.isEmpty
    guard frame.canPaint, hasChildren || hasMasks,
      visual.focusRingColor.alpha > 0, visual.focusRingWidth > 0
    else {
      finishEmitFrame(frame, state: &state)
      return
    }
    let rectPx = scaledRect(frame.rect)
    let resolved = resolvePresented(for: frame.payload, inExitingSubtree: frame.isNodeExiting)?.0
    let radiiPx: SIMD4<Float> =
      if let presented = resolved {
        resolvedRadiiPx(visual: visual, presented: presented)
      } else {
        visual.cornerRadii * scale
      }
    if hasMasks && !frame.transformInfo.hasTransform {
      finishEmitFrame(frame, state: &state)
      let parentClipPx = scaledClip(frame.parentContext.clipPt)
      let parentFade = frame.parentContext.clipFade.packed(for: parentClipPx)
      let ringOpacity: Float =
        if let presented = resolved {
          combinedOpacity(
            for: visual, presented: presented, inherited: frame.parentContext.inheritedOpacity
          )
        } else {
          frame.parentContext.inheritedOpacity * visual.opacity
        }
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: parentClipPx, clipFade: parentFade, opacity: ringOpacity
      )
    } else if frame.openedMaskLayer {
      instanceBuffer.append(GPUInstance.layerEnd())
      let selfFade: SIMD4<UInt32> = frame.openedLayer ? .zero : frame.clipState.clipFade
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: frame.clipState.clipPx, clipFade: selfFade, opacity: frame.drawOpacity
      )
      if frame.openedLayer {
        instanceBuffer.append(GPUInstance.layerEnd())
      }
      state.activePath.remove(frame.payload.nodeID)
    } else {
      let selfFade: SIMD4<UInt32> = frame.openedLayer ? .zero : frame.clipState.clipFade
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: frame.clipState.clipPx, clipFade: selfFade, opacity: frame.drawOpacity
      )
      finishEmitFrame(frame, state: &state)
    }
  }

  private func buildEmitFrame(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    rect: LayoutRect,
    stickyDeltaY: Float,
    ownOffset: SIMD2<Float>,
    context: EmitContext,
    transformInfo: NodeTransformInfo,
    clipState: NodeClipState,
    drawOpacity: Float,
    canPaint: Bool,
    isNodeExiting: Bool,
    allowsHitTesting: Bool,
    openedLayer: Bool,
    isScrollContainer: Bool,
    depth: Int,
    state: inout EncodeState
  ) -> EmitFrame {
    let nodeID = payload.nodeID
    state.activePath.insert(nodeID)
    let combinedOwnOffset = SIMD2(ownOffset.x, ownOffset.y + stickyDeltaY)
    let nextLayerScopeID: UInt64
    if openedLayer {
      state.nextLayerScopeID &+= 1
      nextLayerScopeID = state.nextLayerScopeID
    } else {
      nextLayerScopeID = context.layerScopeID
    }
    let childContext = makeChildContext(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      parentContext: context, transformInfo: transformInfo, ownOffset: combinedOwnOffset,
      clipState: clipState, drawOpacity: drawOpacity, layerScopeID: nextLayerScopeID,
      isNodeExiting: isNodeExiting, allowsHitTesting: allowsHitTesting
    )
    if isScrollContainer { state.scrollOrigins.append((id: nodeID, originY: rect.y)) }
    return EmitFrame(
      payload: payload, rect: rect, parentContext: context, childContext: childContext,
      transformInfo: transformInfo, ownOffset: combinedOwnOffset, clipState: clipState,
      drawOpacity: drawOpacity, canPaint: canPaint, isNodeExiting: isNodeExiting,
      openedLayer: openedLayer, pushedScrollOrigin: isScrollContainer, depth: depth,
      childIDs: resolvedEmitChildIDs(for: payload, state: state)
    )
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
    transformInfo: NodeTransformInfo,
    ownOffset: SIMD2<Float>,
    clipState: NodeClipState,
    drawOpacity: Float,
    layerScopeID: UInt64,
    isNodeExiting: Bool,
    allowsHitTesting: Bool
  ) -> EmitContext {
    let nextExitDelta: SIMD2<Float> =
      (presented.phase == .exiting && fromMotionScene)
      ? SIMD2(presented.rect.x - payload.layoutRect.x, presented.rect.y - payload.layoutRect.y)
      : parentContext.ancestorExitDelta
    let enteringTransDelta: SIMD2<Float> =
      (presented.phase == .entering && fromMotionScene)
      ? SIMD2(
        presented.transitionOffset.x.isFinite ? Float(presented.transitionOffset.x) : 0.0,
        presented.transitionOffset.y.isFinite ? Float(presented.transitionOffset.y) : 0.0
      )
      : .zero
    let scrollOffset =
      scrollStates[payload.nodeID].map { state -> SIMD2<Float> in
        let baseY = virtualScrollBaseOffsets[payload.nodeID] ?? 0.0
        return SIMD2(Float(state.offset.x), Float(state.offset.y - baseY))
      } ?? .zero
    let rawInheritedOffset =
      parentContext.inheritedOffset + ownOffset + enteringTransDelta - scrollOffset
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
      inEnteringSubtree: !isNodeExiting
        && (parentContext.inEnteringSubtree || presented.phase == .entering),
      inExitingSubtree: isNodeExiting,
      allowsHitTesting: allowsHitTesting,
      isVisuallyHidden: false,
      transform: transformInfo.worldTransform,
      ancestorClips: transformInfo.ancestorClips,
      layerScopeID: layerScopeID
    )
  }
}
