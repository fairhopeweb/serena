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

  func resolve(
    for node: NodeDescriptor,
    absRect: LayoutRect,
    isHiddenByCustom: Bool,
    overrideOffset: SIMD2<Float>? = nil
  ) -> (
    hitRect: LayoutRect,
    hitClip: LayoutRect,
    hitTransform: HitTransform,
    hitAncestorClips: [HitClip],
    emitHit: Bool,
    childContext: Self
  ) {
    let isDisplayNone = hiddenByDisplayNone || isHiddenByCustom || node.style.display == .none
    let ownOffset: SIMD2<Float>
    if let overrideOffset {
      let live = node.visual.liveOffset?.value ?? .zero
      ownOffset = SIMD2(
        (overrideOffset.x.isFinite ? overrideOffset.x : 0) + (live.x.isFinite ? live.x : 0),
        (overrideOffset.y.isFinite ? overrideOffset.y : 0) + (live.y.isFinite ? live.y : 0)
      )
    } else {
      ownOffset = node.visual.combinedOffset
    }
    let rawOffset = inheritedOffset + ownOffset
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
    guard visual.hasColdState else {
      return (.identity, false)
    }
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
    let effectiveOffset = resolvedMatchedFollowerOffsets[node.id] ?? node.visual.offset
    let (payload, textTransitionGen) = buildPresentedPayload(
      node: node, parentID: parentID, absRect: absRect, effectiveOffset: effectiveOffset,
      payloadIndex: payloadIndex, scale: scale, into: &builder
    )
    builder.targets.append(
      makeMotionTarget(
        for: node, rect: absRect, effectiveOffset: effectiveOffset,
        textTransitionGen: textTransitionGen
      )
    )
    if !node.loopSpecs.isEmpty {
      builder.loopAttachments.append((nodeID: node.id.motionID, specs: node.loopSpecs))
    }
    builder.nodes.append(payload)
    _ = (hitRect, hitClip, hitTransform, hitAncestorClips, emitHit)
    return payloadIndex
  }

  private struct StagedPayloadMedia {
    let resolvedImage: ResolvedNodeImage?
    let canvasTexts: [Int: [GPUInstance]]
    let canvasImages: [Int: ResolvedNodeImage]
    let clipTexts: [Int: [GPUInstance]]
    let clipImages: [Int: ResolvedNodeImage]
    let strippedVisual: NodeVisual
  }

  private func stagePayloadVisualAndMedia(
    node: NodeDescriptor,
    effectiveOffset: SIMD2<Float>,
    payloadIndex: Int,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> StagedPayloadMedia {
    let resolvedImage = node.visual.image.flatMap { image in
      stageNodeImage(image, payloadIndex: payloadIndex, target: .nodeBackground, into: &builder)
    }
    let hasCold = node.visual.hasColdState
    let canvas =
      hasCold
      ? stageCanvasPrimitivesMedia(
        node.visual.canvasPrimitives,
        payloadIndex: payloadIndex, isClipShape: false, scale: scale, into: &builder
      )
      : (stripped: [], texts: [:], images: [:])
    let clip =
      hasCold
      ? stageCanvasPrimitivesMedia(
        node.visual.clipShapePrimitives,
        payloadIndex: payloadIndex, isClipShape: true, scale: scale, into: &builder
      )
      : (stripped: [], texts: [:], images: [:])
    var visual = node.visual
    if hasCold || effectiveOffset != .zero {
      visual.offset = effectiveOffset
      visual.image = nil
      visual.gradient = visual.gradient?.normalizedForRender()
      visual.canvasPrimitives = canvas.stripped
      visual.clipShapePrimitives = clip.stripped
    }
    if let hl = readOnlySelectionHighlights[node.id], node.text != nil {
      let rects = textSelectionRects(nodeID: node.id, range: hl.range)
      if !rects.isEmpty {
        visual.selectionHighlightRects = rects
        visual.selectionHighlightColor = hl.color
      }
    }
    return StagedPayloadMedia(
      resolvedImage: resolvedImage,
      canvasTexts: canvas.texts,
      canvasImages: canvas.images,
      clipTexts: clip.texts,
      clipImages: clip.images,
      strippedVisual: visual
    )
  }

  private func buildPresentedPayload(
    node: NodeDescriptor,
    parentID: NodeID?,
    absRect: LayoutRect,
    effectiveOffset: SIMD2<Float>,
    payloadIndex: Int,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> (payload: PresentedNodePayload, textTransitionGen: UInt64) {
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
    let media = stagePayloadVisualAndMedia(
      node: node,
      effectiveOffset: effectiveOffset,
      payloadIndex: payloadIndex,
      scale: scale,
      into: &builder
    )
    let textInsts = emitLocalTextInstances(
      for: node, rect: absRect, scale: scale, payloadIndex: payloadIndex, into: &builder
    )
    let (textTransition, textGen) =
      node.textContentTransition == .none && previousTextTransitionByNodeID[node.id] == nil
      ? (nil, UInt64(0))
      : resolveTextContentTransition(
        for: node, rect: absRect, scale: scale, payloadIndex: payloadIndex,
        newInstances: textInsts.instances, into: &builder
      )
    let payload = PresentedNodePayload(
      nodeID: node.id,
      parentID: parentID,
      childIDs: [],
      maskChildIDs: [],
      key: node.key,
      role: node.role,
      label: node.label,
      layoutRect: absRect,
      contentInsetOrigin: contentInset,
      visual: media.strippedVisual,
      resolvedImage: media.resolvedImage,
      sharedTextInstances: textInsts,
      textTransition: textTransition,
      textContentTransition: node.textContentTransition,
      canvasTextInstances: media.canvasTexts,
      canvasResolvedImages: media.canvasImages,
      clipShapeTextInstances: media.clipTexts,
      clipShapeResolvedImages: media.clipImages,
      scrollSpec: makeScrollSpec(for: node, rect: absRect),
      provenance: node.provenance
    )
    return (payload, textGen)
  }

  private func makeMotionTarget(
    for node: NodeDescriptor,
    rect: LayoutRect,
    effectiveOffset: SIMD2<Float>,
    textTransitionGen: UInt64
  ) -> SceneTargetNode {
    let visual = node.visual
    let safeOpacity = visual.opacity.isFinite ? min(max(visual.opacity, 0.0), 1.0) : 1.0
    let radii = visual.cornerRadii
    let fgColor: Color =
      node.textContentTransition == .interpolate ? (node.text?.1.color ?? .clear) : .clear
    return SceneTargetNode(
      id: node.id.motionID,
      rect: rect,
      opacity: Double(safeOpacity),
      scale: SIMD2(Double(visual.scale.x), Double(visual.scale.y)),
      rotation: Double(visual.rotationRadians),
      offset: SIMD2(Double(effectiveOffset.x), Double(effectiveOffset.y)),
      cornerRadii: SIMD4(Double(radii.x), Double(radii.y), Double(radii.z), Double(radii.w)),
      blur: Double(visual.layerBlurSigma),
      backdropBlur: Double(visual.backdropBlurSigma),
      fill: visual.background,
      borderColor: visual.borderColor,
      borderWidth: Double(visual.borderWidth),
      shadowColor: visual.shadowColor,
      shadowSigma: Double(visual.shadowSigma),
      shadowOffset: SIMD2(Double(visual.shadowOffset.x), Double(visual.shadowOffset.y)),
      foregroundColor: fgColor,
      contentTransitionGeneration: textTransitionGen,
      travelMode: node.travelMode,
      transition: node.transition ?? .identity,
      animation: node.motionSpec ?? .instant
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
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)? = nil,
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
        skipReusedPayloads: skipReusedPayloads, hitSubtreeRoots: &hitSubtreeRoots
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
        scale: scale, allowCache: allowCache, expandSkippedSubtree: expandSkippedSubtree,
        recordingRootIndex: &recordingRootIndex,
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
      skipReusedPayloads: skipReusedPayloads, expandSkippedSubtree: expandSkippedSubtree,
      recordingRootIndex: &recordingRootIndex,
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
    expandSkippedSubtree: ((NodeID, UInt64) -> NodeDescriptor?)?,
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
          expandSkippedSubtree: expandSkippedSubtree,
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
          expandSkippedSubtree: expandSkippedSubtree,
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
