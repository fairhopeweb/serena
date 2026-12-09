import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

internal struct SubtreeCollectContext {
  var inheritedClip: LayoutRect
  var inheritedOffset: SIMD2<Float>
  var inheritedOpacity: Float
  var hiddenByDisplayNone: Bool
  var isVisuallyHidden: Bool
  var allowsHitTesting: Bool
  var transform: HitTransform = .identity
  var ancestorClips: [HitClip] = []

  static func root(clip: LayoutRect) -> Self {
    Self(
      inheritedClip: clip,
      inheritedOffset: .zero,
      inheritedOpacity: 1.0,
      hiddenByDisplayNone: false,
      isVisuallyHidden: false,
      allowsHitTesting: true,
      transform: .identity,
      ancestorClips: []
    )
  }

  func resolve(for node: NodeDescriptor, absRect: LayoutRect) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: Self
  ) {
    let isDisplayNone = hiddenByDisplayNone || node.style.display == .none
    let rawOffset = inheritedOffset + node.visual.combinedOffset
    let effectiveOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0,
      rawOffset.y.isFinite ? rawOffset.y : 0
    )
    let effectiveHidden = isVisuallyHidden || node.visual.isVisuallyHidden
    let effectiveAllowsHit = allowsHitTesting && node.visual.allowsHitTesting
    let effectiveOpacity = resolvedOpacity(for: node.visual)
    let hx = absRect.x + effectiveOffset.x
    let hy = absRect.y + effectiveOffset.y
    let hitRect = LayoutRect(
      x: hx.isFinite ? hx : absRect.x,
      y: hy.isFinite ? hy : absRect.y,
      width: absRect.width,
      height: absRect.height
    )
    let (localTransform, isDegenerateScale) = Self.resolveLocalTransform(
      visual: node.visual, rect: hitRect
    )
    let hasTransform = !localTransform.isIdentity
    let nodeTransform = transform.concatenating(localTransform)
    let nodeAncestorClips: [HitClip] =
      hasTransform
      ? (ancestorClips + [HitClip(rect: inheritedClip, transform: transform)])
      : ancestorClips
    let hitClip = hasTransform ? RenderPipeline.unclippedLayoutRect : inheritedClip
    let emitHit =
      !isDisplayNone && !effectiveHidden && !isDegenerateScale && effectiveAllowsHit
      && (effectiveOpacity > 0.001 || node.visual.contentShapeRect)
    let clipsChildren =
      node.visual.clipToBounds || node.scrollEnabled
      || !node.visual.clipShapePrimitives.isEmpty || !node.maskDescriptor.isEmpty
    let childClip: LayoutRect =
      isDisplayNone ? .zero : (clipsChildren ? AppSession.intersectRect(hitClip, hitRect) : hitClip)
    let next = Self(
      inheritedClip: childClip,
      inheritedOffset: effectiveOffset,
      inheritedOpacity: effectiveOpacity,
      hiddenByDisplayNone: isDisplayNone || isDegenerateScale,
      isVisuallyHidden: effectiveHidden,
      allowsHitTesting: effectiveAllowsHit,
      transform: nodeTransform,
      ancestorClips: nodeAncestorClips
    )
    return (hitRect, hitClip, nodeTransform, nodeAncestorClips, emitHit, next)
  }

  private func resolvedOpacity(for visual: NodeVisual) -> Float {
    let base: Float = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let live: Float =
      visual.liveOpacity.map { l in
        let v = l.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    return inheritedOpacity * min(max(base * live, 0.0), 1.0)
  }

  private static func resolveLocalTransform(
    visual: NodeVisual,
    rect: LayoutRect
  ) -> (transform: HitTransform, isDegenerate: Bool) {
    let scale = visual.scale
    let isDegenerate = abs(scale.x) <= 1e-5 || abs(scale.y) <= 1e-5
    let scalePivot = SIMD2<Float>(
      rect.x + visual.scaleAnchor.x * rect.width,
      rect.y + visual.scaleAnchor.y * rect.height
    )
    let rotPivot = SIMD2<Float>(
      rect.x + visual.rotationAnchor.x * rect.width,
      rect.y + visual.rotationAnchor.y * rect.height
    )
    let transform = HitTransform.nodeTransform(
      scale: scale, scalePivot: scalePivot,
      rotation: visual.rotationRadians, rotationPivot: rotPivot
    )
    return (transform, isDegenerate)
  }
}

