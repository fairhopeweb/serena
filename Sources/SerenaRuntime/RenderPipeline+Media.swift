import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender

internal struct ClipFadeContext {
  /// Fade widths `[left, top, right, bottom]` in device pixels.
  var widthsPx: SIMD4<Float>
  /// Origin edges `[left, top, right, bottom]` in device pixels where each edge's fade starts.
  var originsPx: SIMD4<Float>
  /// Clip corner radii `[tl, tr, br, bl]` in device pixels (negative selects squircle).
  var radiiPx: SIMD4<Float>

  static let none = Self(widthsPx: .zero, originsPx: .zero, radiiPx: .zero)

  var isEmpty: Bool {
    widthsPx == .zero && radiiPx == .zero
  }

  func packed(for clipPx: SIMD4<Float>) -> SIMD4<UInt32> {
    guard !isEmpty else {
      return .zero
    }
    return UberSDF.packFade(
      widths: widthsPx,
      origins: originsPx,
      clip: clipPx,
      clipRadii: radiiPx
    )
  }
}

internal struct NodeClipState {
  let clipPx: SIMD4<Float>
  let clipFade: SIMD4<UInt32>
  let childClipPt: LayoutRect
  let contentClipPx: SIMD4<Float>
  let childClipFade: ClipFadeContext
  let contentFade: SIMD4<UInt32>

  static func hitOnly(childClipPt: LayoutRect) -> Self {
    Self(
      clipPx: .zero,
      clipFade: .zero,
      childClipPt: childClipPt,
      contentClipPx: .zero,
      childClipFade: .none,
      contentFade: .zero
    )
  }
}

internal struct EmitContext {
  var inheritedOffset: SIMD2<Float>
  var ancestorExitDelta: SIMD2<Float>
  var clipPt: LayoutRect
  var clipFade: ClipFadeContext
  var inheritedOpacity: Float
  var inExitingSubtree: Bool
  var allowsHitTesting: Bool
  var isVisuallyHidden: Bool
}

extension RenderPipeline {
  internal func syncImagePages(_ imagePages: [RGBA8Framebuffer]?) {
    guard let imagePages else {
      return
    }
    if imagePages.count < backend.imageCount {
      backend.truncateImages(to: imagePages.count)
    }
    for idx in 0..<imagePages.count {
      let page = imagePages[idx]
      if idx < backend.imageCount {
        backend.replaceImage(at: idx, page)
      } else {
        _ = backend.registerImage(page)
      }
    }
  }

  internal func resolveNodeClipState(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    openedLayer: Bool,
    context: EmitContext
  ) -> NodeClipState {
    let clipPx = scaledClip(context.clipPt)
    let clipFade = context.clipFade.packed(for: clipPx)
    let clipsChildren = payload.visual.clipToBounds || payload.scrollSpec != nil
    let childClipPt =
      clipsChildren ? AppSession.intersectRect(context.clipPt, rect) : context.clipPt
    let contentClipPx = scaledClip(childClipPt)
    let childClipFade = resolveChildClipFade(
      visual: payload.visual,
      clipsChildren: clipsChildren,
      openedLayer: openedLayer,
      parentClipPx: clipPx,
      parentClipFade: context.clipFade,
      nodeRectPx: rectPx,
      nodeRadiiPx: radiiPx,
      childClipPx: contentClipPx
    )
    return NodeClipState(
      clipPx: clipPx,
      clipFade: clipFade,
      childClipPt: childClipPt,
      contentClipPx: contentClipPx,
      childClipFade: childClipFade,
      contentFade: childClipFade.packed(for: contentClipPx)
    )
  }

  internal func needsNestedClipLayer(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    parentClipPx: SIMD4<Float>,
    context: EmitContext
  ) -> Bool {
    let clipsChildren = payload.visual.clipToBounds || payload.scrollSpec != nil
    guard clipsChildren && !context.clipFade.isEmpty else {
      return false
    }
    let childClipPx = scaledClip(AppSession.intersectRect(context.clipPt, rect))
    let outer = context.clipFade
    let eps: Float = 1e-3

    if outer.radiiPx != .zero {
      let sameBounds =
        abs(childClipPx.x - parentClipPx.x) <= eps
        && abs(childClipPx.y - parentClipPx.y) <= eps
        && abs(childClipPx.z - parentClipPx.z) <= eps
        && abs(childClipPx.w - parentClipPx.w) <= eps
      if radiiPx != .zero || !sameBounds {
        return true
      }
    }

    let nodeEdgesPx = SIMD4<Float>(
      rectPx.x,
      rectPx.y,
      rectPx.x + rectPx.z,
      rectPx.y + rectPx.w
    )
    let ownWidthsPx = sanitizedFadeWidthsPx(payload.visual.clipFade)
    for edge in 0..<4 {
      let outerReach = Self.remainingFadeReach(
        edge: edge,
        width: outer.widthsPx[edge],
        origin: outer.originsPx[edge],
        clip: childClipPx
      )
      let innerReach = Self.remainingFadeReach(
        edge: edge,
        width: ownWidthsPx[edge],
        origin: nodeEdgesPx[edge],
        clip: childClipPx
      )
      if outerReach > 0.0 && innerReach > 0.0 {
        return true
      }
    }
    return false
  }

