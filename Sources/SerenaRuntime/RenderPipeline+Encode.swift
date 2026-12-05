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
    hits.reserveCapacity(committedOrder.count + exitingNodeIDs.count)
    if recordTrace {
      traceNodes.reserveCapacity(committedOrder.count + exitingNodeIDs.count)
    }

    let (exitingByParent, exitingRoots) = partitionExitingNodes()
    let rootContext = EmitContext(
      inheritedOffset: .zero,
      ancestorExitDelta: .zero,
      clipPt: LayoutRect(x: 0, y: 0, width: viewport.x, height: viewport.y),
      inheritedOpacity: 1.0,
      inExitingSubtree: false
    )
    var activePath: Set<NodeID> = []
    if let rootID = rootNodeID {
      emitNodeSubtree(
        nodeID: rootID,
        context: rootContext,
        exitingByParent: exitingByParent,
        activePath: &activePath,
        depth: 0,
        recordTrace: recordTrace,
        hits: &hits,
        traceNodes: &traceNodes
      )
    }
    for exitingRootID in exitingRoots {
      emitNodeSubtree(
        nodeID: exitingRootID,
        context: rootContext,
        exitingByParent: exitingByParent,
        activePath: &activePath,
        depth: 0,
        recordTrace: recordTrace,
        hits: &hits,
        traceNodes: &traceNodes
      )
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
    exitingByParent: [NodeID: [NodeID]],
    activePath: inout Set<NodeID>,
    depth: Int,
    recordTrace: Bool,
    hits: inout [HitEntry],
    traceNodes: inout [PresentedNode]
  ) {
    guard depth < Self.maxEmitDepth,
      activePath.insert(nodeID).inserted,
      let payload = payloadsByID[nodeID],
      let (presented, fromMotionScene) = resolvePresented(
        for: payload, inExitingSubtree: context.inExitingSubtree
      )
    else {
      return
    }
    defer { activePath.remove(nodeID) }

    let ownLiveOffset = payload.visual.liveOffset?.value ?? .zero
    let baseOffset =
      fromMotionScene
      ? context.inheritedOffset : (context.inheritedOffset + context.ancestorExitDelta)
    let rect = resolvedRect(
      presented: presented, inheritedOffset: baseOffset, liveOffset: ownLiveOffset)
    if recordTrace && fromMotionScene {
      var traced = presented
      traced.rect = rect
      traceNodes.append(traced)
    }

    let opacity = combinedOpacity(
      for: payload.visual, presented: presented, inherited: context.inheritedOpacity)
    guard opacity > 0.001 else {
      return
    }

    let rectPx = scaledRect(rect)
    let clipPx = scaledClip(context.clipPt)
    let radiiPx = resolvedRadiiPx(visual: payload.visual, presented: presented)
    let selfStartIdx = instanceBuffer.count

    emitBackdropBlurIfNeeded(
      visual: payload.visual, rectPx: rectPx, radiiPx: radiiPx, clipPx: clipPx, opacity: opacity)
    let hasChildren = !payload.childIDs.isEmpty || !(exitingByParent[nodeID]?.isEmpty ?? true)
    let openedLayer = beginLayerIfNeeded(
      visual: payload.visual, presented: presented, hasChildren: hasChildren,
      rectPx: rectPx, clipPx: clipPx, opacity: opacity)
    let drawOpacity: Float = openedLayer ? 1.0 : opacity
    let childClipPt =
      (payload.visual.clipToBounds || payload.scrollSpec != nil)
      ? AppSession.intersectRect(context.clipPt, rect) : context.clipPt

    emitNodeVisuals(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx,
      radiiPx: radiiPx, clipPx: clipPx, contentClipPx: scaledClip(childClipPt), opacity: drawOpacity
    )
    let isNodeExiting = context.inExitingSubtree || presented.phase == .exiting
    if !isNodeExiting {
      recordHit(
        payload: payload, rect: rect, clipPt: context.clipPt,
        instanceRange: selfStartIdx..<instanceBuffer.count, into: &hits)
    }
    let childContext = makeChildContext(
      payload: payload, presented: presented, fromMotionScene: fromMotionScene,
      parentContext: context, ownLiveOffset: ownLiveOffset, childClipPt: childClipPt,
      drawOpacity: drawOpacity, isNodeExiting: isNodeExiting)
    emitNodeChildren(
      payload: payload, childContext: childContext, exitingByParent: exitingByParent,
      activePath: &activePath, depth: depth + 1, recordTrace: recordTrace,
      hits: &hits, traceNodes: &traceNodes)
    if openedLayer {
      instanceBuffer.append(GPUInstance.layerEnd())
    }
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
    childClipPt: LayoutRect,
    drawOpacity: Float,
    isNodeExiting: Bool
  ) -> EmitContext {
    let nextExitDelta: SIMD2<Float> =
      (presented.phase == .exiting && fromMotionScene)
      ? SIMD2(presented.rect.x - payload.layoutRect.x, presented.rect.y - payload.layoutRect.y)
      : parentContext.ancestorExitDelta
    let scrollOffset =
      scrollStates[payload.nodeID].map { SIMD2(Float($0.offset.x), Float($0.offset.y)) } ?? .zero
    return EmitContext(
      inheritedOffset: parentContext.inheritedOffset + ownLiveOffset - scrollOffset,
      ancestorExitDelta: nextExitDelta,
      clipPt: childClipPt,
      inheritedOpacity: drawOpacity,
      inExitingSubtree: isNodeExiting
    )
  }

  private func emitBackdropBlurIfNeeded(
    visual: NodeVisual,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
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
        clip: clipPx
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

  private func beginLayerIfNeeded(
    visual: NodeVisual,
    presented: PresentedNode,
    hasChildren: Bool,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float
  ) -> Bool {
    let effectiveBlur = max(Float(presented.blur), 0.0)
    let rotation = Float(presented.rotation)
    let needsGroupOpacityLayer = hasChildren && opacity < 0.999
    let needsLayer =
      visual.layerIsolation || effectiveBlur > 0.05 || abs(rotation) > 1e-4
      || needsGroupOpacityLayer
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
        clip: clipPx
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
    exitingByParent: [NodeID: [NodeID]],
    activePath: inout Set<NodeID>,
    depth: Int,
    recordTrace: Bool,
    hits: inout [HitEntry],
    traceNodes: inout [PresentedNode]
  ) {
    for childID in payload.childIDs {
      emitNodeSubtree(
        nodeID: childID, context: childContext, exitingByParent: exitingByParent,
        activePath: &activePath, depth: depth, recordTrace: recordTrace,
        hits: &hits, traceNodes: &traceNodes
      )
    }
    if let exitingChildren = exitingByParent[payload.nodeID] {
      for exitingChildID in exitingChildren {
        emitNodeSubtree(
          nodeID: exitingChildID, context: childContext, exitingByParent: exitingByParent,
          activePath: &activePath, depth: depth, recordTrace: recordTrace,
          hits: &hits, traceNodes: &traceNodes
        )
      }
    }
  }

  private func emitNodeVisuals(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    contentClipPx: SIMD4<Float>,
    opacity: Float
  ) {
    let visual = payload.visual
    if rectPx.z > 0 && rectPx.w > 0 && visual.shadowColor.alpha > 0
      && (visual.shadowSigma > 0 || visual.shadowOffset != .zero)
    {
      let shadowRect = SIMD4<Float>(
        rectPx.x + visual.shadowOffset.x * scale,
        rectPx.y + visual.shadowOffset.y * scale,
        rectPx.z,
        rectPx.w
      )
      instanceBuffer.append(
        GPUInstance(
          rect: shadowRect,
          radii: radiiPx,
          fill: visual.shadowColor.scaledOpacity(by: opacity).simd,
          border: .zero,
          params: SIMD4(
            0, PrimitiveKind.shadow.shaderValue, max(visual.shadowSigma * scale, 0.01), 1.0
          ),
          uv: .zero,
          clip: clipPx,
          fade: .zero
        )
      )
    }

    emitNodeBackground(
      visual: visual,
      presented: presented,
      rectPx: rectPx,
      radiiPx: radiiPx,
      clipPx: clipPx,
      opacity: opacity
    )
    emitNodeText(
      payload: payload,
      rect: rect,
      rectPx: rectPx,
      clipPx: contentClipPx,
      opacity: opacity
    )
  }

  private func emitNodeBackground(
    visual: NodeVisual,
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 else {
      return
    }
    let borderWidthPx = max(visual.borderWidth, 0) * scale
    let borderColor = visual.borderColor.scaledOpacity(by: opacity)

    if let gradient = visual.gradient {
      emitGradient(
        gradient,
        rectPx: rectPx,
        radiiPx: radiiPx,
        clipPx: clipPx,
        opacity: opacity,
        borderColor: borderColor,
        borderWidthPx: borderWidthPx
      )
      return
    }

    let baseFill = visual.liveBackground?.value ?? presented.fill
    let fillColor = baseFill.scaledOpacity(by: opacity)
    if fillColor.alpha > 0 || (borderWidthPx > 0 && borderColor.alpha > 0) {
      instanceBuffer.append(
        GPUInstance(
          rect: rectPx,
          radii: radiiPx,
          fill: fillColor.simd,
          border: borderColor.simd,
          params: SIMD4(borderWidthPx, PrimitiveKind.rect.shaderValue, 0.5, opacity),
          uv: .zero,
          clip: clipPx,
          fade: .zero
        )
      )
    }
  }

  private func emitGradient(
    _ gradient: NodeGradient,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float,
    borderColor: Color,
    borderWidthPx: Float
  ) {
    switch gradient {
    case .vertical(let top, let bottom):
      instanceBuffer.append(
        GPUInstance(
          rect: rectPx,
          radii: radiiPx,
          fill: top.scaledOpacity(by: opacity).simd,
          border: .zero,
          params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0.5, 1.0),
          uv: bottom.scaledOpacity(by: opacity).simd,
          clip: clipPx,
          fade: .zero
        )
      )
    case .radial(let inner, let outer):
      let halfW = max(rectPx.z * 0.5, 1.0)
      let halfH = max(rectPx.w * 0.5, 1.0)
      instanceBuffer.append(
        GPUInstance(
          rect: rectPx,
          radii: radiiPx,
          fill: inner.scaledOpacity(by: opacity).simd,
          border: outer.scaledOpacity(by: opacity).simd,
          params: SIMD4(0, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0),
          uv: SIMD4(halfW, halfH, halfW, halfH),
          clip: clipPx,
          fade: .zero
        )
      )
    }
    if borderWidthPx > 0 && borderColor.alpha > 0 {
      instanceBuffer.append(
        GPUInstance(
          rect: rectPx,
          radii: radiiPx,
          fill: .zero,
          border: borderColor.simd,
          params: SIMD4(borderWidthPx, PrimitiveKind.rect.shaderValue, 0.5, opacity),
          uv: .zero,
          clip: clipPx,
          fade: .zero
        )
      )
    }
  }

  private func emitNodeText(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    opacity: Float
  ) {
    guard !payload.textInstances.isEmpty && rectPx.z > 0 && rectPx.w > 0 else {
      return
    }
    let dx = (rect.x + payload.contentInsetOrigin.x) * scale
    let dy = (rect.y + payload.contentInsetOrigin.y) * scale
    let glyphKind = PrimitiveKind.glyph.shaderValue

    for template in payload.textInstances {
      var inst = template
      inst.rect.x += dx
      inst.rect.y += dy
      if inst.params.y == glyphKind && inst.radii.w > 0 {
        inst.radii.x += dx
        inst.radii.y += dy
      }
      if opacity < 1.0 {
        inst.fill *= opacity
      }
      inst.clip = clipPx
      instanceBuffer.append(inst)
    }
  }

  private func resolvedRect(
    presented: PresentedNode,
    inheritedOffset: SIMD2<Float>,
    liveOffset: SIMD2<Float>
  ) -> LayoutRect {
    var rect = presented.rect
    let rawScale = Float(presented.scale)
    let nodeScale = rawScale.isFinite ? max(rawScale, 0.0) : 1.0
    if abs(nodeScale - 1.0) > 1e-4 {
      let cx = rect.x + rect.width * 0.5
      let cy = rect.y + rect.height * 0.5
      let sw = max(rect.width * nodeScale, 0.0)
      let sh = max(rect.height * nodeScale, 0.0)
      rect = LayoutRect(x: cx - sw * 0.5, y: cy - sh * 0.5, width: sw, height: sh)
    }
    rect.x += inheritedOffset.x + liveOffset.x
    rect.y += inheritedOffset.y + liveOffset.y
    return rect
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

  private func scaledClip(_ clip: LayoutRect) -> SIMD4<Float> {
    SIMD4(
      clip.x * scale,
      clip.y * scale,
      (clip.x + clip.width) * scale,
      (clip.y + clip.height) * scale
    )
  }
}
