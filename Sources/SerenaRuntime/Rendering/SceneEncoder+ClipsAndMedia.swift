import SerenaCore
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
  let scale: Float
  let timestamp: Double
  let reducedMotion: Bool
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
  var layerIndex: Int = 0
  let pushedScrollOrigin: Bool
  let depth: Int
  var childIDs: [NodeID]
  var nextChildIndex: Int = 0
  var maskStage: UInt8 = 0
  var maskContext: EmitContext?
  var nextMaskIndex: Int = 0
  var openedMaskLayer: Bool = false
}

extension SceneEncoder {
  internal static func emitBorderRect(
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    borderColor: Color,
    borderWidthPx: Float,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    instances.append(
      GPUInstance(
        rect: rectPx, radii: radiiPx, fill: .zero, border: borderColor.simd,
        params: SIMD4(borderWidthPx, PrimitiveKind.rect.shaderValue, 0.5, opacity),
        uv: .zero, clip: clipPx, fade: clipFade
      )
    )
  }

  internal func resolveSubtreeRect(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    context: EmitContext,
    ownOffset: SIMD2<Float>,
    scrollOrigins: [(id: NodeID, originY: Float)],
    scroll: ScrollCoordinator,
    sceneTree: RetainedSceneTree
  ) -> (rect: LayoutRect, stickyDeltaY: Float) {
    let baseOffset =
      fromMotionScene
      ? context.inheritedOffset : (context.inheritedOffset + context.ancestorExitDelta)
    var rect = presented.rect
    let nextX = rect.x + baseOffset.x + ownOffset.x
    let nextY = rect.y + baseOffset.y + ownOffset.y
    rect.x = nextX.isFinite ? nextX : rect.x
    rect.y = nextY.isFinite ? nextY : rect.y
    let stickyDeltaY = scroll.resolveStickyDeltaY(
      for: payload, rect: rect, scrollOrigins: scrollOrigins, sceneTree: sceneTree
    )
    rect.y += stickyDeltaY
    return (rect, stickyDeltaY)
  }

  internal static func resolvedOwnOffset(
    visual: NodeVisual,
    presented: PresentedNode
  ) -> SIMD2<Float> {
    let ax = presented.offset.x.isFinite ? Float(presented.offset.x) : 0.0
    let ay = presented.offset.y.isFinite ? Float(presented.offset.y) : 0.0
    let live = visual.liveOffset?.value ?? .zero
    let ox = ax + (live.x.isFinite ? live.x : 0.0)
    let oy = ay + (live.y.isFinite ? live.y : 0.0)
    return SIMD2(ox.isFinite ? ox : 0.0, oy.isFinite ? oy : 0.0)
  }

  internal static func combinedOpacity(
    for visual: NodeVisual,
    presented: PresentedNode,
    inherited: Float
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

  internal static func resolveNodeTransform(
    visual: NodeVisual,
    presented: PresentedNode,
    rect: LayoutRect,
    context: EmitContext
  ) -> NodeTransformInfo {
    let liveScale = visual.liveScale?.value ?? SIMD2(1.0, 1.0)
    let sx = Float(presented.scale.x) * (liveScale.x.isFinite ? liveScale.x : 1.0)
    let sy = Float(presented.scale.y) * (liveScale.y.isFinite ? liveScale.y : 1.0)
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
      rect.x + anchor.x * rect.width, rect.y + anchor.y * rect.height
    )
    let rotationPivotPt = SIMD2<Float>(
      rect.x + visual.rotationAnchor.x * rect.width,
      rect.y + visual.rotationAnchor.y * rect.height
    )
    let localTransform = HitTransform.nodeTransform(
      scale: scale, scalePivot: scalePivotPt, rotation: rotation, rotationPivot: rotationPivotPt
    )
    let hasTransform = !localTransform.isIdentity
    let worldTransform = context.transform.concatenating(localTransform)
    let ancestorClips: [HitClip] =
      hasTransform
      ? (context.ancestorClips + [HitClip(rect: context.clipPt, transform: context.transform)])
      : context.ancestorClips
    return NodeTransformInfo(
      scale: scale, scalePivotPt: scalePivotPt, rotation: rotation,
      rotationPivotPt: rotationPivotPt, hasTransform: hasTransform, isDegenerate: isDegenerate,
      worldTransform: worldTransform, ancestorClips: ancestorClips
    )
  }

  internal static func makeChildContext(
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
    allowsHitTesting: Bool,
    scroll: ScrollCoordinator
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
    let scrollOffset = scroll.childScrollOffset(for: payload.nodeID)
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

  internal static func resolvedRadiiPx(
    visual: NodeVisual,
    presented: PresentedNode,
    scale: Float
  ) -> SIMD4<Float> {
    if let liveRadii = visual.liveCornerRadii?.value {
      return SIMD4<Float>(
        liveRadii.x.isFinite ? liveRadii.x * scale : 0.0,
        liveRadii.y.isFinite ? liveRadii.y * scale : 0.0,
        liveRadii.z.isFinite ? liveRadii.z * scale : 0.0,
        liveRadii.w.isFinite ? liveRadii.w * scale : 0.0
      )
    }
    let r = presented.cornerRadii
    return SIMD4<Float>(
      r.x.isFinite ? Float(r.x) * scale : 0.0,
      r.y.isFinite ? Float(r.y) * scale : 0.0,
      r.z.isFinite ? Float(r.z) * scale : 0.0,
      r.w.isFinite ? Float(r.w) * scale : 0.0
    )
  }

  internal static func inflateFocusRingRadii(
    _ radiiPx: SIMD4<Float>,
    by outsetPx: Float
  ) -> SIMD4<Float> {
    guard outsetPx > 0 else { return radiiPx }
    func inflate(_ r: Float) -> Float {
      guard r.isFinite else { return outsetPx }
      return r < 0 ? -((-r) + outsetPx) : (r + outsetPx)
    }
    return SIMD4(inflate(radiiPx.x), inflate(radiiPx.y), inflate(radiiPx.z), inflate(radiiPx.w))
  }

  internal static func intersectPixelClip(
    _ clipPx: SIMD4<Float>,
    withRectPx rectPx: SIMD4<Float>
  ) -> SIMD4<Float> {
    let rx0 = rectPx.x
    let ry0 = rectPx.y
    let rx1 = rectPx.x + rectPx.z
    let ry1 = rectPx.y + rectPx.w
    if clipPx == GPUInstance.noClip { return SIMD4(rx0, ry0, rx1, ry1) }
    let x0 = max(clipPx.x, rx0)
    let y0 = max(clipPx.y, ry0)
    return SIMD4(x0, y0, max(x0, min(clipPx.z, rx1)), max(y0, min(clipPx.w, ry1)))
  }

  internal static func recordHit(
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
        nodeID: payload.nodeID, key: payload.key, role: payload.role, label: payload.label,
        rect: rect, clipRect: clipPt, instanceRange: instanceRange,
        provenance: payload.provenance, transform: transform, ancestorClips: ancestorClips
      )
    )
  }
}