  internal func resolveChildClipFade(
    visual: NodeVisual,
    clipsChildren: Bool,
    openedLayer: Bool,
    parentClipPx: SIMD4<Float>,
    parentClipFade: ClipFadeContext,
    nodeRectPx: SIMD4<Float>,
    nodeRadiiPx: SIMD4<Float>,
    childClipPx: SIMD4<Float>
  ) -> ClipFadeContext {
    let baseFade = openedLayer ? ClipFadeContext.none : parentClipFade
    guard clipsChildren else {
      return baseFade
    }
    let nodeEdgesPx = SIMD4<Float>(
      nodeRectPx.x,
      nodeRectPx.y,
      nodeRectPx.x + nodeRectPx.z,
      nodeRectPx.y + nodeRectPx.w
    )
    let ownWidthsPx = sanitizedFadeWidthsPx(visual.clipFade)
    var widths = SIMD4<Float>.zero
    var origins = SIMD4<Float>.zero
    for edge in 0..<4 {
      let outerReach = Self.remainingFadeReach(
        edge: edge,
        width: baseFade.widthsPx[edge],
        origin: baseFade.originsPx[edge],
        clip: childClipPx
      )
      let innerReach = Self.remainingFadeReach(
        edge: edge,
        width: ownWidthsPx[edge],
        origin: nodeEdgesPx[edge],
        clip: childClipPx
      )
      if innerReach > outerReach && innerReach > 0.0 {
        widths[edge] = ownWidthsPx[edge]
        origins[edge] = nodeEdgesPx[edge]
      } else if outerReach > 0.0 {
        widths[edge] = baseFade.widthsPx[edge]
        origins[edge] = baseFade.originsPx[edge]
      }
    }

    let maskedNodeRadii =
      nodeRadiiPx == .zero
      ? .zero
      : Self.maskCornerRadii(nodeRadiiPx, clipped: childClipPx, source: nodeEdgesPx)
    let maskedBaseRadii =
      baseFade.radiiPx == .zero
      ? .zero
      : Self.maskCornerRadii(baseFade.radiiPx, clipped: childClipPx, source: parentClipPx)
    var nextRadii = SIMD4<Float>.zero
    for corner in 0..<4 {
      let innerR = maskedNodeRadii[corner]
      let outerR = maskedBaseRadii[corner]
      nextRadii[corner] = abs(innerR) >= abs(outerR) ? innerR : outerR
    }
    return ClipFadeContext(widthsPx: widths, originsPx: origins, radiiPx: nextRadii)
  }

  private func sanitizedFadeWidthsPx(_ clipFade: SIMD4<Float>) -> SIMD4<Float> {
    // NodeVisual.clipFade is [top, right, bottom, left]; GPUInstance.fade is [left, top, right, bottom].
    SIMD4<Float>(
      AppSession.finiteNonNegative(clipFade.w) * scale,
      AppSession.finiteNonNegative(clipFade.x) * scale,
      AppSession.finiteNonNegative(clipFade.y) * scale,
      AppSession.finiteNonNegative(clipFade.z) * scale
    )
  }

  private static func remainingFadeReach(
    edge: Int,
    width: Float,
    origin: Float,
    clip: SIMD4<Float>
  ) -> Float {
    guard width.isFinite && width > 0.0 && origin.isFinite && clip[edge].isFinite else {
      return 0.0
    }
    let consumed = edge < 2 ? (clip[edge] - origin) : (origin - clip[edge])
    guard consumed.isFinite else {
      return 0.0
    }
    return max(width - max(consumed, 0.0), 0.0)
  }

