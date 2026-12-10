import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  internal func emitNodeVisuals(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipState: NodeClipState,
    openedLayer: Bool,
    opacity: Float,
    context: EmitContext,
    deferFocusRing: Bool = false
  ) {
    let visual = payload.visual
    let clipPx = clipState.clipPx
    let selfFade: SIMD4<UInt32> = openedLayer ? .zero : clipState.clipFade
    emitNodeShadowIfNeeded(
      presented: presented, rectPx: rectPx, radiiPx: radiiPx,
      clipPx: clipPx, clipFade: selfFade, opacity: opacity
    )
    if visual.effectSpec?.phase != .backdrop && visual.effectSpec?.kind != .liquidGlass {
      emitNodeEffectIfNeeded(
        visual: visual, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity,
        context: context, beforeBackground: true
      )
    }
    let hasImage = payload.resolvedImage != nil
    let hasCanvas = !visual.canvasPrimitives.isEmpty
    let deferBorder = hasImage || hasCanvas
    emitNodeBackground(
      visual: visual, presented: presented, rectPx: rectPx, radiiPx: radiiPx,
      clipPx: clipPx, clipFade: selfFade, opacity: opacity, deferBorder: deferBorder
    )
    if let resolvedImage = payload.resolvedImage {
      emitNodeImage(
        resolvedImage, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity
      )
    }
    emitNodeCanvas(
      payload: payload, rect: rect, clipPx: clipState.contentClipPx,
      clipFade: clipState.contentFade, opacity: opacity
    )
    if visual.effectSpec?.phase != .backdrop && visual.effectSpec?.kind != .liquidGlass {
      emitNodeEffectIfNeeded(
        visual: visual, presented: presented, rect: rect, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity,
        context: context, beforeBackground: false
      )
    }
    if deferBorder {
      let borderWidthPx = max(Float(presented.borderWidth), 0) * scale
      let borderColor = presented.borderColor.scaledOpacity(by: opacity)
      if rectPx.z > 0 && rectPx.w > 0 && borderWidthPx > 0 && borderColor.alpha > 0 {
        emitBorderRect(
          rectPx: rectPx, radiiPx: radiiPx, borderColor: borderColor,
          borderWidthPx: borderWidthPx, clipPx: clipPx, clipFade: selfFade, opacity: opacity
        )
      }
    }
    emitNodeSelectionHighlights(
      visual: visual, payload: payload, rect: rect, rectPx: rectPx,
      clipPx: clipState.contentClipPx, clipFade: clipState.contentFade, opacity: opacity
    )
    emitNodeText(
      payload: payload, presented: presented, rect: rect, rectPx: rectPx,
      clipPx: clipState.contentClipPx, clipFade: clipState.contentFade, opacity: opacity
    )
    if !deferFocusRing {
      emitNodeFocusRingIfNeeded(
        visual: visual, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: selfFade, opacity: opacity
      )
    }
  }

  internal func emitNodeFocusRingIfNeeded(
    visual: NodeVisual,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard rectPx.z > 0 && rectPx.w > 0,
      visual.focusRingColor.alpha > 0,
      visual.focusRingWidth > 0
    else {
      return
    }
    let ringWidthPx = max(visual.focusRingWidth, 0) * scale
    let outsetPx = max(visual.focusRingOutset, 0) * scale
    let ringColor = visual.focusRingColor.scaledOpacity(by: opacity)
    guard ringWidthPx > 0 && ringColor.alpha > 0 else { return }
    let inflatedRect = SIMD4<Float>(
      rectPx.x - outsetPx,
      rectPx.y - outsetPx,
      rectPx.z + outsetPx * 2.0,
      rectPx.w + outsetPx * 2.0
    )
    let inflatedRadii = Self.inflateFocusRingRadii(radiiPx, by: outsetPx)
    emitBorderRect(
      rectPx: inflatedRect,
      radiiPx: inflatedRadii,
      borderColor: ringColor,
      borderWidthPx: ringWidthPx,
      clipPx: clipPx,
      clipFade: clipFade,
      opacity: opacity
    )
  }

  private static func inflateFocusRingRadii(
    _ radiiPx: SIMD4<Float>,
    by outsetPx: Float
  ) -> SIMD4<Float> {
    guard outsetPx > 0 else { return radiiPx }
    return SIMD4<Float>(
      inflateFocusRingRadius(radiiPx.x, by: outsetPx),
      inflateFocusRingRadius(radiiPx.y, by: outsetPx),
      inflateFocusRingRadius(radiiPx.z, by: outsetPx),
      inflateFocusRingRadius(radiiPx.w, by: outsetPx)
    )
  }

  private static func inflateFocusRingRadius(_ radius: Float, by outsetPx: Float) -> Float {
    guard radius.isFinite else { return outsetPx }
    if radius < 0 {
      return -((-radius) + outsetPx)
    }
    return radius + outsetPx
  }

  private func emitNodeSelectionHighlights(
    visual: NodeVisual,
    payload: PresentedNodePayload,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard !visual.selectionHighlightRects.isEmpty && visual.selectionHighlightColor.alpha > 0,
      rectPx.z > 0 && rectPx.w > 0
    else {
      return
    }
    let fill = visual.selectionHighlightColor.scaledOpacity(by: opacity).simd
    let originX = rect.x + payload.contentInsetOrigin.x
    let originY = rect.y + payload.contentInsetOrigin.y
    for sel in visual.selectionHighlightRects {
      guard sel.width.isFinite && sel.height.isFinite && sel.width > 0 && sel.height > 0,
        sel.x.isFinite && sel.y.isFinite
      else {
        continue
      }
      let selPx = SIMD4<Float>(
        (originX + sel.x) * scale,
        (originY + sel.y) * scale,
        sel.width * scale,
        sel.height * scale
      )
      instanceBuffer.append(
        GPUInstance(
          rect: selPx,
          radii: .zero,
          fill: fill,
          border: .zero,
          params: SIMD4(0, PrimitiveKind.rect.shaderValue, 0.5, 1.0),
          uv: .zero,
          clip: clipPx,
          fade: clipFade
        )
      )
    }
  }

  private func emitNodeShadowIfNeeded(
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    let shadowColor = presented.shadowColor
    let shadowSigma = Float(max(presented.shadowSigma, 0.0))
    let shadowOffset = SIMD2<Float>(
      presented.shadowOffset.x.isFinite ? Float(presented.shadowOffset.x) : 0.0,
      presented.shadowOffset.y.isFinite ? Float(presented.shadowOffset.y) : 0.0
    )
    guard rectPx.z > 0 && rectPx.w > 0 && shadowColor.alpha > 0,
      shadowSigma > 0 || shadowOffset != .zero
    else {
      return
    }
    let shadowRect = SIMD4<Float>(
      rectPx.x + shadowOffset.x * scale,
      rectPx.y + shadowOffset.y * scale,
      rectPx.z,
      rectPx.w
    )
    let sigma = max(shadowSigma * scale, 0.01)
    instanceBuffer.append(
      GPUInstance(
        rect: shadowRect,
        radii: radiiPx,
        fill: shadowColor.scaledOpacity(by: opacity).simd,
        border: .zero,
        params: SIMD4(0, PrimitiveKind.shadow.shaderValue, sigma, 1.0),
        uv: .zero,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  internal func resolvedRadiiPx(visual: NodeVisual, presented: PresentedNode) -> SIMD4<Float> {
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

  internal func scaledRect(_ rect: LayoutRect) -> SIMD4<Float> {
    SIMD4(rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale)
  }

  internal func scaledClip(_ clip: LayoutRect) -> SIMD4<Float> {
    if clip == Self.unclippedLayoutRect {
      return GPUInstance.noClip
    }
    return SIMD4(
      clip.x * scale,
      clip.y * scale,
      (clip.x + clip.width) * scale,
      (clip.y + clip.height) * scale
    )
  }
}