extension AppSession {
  internal func reconcileMaskWrapper(
    for nodeID: NodeID,
    maskLayoutIDs: [LayoutNodeID]
  ) -> LayoutNodeID? {
    guard !maskLayoutIDs.isEmpty else {
      removeMaskWrapper(for: nodeID)
      return nil
    }
    let wrapperStyle = CompactStyle(
      display: .flex,
      direction: .column,
      position: .absolute,
      insets: PositionInsets(top: 0, right: 0, bottom: 0, left: 0)
    )
    let wrapperID: LayoutNodeID
    if let existing = maskWrapperLayoutIDByNodeID[nodeID] {
      wrapperID = existing
      layoutStore.setStyle(wrapperStyle, for: wrapperID)
    } else {
      wrapperID = layoutStore.addNode(style: wrapperStyle)
      maskWrapperLayoutIDByNodeID[nodeID] = wrapperID
    }
    layoutStore.setChildren(maskLayoutIDs, for: wrapperID)
    return wrapperID
  }

  internal func removeMaskWrapper(for nodeID: NodeID) {
    if let wrapperID = maskWrapperLayoutIDByNodeID.removeValue(forKey: nodeID) {
      layoutStore.removeNode(wrapperID)
    }
  }

  internal func appendVisibleNode(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> Int {
    let payloadIndex = builder.nodes.count
    let payload = buildPresentedPayload(
      node: node, parentID: parentID, absRect: absRect,
      payloadIndex: payloadIndex, scale: scale, into: &builder
    )
    builder.targets.append(makeMotionTarget(for: node, rect: absRect))
    builder.nodes.append(payload)
    if emitHit {
      builder.hitEntries.append(
        HitEntry(
          nodeID: node.id,
          key: node.key,
          role: node.role,
          label: node.label,
          rect: hitRect,
          clipRect: hitClip,
          instanceRange: 0..<0,
          provenance: node.provenance,
          transform: hitTransform,
          ancestorClips: hitAncestorClips
        )
      )
    }
    return payloadIndex
  }

  private func buildPresentedPayload(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    payloadIndex: Int,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> PresentedNodePayload {
    let contentInset = SIMD2<Float>(
      Self.finiteNonNegative(node.style.padding.leading)
        + Self.finiteNonNegative(node.style.border.leading),
      Self.finiteNonNegative(node.style.padding.top)
        + Self.finiteNonNegative(node.style.border.top)
    )
    let resolvedImage = node.visual.image.flatMap { image in
      stageNodeImage(image, payloadIndex: payloadIndex, target: .nodeBackground, into: &builder)
    }
    let canvasMedia = stageCanvasPrimitivesMedia(
      node.visual.canvasPrimitives,
      payloadIndex: payloadIndex, isClipShape: false, scale: scale, into: &builder
    )
    let clipMedia = stageCanvasPrimitivesMedia(
      node.visual.clipShapePrimitives,
      payloadIndex: payloadIndex, isClipShape: true, scale: scale, into: &builder
    )
    var strippedVisual = node.visual
    strippedVisual.image = nil
    strippedVisual.gradient = strippedVisual.gradient?.normalizedForRender()
    strippedVisual.canvasPrimitives = canvasMedia.stripped
    strippedVisual.clipShapePrimitives = clipMedia.stripped
    return PresentedNodePayload(
      nodeID: node.id,
      parentID: parentID,
      childIDs: [],
      maskChildIDs: [],
      key: node.key,
      role: node.role,
      label: node.label,
      layoutRect: absRect,
      contentInsetOrigin: contentInset,
      visual: strippedVisual,
      resolvedImage: resolvedImage,
      textInstances: emitLocalTextInstances(for: node, rect: absRect, scale: scale),
      canvasTextInstances: canvasMedia.texts,
      canvasResolvedImages: canvasMedia.images,
      clipShapeTextInstances: clipMedia.texts,
      clipShapeResolvedImages: clipMedia.images,
      scrollSpec: makeScrollSpec(for: node, rect: absRect),
      provenance: node.provenance
    )
  }

  private func makeMotionTarget(for node: NodeDescriptor, rect: LayoutRect) -> SceneTargetNode {
    let safeOpacity =
      node.visual.opacity.isFinite ? min(max(node.visual.opacity, 0.0), 1.0) : 1.0
    return SceneTargetNode(
      id: node.id.motionID,
      rect: rect,
      opacity: Double(safeOpacity),
      scale: 1.0,
      rotation: 0.0,
      cornerRadius: Double(abs(node.visual.cornerRadii.x)),
      blur: Double(node.visual.layerBlurSigma),
      fill: node.visual.background,
      transition: node.transition ?? .identity,
      layoutCurve: node.motion ?? .instant
    )
  }

  private struct CollectFrame {
    let node: NodeDescriptor
    let layoutID: LayoutNodeID
    let absRect: LayoutRect
    let isHidden: Bool
    let isMaskChild: Bool
    let payloadIndex: Int?
    let childContext: SubtreeCollectContext
    var nextChildIndex: Int = 0
    var nextMaskIndex: Int = 0
    var childSnapshots: [RuntimeNodeSnapshot] = []
    var visibleChildIDs: [NodeID] = []
    var visibleMaskChildIDs: [NodeID] = []
  }

  internal func collectSubtree(
    node root: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    scale: Float,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> RuntimeNodeSnapshot? {
    guard
      let rootFrame = enterCollectFrame(
        node: root, parentID: parentID, context: context, isMaskChild: false,
        scale: scale, emittedNodeIDs: &emittedNodeIDs, into: &builder
      )
    else {
      return nil
    }
    var stack: [CollectFrame] = [rootFrame]
    var rootSnapshot: RuntimeNodeSnapshot?
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].node.children.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        let child = stack[topIdx].node.children[idx]
        if let frame = enterCollectFrame(
          node: child, parentID: stack[topIdx].node.id,
          context: stack[topIdx].childContext, isMaskChild: false,
          scale: scale, emittedNodeIDs: &emittedNodeIDs, into: &builder
        ) {
          stack.append(frame)
        }
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        let maskChild = stack[topIdx].node.maskDescriptor[idx]
        var maskContext = stack[topIdx].childContext
        maskContext.allowsHitTesting = false
        maskContext.inheritedOpacity = 1.0
        if let frame = enterCollectFrame(
          node: maskChild, parentID: stack[topIdx].node.id,
          context: maskContext, isMaskChild: true,
          scale: scale, emittedNodeIDs: &emittedNodeIDs, into: &builder
        ) {
          stack.append(frame)
        }
      } else {
        let snap = finishCollectFrame(stack.removeLast(), into: &builder, stack: &stack)
        if stack.isEmpty { rootSnapshot = snap }
      }
    }
    return rootSnapshot
  }