  internal func emitNodeImage(
    _ image: ResolvedNodeImage,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    guard let geom = Self.resolveImageGeometry(image: image, rectPx: rectPx) else {
      return
    }
    instanceBuffer.append(
      GPUInstance.image(
        rect: geom.rect,
        uv: geom.uv,
        pageIndex: image.pageIndex,
        radii: radiiPx,
        opacity: opacity,
        tint: image.tint,
        nearest: image.nearest,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  private static func maskCornerRadii(
    _ radiiPx: SIMD4<Float>,
    clipped: SIMD4<Float>,
    source: SIMD4<Float>
  ) -> SIMD4<Float> {
    let eps: Float = 1e-3
    let keepL = abs(clipped.x - source.x) <= eps
    let keepT = abs(clipped.y - source.y) <= eps
    let keepR = abs(clipped.z - source.z) <= eps
    let keepB = abs(clipped.w - source.w) <= eps
    return SIMD4<Float>(
      (keepL && keepT) ? radiiPx.x : 0.0,
      (keepR && keepT) ? radiiPx.y : 0.0,
      (keepR && keepB) ? radiiPx.z : 0.0,
      (keepL && keepB) ? radiiPx.w : 0.0
    )
  }

  private static func resolveImageGeometry(
    image: ResolvedNodeImage,
    rectPx: SIMD4<Float>
  ) -> (rect: SIMD4<Float>, uv: SIMD4<Float>)? {
    let imgW = image.imageWidth
    let imgH = image.imageHeight
    guard imgW > 0 && imgH > 0,
      rectPx.x.isFinite && rectPx.y.isFinite && rectPx.z.isFinite && rectPx.w.isFinite,
      rectPx.z > 0.0 && rectPx.w > 0.0
    else {
      return nil
    }
    let originX = max(image.atlasOriginX, 0)
    let originY = max(image.atlasOriginY, 0)
    let fullUV = SIMD4<Float>(Float(originX), Float(originY), Float(imgW), Float(imgH))

    switch image.contentMode {
    case .stretch:
      return (rectPx, fullUV)

    case .fit:
      let imgAspect = Double(imgW) / Double(imgH)
      let boxAspect = Double(rectPx.z) / Double(rectPx.w)
      let fitW: Float
      let fitH: Float
      if imgAspect > boxAspect {
        fitW = rectPx.z
        fitH = Float(Double(rectPx.z) / imgAspect)
      } else {
        fitH = rectPx.w
        fitW = Float(Double(rectPx.w) * imgAspect)
      }
      guard fitW.isFinite && fitH.isFinite && fitW > 0.0 && fitH > 0.0 else {
        return nil
      }
      let drawRect = SIMD4<Float>(
        rectPx.x + (rectPx.z - fitW) * 0.5,
        rectPx.y + (rectPx.w - fitH) * 0.5,
        fitW,
        fitH
      )
      return (drawRect, fullUV)

    case .fill:
      let imgAspect = Double(imgW) / Double(imgH)
      let boxAspect = Double(rectPx.z) / Double(rectPx.w)
      var cropX = originX
      var cropY = originY
      var cropW = imgW
      var cropH = imgH
      if imgAspect > boxAspect {
        let clampedW = min(max((Double(imgH) * boxAspect).rounded(), 1.0), Double(imgW))
        cropW = Int(clampedW)
        cropX = originX + (imgW - cropW) / 2
      } else if imgAspect < boxAspect {
        let clampedH = min(max((Double(imgW) / boxAspect).rounded(), 1.0), Double(imgH))
        cropH = Int(clampedH)
        cropY = originY + (imgH - cropH) / 2
      }
      let cropUV = SIMD4<Float>(Float(cropX), Float(cropY), Float(cropW), Float(cropH))
      return (rectPx, cropUV)
    }
  }
}

extension RenderPipeline {
  internal func emitNodeBackground(
    visual: NodeVisual,
    presented: PresentedNode,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    deferBorder: Bool
  ) {
    guard rectPx.z > 0 && rectPx.w > 0 else {
      return
    }
    let borderWidthPx = deferBorder ? 0.0 : (max(visual.borderWidth, 0) * scale)
    let borderColor = deferBorder ? Color.clear : visual.borderColor.scaledOpacity(by: opacity)

    if let gradient = visual.gradient {
      emitGradient(
        gradient,
        rectPx: rectPx,
        radiiPx: radiiPx,
        clipPx: clipPx,
        clipFade: clipFade,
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
          fade: clipFade
        )
      )
    }
  }

  internal func emitGradient(
    _ gradient: NodeGradient,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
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
          fade: clipFade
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
          fade: clipFade
        )
      )
    }
    if borderWidthPx > 0 && borderColor.alpha > 0 {
      emitBorderRect(
        rectPx: rectPx,
        radiiPx: radiiPx,
        borderColor: borderColor,
        borderWidthPx: borderWidthPx,
        clipPx: clipPx,
        clipFade: clipFade,
        opacity: opacity
      )
    }
  }

  internal func emitBorderRect(
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    borderColor: Color,
    borderWidthPx: Float,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float
  ) {
    instanceBuffer.append(
      GPUInstance(
        rect: rectPx,
        radii: radiiPx,
        fill: .zero,
        border: borderColor.simd,
        params: SIMD4(borderWidthPx, PrimitiveKind.rect.shaderValue, 0.5, opacity),
        uv: .zero,
        clip: clipPx,
        fade: clipFade
      )
    )
  }

  internal func emitNodeText(
    payload: PresentedNodePayload,
    rect: LayoutRect,
    rectPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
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
      inst.fade = clipFade
      instanceBuffer.append(inst)
    }
  }
}
