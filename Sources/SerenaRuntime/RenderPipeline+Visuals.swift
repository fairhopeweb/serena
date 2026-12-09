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
    opacity: Float
  ) {
    let visual = payload.visual
    let clipPx = clipState.clipPx
    let selfFade: SIMD4<UInt32> = openedLayer ? .zero : clipState.clipFade
    emitNodeShadowIfNeeded(
      visual: visual, rectPx: rectPx, radiiPx: radiiPx,
      clipPx: clipPx, clipFade: selfFade, opacity: opacity
    )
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
    if deferBorder {
      let borderWidthPx = max(visual.borderWidth, 0) * scale
      let borderColor = visual.borderColor.scaledOpacity(by: opacity)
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
      payload: payload, rect: rect, rectPx: rectPx,
      clipPx: clipState.contentClipPx, clipFade: clipState.contentFade, opacity: opacity
    )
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

  internal func resolvedRadiiPx(visual: NodeVisual, presented: PresentedNode) -> SIMD4<Float> {
    if visual.hasUniformCornerRadii {
      let magnitude = Float(max(presented.cornerRadius, 0.0)) * scale
      let signed = visual.cornerRadii.x < 0 ? -magnitude : magnitude
      return SIMD4(repeating: signed)
    }
    return visual.cornerRadii * scale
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
