import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

internal struct SubtreeCollectContext {
  var inheritedClip: LayoutRect
  var inheritedOffset: SIMD2<Float>
  var inheritedOpacity: Float
  var hiddenByDisplayNone: Bool
  var hiddenByCustomContainer: Bool = false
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
      hiddenByCustomContainer: false,
      isVisuallyHidden: false,
      allowsHitTesting: true,
      transform: .identity,
      ancestorClips: []
    )
  }

  func resolve(for node: NodeDescriptor, absRect: LayoutRect, isHiddenByCustom: Bool) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: Self
  ) {
    let isDisplayNone = hiddenByDisplayNone || isHiddenByCustom || node.style.display == .none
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
      hiddenByCustomContainer: hiddenByCustomContainer || isHiddenByCustom,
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
    let isRTL = node.style.layoutDirection.isRTL
    let contentInsetX =
      isRTL
      ? (Self.finiteNonNegative(node.style.padding.trailing)
        + Self.finiteNonNegative(node.style.border.trailing))
      : (Self.finiteNonNegative(node.style.padding.leading)
        + Self.finiteNonNegative(node.style.border.leading))
    let contentInset = SIMD2<Float>(
      contentInsetX,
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
    if let hl = readOnlySelectionHighlights[node.id], node.text != nil {
      let rects = textSelectionRects(nodeID: node.id, range: hl.range)
      if !rects.isEmpty {
        strippedVisual.selectionHighlightRects = rects
        strippedVisual.selectionHighlightColor = hl.color
      }
    }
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
      textInstances: emitLocalTextInstances(
        for: node, rect: absRect, scale: scale, payloadIndex: payloadIndex, into: &builder
      ),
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

  internal func collectSubtree(
    node root: NodeDescriptor,
    parentID: NodeID?,
    context: SubtreeCollectContext,
    scale: Float,
    reusedSubtreeRoots: Set<NodeID>,
    hadDuplicateNodeIDs: Bool,
    skipReusedPayloads: Bool,
    emittedNodeIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) -> CollectOutcome {
    let allowCache = !hadDuplicateNodeIDs
    var hitSubtreeRoots: Set<NodeID> = []
    var recordedSubtreeEntries: [NodeID: CollectSubtreeCacheEntry] = [:]
    var directVisibleIDs: Set<NodeID> = []
    let rootVisibleID: NodeID? =
      (context.hiddenByDisplayNone || root.style.display == .none) ? nil : root.id

    if allowCache,
      tryAppendCachedCollectSubtree(
        node: root, parentID: parentID, context: context, isMaskChild: false,
        scale: scale, reusedSubtreeRoots: reusedSubtreeRoots,
        skipReusedPayloads: skipReusedPayloads, hitSubtreeRoots: &hitSubtreeRoots,
        into: &builder
      ) != nil
    {
      return finalizeCollectVisibility(
        rootVisibleID: rootVisibleID, skipReusedPayloads: skipReusedPayloads,
        hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
        directVisibleIDs: directVisibleIDs
      )
    }
    var recordingRootIndex: Int?
    guard
      let rootFrame = enterCollectFrame(
        node: root, parentID: parentID, context: context, isMaskChild: false,
        scale: scale, allowCache: allowCache, recordingRootIndex: &recordingRootIndex,
        stackCount: 0, emittedNodeIDs: &emittedNodeIDs,
        directVisibleIDs: &directVisibleIDs, into: &builder
      )
    else {
      return finalizeCollectVisibility(
        rootVisibleID: nil, skipReusedPayloads: skipReusedPayloads,
        hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
        directVisibleIDs: directVisibleIDs
      )
    }
    var stack: [CollectFrame] = [rootFrame]
    drainCollectStack(
      &stack, scale: scale, allowCache: allowCache, reusedSubtreeRoots: reusedSubtreeRoots,
      skipReusedPayloads: skipReusedPayloads, recordingRootIndex: &recordingRootIndex,
      hitSubtreeRoots: &hitSubtreeRoots, recordedSubtreeEntries: &recordedSubtreeEntries,
      emittedNodeIDs: &emittedNodeIDs, directVisibleIDs: &directVisibleIDs, into: &builder
    )
    return finalizeCollectVisibility(
      rootVisibleID: rootVisibleID, skipReusedPayloads: skipReusedPayloads,
      hitSubtreeRoots: hitSubtreeRoots, recordedSubtreeEntries: recordedSubtreeEntries,
      directVisibleIDs: directVisibleIDs
    )
  }

  private func drainCollectStack(
    _ stack: inout [CollectFrame],
    scale: Float,
    allowCache: Bool,
    reusedSubtreeRoots: Set<NodeID>,
    skipReusedPayloads: Bool,
    recordingRootIndex: inout Int?,
    hitSubtreeRoots: inout Set<NodeID>,
    recordedSubtreeEntries: inout [NodeID: CollectSubtreeCacheEntry],
    emittedNodeIDs: inout Set<NodeID>,
    directVisibleIDs: inout Set<NodeID>,
    into builder: inout CommitBuilderState
  ) {
    while !stack.isEmpty {
      let topIdx = stack.count - 1
      if stack[topIdx].nextChildIndex < stack[topIdx].node.children.count {
        let idx = stack[topIdx].nextChildIndex
        stack[topIdx].nextChildIndex = idx + 1
        stepCollectChild(
          stack[topIdx].node.children[idx], isMaskChild: false, parentIdx: topIdx,
          context: stack[topIdx].childContext, scale: scale, allowCache: allowCache,
          reusedSubtreeRoots: reusedSubtreeRoots, skipReusedPayloads: skipReusedPayloads,
          recordingRootIndex: &recordingRootIndex, hitSubtreeRoots: &hitSubtreeRoots,
          emittedNodeIDs: &emittedNodeIDs, directVisibleIDs: &directVisibleIDs,
          into: &builder, stack: &stack
        )
      } else if stack[topIdx].nextMaskIndex < stack[topIdx].node.maskDescriptor.count {
        let idx = stack[topIdx].nextMaskIndex
        stack[topIdx].nextMaskIndex = idx + 1
        var maskContext = stack[topIdx].childContext
        maskContext.allowsHitTesting = false
        maskContext.inheritedOpacity = 1.0
        stepCollectChild(
          stack[topIdx].node.maskDescriptor[idx], isMaskChild: true, parentIdx: topIdx,
          context: maskContext, scale: scale, allowCache: allowCache,
          reusedSubtreeRoots: reusedSubtreeRoots, skipReusedPayloads: skipReusedPayloads,
          recordingRootIndex: &recordingRootIndex, hitSubtreeRoots: &hitSubtreeRoots,
          emittedNodeIDs: &emittedNodeIDs, directVisibleIDs: &directVisibleIDs,
          into: &builder, stack: &stack
        )
      } else {
        finishCollectFrame(
          stack.removeLast(), recordingRootIndex: &recordingRootIndex,
          recordedSubtreeEntries: &recordedSubtreeEntries, into: &builder, stack: &stack
        )
      }
    }
  }
}