  private func enterCollectFrame(
    node: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    isMaskChild: Bool,
    scale: Float,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectFrame? {
    guard emittedNodeIDs.insert(node.id).inserted else {
      return nil
    }
    let layoutID = layoutIDByNodeID[node.id] ?? LayoutNodeID(rawValue: 0)
    let isHidden = context.hiddenByDisplayNone || node.style.display == .none
    let absRect = isHidden ? LayoutRect.zero : layoutStore.absoluteLayout(of: layoutID)
    lastRects[node.id] = absRect
    let resolved = context.resolve(for: node, absRect: absRect)
    var payloadIndex: Int?
    if !isHidden {
      payloadIndex = appendVisibleNode(
        node: node, parentID: parentID, absRect: absRect,
        hitRect: resolved.hitRect, hitClip: resolved.hitClip,
        hitTransform: resolved.hitTransform, hitAncestorClips: resolved.hitAncestorClips,
        emitHit: resolved.emitHit, scale: scale, into: &builder
      )
    }
    var frame = CollectFrame(
      node: node, layoutID: layoutID, absRect: absRect, isHidden: isHidden,
      isMaskChild: isMaskChild, payloadIndex: payloadIndex, childContext: resolved.childContext
    )
    frame.childSnapshots.reserveCapacity(node.children.count)
    return frame
  }

  private func finishCollectFrame(
    _ finished: CollectFrame,
    into builder: inout CommitBuilderState,
    stack: inout [CollectFrame]
  ) -> RuntimeNodeSnapshot {
    if let payloadIndex = finished.payloadIndex {
      builder.nodes[payloadIndex].childIDs = finished.visibleChildIDs
      builder.nodes[payloadIndex].maskChildIDs = finished.visibleMaskChildIDs
    }
    let snap = RuntimeNodeSnapshot(
      nodeID: finished.node.id, layoutNodeID: finished.layoutID,
      key: finished.node.key, role: finished.node.role, label: finished.node.label,
      text: finished.node.text?.0, rect: finished.absRect,
      provenance: finished.node.provenance, scrollEnabled: finished.node.scrollEnabled,
      children: finished.childSnapshots
    )
    if !stack.isEmpty {
      let parentIdx = stack.count - 1
      let selfVisible = !stack[parentIdx].isHidden && finished.node.style.display != .none
      if finished.isMaskChild {
        if selfVisible {
          stack[parentIdx].visibleMaskChildIDs.append(finished.node.id)
        }
      } else {
        stack[parentIdx].childSnapshots.append(snap)
        if selfVisible {
          stack[parentIdx].visibleChildIDs.append(finished.node.id)
        }
      }
    }
    return snap
  }
}
