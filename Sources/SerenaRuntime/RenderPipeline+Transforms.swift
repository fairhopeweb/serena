import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRender

internal struct DeferredAncestorTransform {
  let rect: LayoutRect
  let scale: SIMD2<Float>
  let scalePivotPt: SIMD2<Float>
  let rotation: Float
  let rotationPivotPt: SIMD2<Float>
}

internal struct DeferredScreenTravelEntry {
  let nodeID: NodeID
  let inheritedOffset: SIMD2<Float>
  let ancestorExitDelta: SIMD2<Float>
  let inheritedOpacity: Float
  let inEnteringSubtree: Bool
  let inExitingSubtree: Bool
  let allowsHitTesting: Bool
  let transform: HitTransform
  let ancestorVisualTransforms: [DeferredAncestorTransform]
}

internal struct EncodeState {
  let exitingByParent: [NodeID: [NodeID]]
  let recordTrace: Bool
  var activePath: Set<NodeID> = []
  var scrollOrigins: [(id: NodeID, originY: Float)] = []
  var deferredScreenTravel: [DeferredScreenTravelEntry] = []
  var hits: [HitEntry]
  var traceNodes: [PresentedNode]
  var nextLayerScopeID: UInt64 = 0
}

internal struct NodeTransformInfo {
  let scale: SIMD2<Float>
  let scalePivotPt: SIMD2<Float>
  let rotation: Float
  let rotationPivotPt: SIMD2<Float>
  let hasTransform: Bool
  let isDegenerate: Bool
  let worldTransform: HitTransform
  let ancestorClips: [HitClip]
}

internal struct EmitFrame {
  let payload: PresentedNodePayload
  let rect: LayoutRect
  let parentContext: EmitContext
  let childContext: EmitContext
  let transformInfo: NodeTransformInfo
  let ownOffset: SIMD2<Float>
  let clipState: NodeClipState
  let drawOpacity: Float
  let canPaint: Bool
  let isNodeExiting: Bool
  let openedLayer: Bool
  let pushedScrollOrigin: Bool
  let depth: Int
  var childIDs: [NodeID]
  var nextChildIndex: Int = 0
  var maskStage: UInt8 = 0
  var maskContext: EmitContext?
  var nextMaskIndex: Int = 0
  var openedMaskLayer: Bool = false
}

extension RenderPipeline {
  internal func resolveNodeTransform(
    visual: NodeVisual,
    presented: PresentedNode,
    rect: LayoutRect,
    context: EmitContext
  ) -> NodeTransformInfo {
    let liveScale = visual.liveScale?.value ?? SIMD2(1.0, 1.0)
    let lsx = liveScale.x.isFinite ? liveScale.x : 1.0
    let lsy = liveScale.y.isFinite ? liveScale.y : 1.0
    let sx = Float(presented.scale.x) * lsx
    let sy = Float(presented.scale.y) * lsy
    let scale = SIMD2<Float>(sx.isFinite ? sx : 1.0, sy.isFinite ? sy : 1.0)
    let isDegenerate = abs(scale.x) <= 1e-5 || abs(scale.y) <= 1e-5
    let liveRot = visual.liveRotation?.value ?? 0.0
    let rawRot = Float(presented.rotation) + (liveRot.isFinite ? liveRot : 0.0)
    let rotation: Float = (rawRot.isFinite && rawRot != 0.0) ? rawRot : 0.0
    let anchor: SIMD2<Float> =
      presented.hasTransitionScaleAnchor
      ? SIMD2(
        Float(presented.transitionScaleAnchor.x),
        Float(presented.transitionScaleAnchor.y)
      )
      : visual.scaleAnchor
    let scalePivotPt = SIMD2<Float>(
      rect.x + anchor.x * rect.width,
      rect.y + anchor.y * rect.height
    )
    let rotationPivotPt = SIMD2<Float>(
      rect.x + visual.rotationAnchor.x * rect.width,
      rect.y + visual.rotationAnchor.y * rect.height
    )
    let localTransform = HitTransform.nodeTransform(
      scale: scale, scalePivot: scalePivotPt,
      rotation: rotation, rotationPivot: rotationPivotPt
    )
    let hasTransform = !localTransform.isIdentity
    let worldTransform = context.transform.concatenating(localTransform)
    let ancestorClips: [HitClip] =
      hasTransform
      ? (context.ancestorClips + [HitClip(rect: context.clipPt, transform: context.transform)])
      : context.ancestorClips
    return NodeTransformInfo(
      scale: scale,
      scalePivotPt: scalePivotPt,
      rotation: rotation,
      rotationPivotPt: rotationPivotPt,
      hasTransform: hasTransform,
      isDegenerate: isDegenerate,
      worldTransform: worldTransform,
      ancestorClips: ancestorClips
    )
  }

  internal func beginLayerIfNeeded(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    hasChildren: Bool,
    needsClipLayer: Bool,
    transformInfo: NodeTransformInfo,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) -> Bool {
    let visual = payload.visual
    let effectiveBlur: Float =
      if let liveBlur = visual.liveBlur?.value {
        liveBlur.isFinite ? max(liveBlur, 0.0) : 0.0
      } else {
        max(Float(presented.blur), 0.0)
      }
    let hasMask = !visual.clipShapePrimitives.isEmpty || !payload.maskChildIDs.isEmpty
    let needsGroupOpacityLayer =
      opacity < 0.999
      && (hasChildren
        || Self.hasMultipleSelfVisualLayers(payload: payload, presented: presented))
    let needsLayer =
      visual.layerIsolation || effectiveBlur > 0.05 || transformInfo.hasTransform || hasMask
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
        rotation: transformInfo.rotation,
        pivot: transformInfo.rotationPivotPt * scale,
        scale: transformInfo.scale,
        scalePivot: transformInfo.scalePivotPt * scale,
        clip: clipPx,
        fade: clipFade
      )
    )
    return true
  }

  internal func resolvedEmitChildIDs(
    for payload: PresentedNodePayload,
    state: EncodeState
  ) -> [NodeID] {
    let exitingChildren = state.exitingByParent[payload.nodeID]
    if let ordered = orderedChildIDs(for: payload, exitingChildren: exitingChildren) {
      return ordered
    }
    guard let exitingChildren, !exitingChildren.isEmpty else {
      return payload.childIDs
    }
    return payload.childIDs + exitingChildren
  }

  internal func transitionEmitFrameToMaskStage(
    _ frame: inout EmitFrame,
    state: inout EncodeState
  ) {
    if frame.pushedScrollOrigin {
      state.scrollOrigins.removeLast()
      if frame.canPaint {
        emitOverlayScrollBarsIfNeeded(
          nodeID: frame.payload.nodeID, payload: frame.payload, rect: frame.rect,
          clipState: frame.clipState, opacity: frame.drawOpacity
        )
      }
    }
    frame.maskStage = 1
    guard frame.canPaint else {
      frame.nextMaskIndex = frame.payload.maskChildIDs.count
      return
    }
    let rectPx = scaledRect(frame.rect)
    if !frame.payload.visual.clipShapePrimitives.isEmpty {
      instanceBuffer.append(
        GPUInstance.layerBegin(
          rect: rectPx, opacity: 1.0, isDstIn: true, clip: GPUInstance.noClip
        )
      )
      emitCanvasPrimitives(
        frame.payload.visual.clipShapePrimitives,
        textInstances: frame.payload.clipShapeTextInstances,
        resolvedImages: frame.payload.clipShapeResolvedImages,
        rect: frame.rect, clipPx: GPUInstance.noClip, clipFade: .zero, opacity: 1.0
      )
      instanceBuffer.append(GPUInstance.layerEnd())
    }
    guard !frame.payload.maskChildIDs.isEmpty else { return }
    instanceBuffer.append(
      GPUInstance.layerBegin(
        rect: rectPx, opacity: 1.0, isDstIn: true, clip: GPUInstance.noClip
      )
    )
    frame.openedMaskLayer = true
    let rawOffset = frame.parentContext.inheritedOffset + frame.ownOffset
    let maskOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0.0,
      rawOffset.y.isFinite ? rawOffset.y : 0.0
    )
    frame.maskContext = EmitContext(
      inheritedOffset: maskOffset,
      ancestorExitDelta: frame.parentContext.ancestorExitDelta,
      clipPt: Self.unclippedLayoutRect,
      clipFade: .none,
      inheritedOpacity: 1.0,
      inExitingSubtree: frame.isNodeExiting,
      allowsHitTesting: false,
      isVisuallyHidden: false,
      transform: frame.transformInfo.worldTransform,
      ancestorClips: frame.transformInfo.ancestorClips
    )
  }

  internal func finishEmitFrame(_ frame: EmitFrame, state: inout EncodeState) {
    if frame.openedMaskLayer {
      instanceBuffer.append(GPUInstance.layerEnd())
    }
    if frame.openedLayer {
      instanceBuffer.append(GPUInstance.layerEnd())
    }
    state.activePath.remove(frame.payload.nodeID)
  }

  internal func recordHit(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    clipPt: LayoutRect,
    transform: HitTransform,
    ancestorClips: [HitClip],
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
        provenance: payload.provenance,
        transform: transform,
        ancestorClips: ancestorClips
      )
    )
  }
}
