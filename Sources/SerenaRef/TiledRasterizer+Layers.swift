public import SerenaRender

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

extension TiledRasterizer {
  @inline(__always)
  private static func emitPixel<Target: TileTarget>(
    x: Int, y: Int, color: SIMD4<Float>, tileRect: PixelRect,
    target: inout Target, stack: inout [LocalScratch]
  ) {
    if stack.isEmpty {
      target.blendPixel(x: x, y: y, source: color)
    } else {
      let topIdx = stack.count - 1
      stack[topIdx].buffer.blendOver(
        x: x - tileRect.x0, y: y - tileRect.y0, source: color, additive: stack[topIdx].additive
      )
      stack[topIdx].dirty = true
    }
  }

  @inline(__always)
  private static func emitPixelDstIn<Target: TileTarget>(
    x: Int, y: Int, alpha: Float, tileRect: PixelRect,
    target: inout Target, stack: inout [LocalScratch]
  ) {
    if stack.isEmpty {
      target.blendDstIn(x: x, y: y, alpha: alpha)
    } else {
      let topIdx = stack.count - 1
      stack[topIdx].buffer.blendDstIn(x: x - tileRect.x0, y: y - tileRect.y0, alpha: alpha)
    }
  }

  static func rasterizePrimitiveOp<Target: TileTarget>(
    inst: GPUInstance,
    kind: PrimitiveKind,
    clip: ClipEvaluator,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    globals: GlobalsUniform,
    resources: AtlasResources,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
        let color = UberSDF.evaluateUnclipped(
          instance: inst, kind: kind, at: p, globals: globals, resources: resources
        )
        if color == .zero { continue }
        let a = clip.alpha(at: p)
        if a > 0.0 {
          emitPixel(
            x: x, y: y, color: color * a, tileRect: tileRect, target: &target, stack: &stack
          )
        }
      }
    }
  }

  static func rasterizeCompositeLayerOp<Target: TileTarget>(
    layer: PrerenderedLayer,
    clip: ClipEvaluator,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        let out = samplePrerenderedLayer(
          layer, clip: clip, at: SIMD2(Float(x) + 0.5 + origin.x, wy))
        if layer.isDstIn {
          emitPixelDstIn(
            x: x, y: y, alpha: out.w, tileRect: tileRect, target: &target, stack: &stack
          )
        } else if out != .zero {
          emitPixel(x: x, y: y, color: out, tileRect: tileRect, target: &target, stack: &stack)
        }
      }
    }
  }

  static func rasterizeBackdropOp<Target: TileTarget>(
    backdrop: PreparedBackdrop,
    clip: ClipEvaluator,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        let out = sampleBackdropComposite(
          backdrop, clip: clip, at: SIMD2(Float(x) + 0.5 + origin.x, wy))
        if out != .zero {
          emitPixel(x: x, y: y, color: out, tileRect: tileRect, target: &target, stack: &stack)
        }
      }
    }
  }

  static func rasterizeEffectOp<Target: TileTarget>(
    payload: GPUEffectPayload,
    backdrop: PreparedEffectBackdrop?,
    registry: EffectRegistry?,
    clip: ClipEvaluator,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
        let clipCov = clip.alpha(at: p)
        if clipCov <= 0.0 { continue }
        let out = EffectEvaluator.evaluate(
          payload: payload, at: p, backdrop: backdrop, registry: registry
        )
        if out != .zero {
          emitPixel(
            x: x, y: y, color: out * clipCov, tileRect: tileRect, target: &target, stack: &stack
          )
        }
      }
    }
  }

  static func closeNormalScratch<Target: TileTarget>(
    _ top: LocalScratch,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    opacity: Float,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        var src = top.buffer.pixel(x: x - tileRect.x0, y: y - tileRect.y0)
        if src == .zero { continue }
        if top.additive {
          src = src.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1.0))
        }
        let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
        let mask =
          opacity * top.clip.alpha(at: p) * UberSDF.holeAlpha(at: p, hole: top.begin.radii)
        if mask > 0.0 {
          emitPixel(
            x: x, y: y, color: src * mask, tileRect: tileRect, target: &target, stack: &stack
          )
        }
      }
    }
  }

  static func closeDstInScratch<Target: TileTarget>(
    _ top: LocalScratch,
    region: PixelRect,
    tileRect: PixelRect,
    origin: SIMD2<Float>,
    opacity: Float,
    target: inout Target,
    stack: inout [LocalScratch]
  ) {
    for y in region.y0..<region.y1 {
      let wy = Float(y) + 0.5 + origin.y
      for x in region.x0..<region.x1 {
        let alpha: Float
        if top.dirty && opacity > 0.0 {
          let rawA = UberSDF.clamp01(top.buffer.pixel(x: x - tileRect.x0, y: y - tileRect.y0).w)
          if rawA > 0.0 {
            let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
            alpha =
              rawA * opacity * top.clip.alpha(at: p)
              * UberSDF.holeAlpha(at: p, hole: top.begin.radii)
          } else {
            alpha = 0.0
          }
        } else {
          alpha = 0.0
        }
        emitPixelDstIn(
          x: x, y: y, alpha: alpha, tileRect: tileRect, target: &target, stack: &stack
        )
      }
    }
  }
}

extension TiledRasterizer {
  static func tileBounds(col: Int, row: Int, width: Int, height: Int) -> PixelRect {
    let x0 = col * tileWidth
    let y0 = row * tileHeight
    return PixelRect(
      x0: x0, y0: y0, x1: min(x0 + tileWidth, width), y1: min(y0 + tileHeight, height))
  }

  static func samplePrerenderedLayerRaw(
    _ layer: PrerenderedLayer,
    at p: SIMD2<Float>
  ) -> SIMD4<Float> {
    guard layer.buffer.width > 0 && layer.buffer.height > 0 else { return .zero }
    let angle = layer.begin.border.y.isFinite ? layer.begin.border.y : 0.0
    var p1 = p
    if angle != 0.0 {
      let pivot = SIMD2(layer.begin.border.z, layer.begin.border.w)
      let q = p - pivot
      let c = cosf(angle)
      let s = sinf(angle)
      p1 = SIMD2(pivot.x + c * q.x + s * q.y, pivot.y + c * q.y - s * q.x)
    }
    let rel = SIMD2(p1.x - layer.dstRect.x, p1.y - layer.dstRect.y)
    let clampUnit = layer.additive || layer.isDstIn
    if angle != 0.0 || layer.hasScale {
      let srcP: SIMD2<Float>
      if layer.hasScale {
        if layer.dstRect.z > 0.0 && layer.dstRect.w > 0.0 {
          let uNormX = rel.x / layer.dstRect.z
          let uNormY = rel.y / layer.dstRect.w
          let mappedX = layer.flipX ? (1.0 - uNormX) : uNormX
          let mappedY = layer.flipY ? (1.0 - uNormY) : uNormY
          srcP = SIMD2(
            mappedX * Float(layer.buffer.width),
            mappedY * Float(layer.buffer.height)
          )
        } else {
          srcP = SIMD2(-2.0, -2.0)
        }
      } else {
        srcP = rel
      }
      return layer.buffer.sampleBilinearPixel(
        x: srcP.x - 0.5,
        y: srcP.y - 0.5,
        clampToEdge: false,
        saturateUnit: clampUnit
      )
    }
    let lx = UberSDF.clampedInt(rel.x.rounded(.down), min: -1, max: layer.buffer.width)
    let ly = UberSDF.clampedInt(rel.y.rounded(.down), min: -1, max: layer.buffer.height)
    return layer.buffer.zeroExtendedPixel(x: lx, y: ly, saturateUnit: clampUnit)
  }

  static func samplePrerenderedLayer(
    _ layer: PrerenderedLayer,
    clip: ClipEvaluator,
    at p: SIMD2<Float>
  ) -> SIMD4<Float> {
    let sampled = samplePrerenderedLayerRaw(layer, at: p)
    if sampled == .zero { return .zero }
    let mask =
      UberSDF.clamp01(layer.begin.fill.w) * clip.alpha(at: p)
      * UberSDF.holeAlpha(at: p, hole: layer.begin.radii)
    return mask <= 0.0 ? .zero : (sampled * mask)
  }

  static func captureBackdrop(
    from framebuffer: RGBA8Framebuffer,
    instance: GPUInstance,
    srgbDecode: Bool
  ) -> PreparedBackdrop {
    let sigma = (instance.params.x.isFinite && instance.params.x > 0.0) ? instance.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let x0 = UberSDF.clampedInt(
      (instance.rect.x - reach).rounded(.down), min: 0, max: framebuffer.width)
    let y0 = UberSDF.clampedInt(
      (instance.rect.y - reach).rounded(.down), min: 0, max: framebuffer.height)
    let x1 = UberSDF.clampedInt(
      (instance.rect.x + instance.rect.z + reach).rounded(.up), min: x0, max: framebuffer.width
    )
    let y1 = UberSDF.clampedInt(
      (instance.rect.y + instance.rect.w + reach).rounded(.up), min: y0, max: framebuffer.height
    )
    let w = max(x1 - x0, 0)
    let h = max(y1 - y0, 0)
    var region = LinearFramebuffer(width: w, height: h)
    for y in 0..<h {
      for x in 0..<w {
        region.setPixel(
          x: x, y: y, framebuffer.linearPixel(x: x0 + x, y: y0 + y, srgbDecode: srgbDecode))
      }
    }
    let blurred = sigma > 0.05 ? region.dualFilterBlur(sigma: sigma) : region
    return PreparedBackdrop(
      origin: SIMD2(Float(x0), Float(y0)), buffer: blurred, instance: instance)
  }

  static func captureBackdropFromLinear(
    _ target: LinearFramebuffer,
    origin: SIMD2<Float>,
    instance: GPUInstance
  ) -> PreparedBackdrop {
    let sigma = (instance.params.x.isFinite && instance.params.x > 0.0) ? instance.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let x0 = UberSDF.clampedInt(
      (instance.rect.x - reach - origin.x).rounded(.down), min: 0, max: target.width)
    let y0 = UberSDF.clampedInt(
      (instance.rect.y - reach - origin.y).rounded(.down), min: 0, max: target.height)
    let x1 = UberSDF.clampedInt(
      (instance.rect.x + instance.rect.z + reach - origin.x).rounded(.up), min: x0,
      max: target.width
    )
    let y1 = UberSDF.clampedInt(
      (instance.rect.y + instance.rect.w + reach - origin.y).rounded(.up), min: y0,
      max: target.height
    )
    let w = max(x1 - x0, 0)
    let h = max(y1 - y0, 0)
    var region = LinearFramebuffer(width: w, height: h)
    for y in 0..<h {
      for x in 0..<w {
        region.setPixel(x: x, y: y, target.pixel(x: x0 + x, y: y0 + y))
      }
    }
    let blurred = sigma > 0.05 ? region.dualFilterBlur(sigma: sigma) : region
    return PreparedBackdrop(
      origin: SIMD2(origin.x + Float(x0), origin.y + Float(y0)), buffer: blurred, instance: instance
    )
  }

  static func sampleBackdropComposite(
    _ backdrop: PreparedBackdrop,
    clip: ClipEvaluator,
    at p: SIMD2<Float>
  ) -> SIMD4<Float> {
    let i = backdrop.instance
    guard i.rect.z > 0.0 && i.rect.w > 0.0 else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let local = SIMD2(p.x - i.rect.x - half.x, p.y - i.rect.y - half.y)
    let cov =
      UberSDF.clamp01(0.5 - UberSDF.sdRounded(point: local, half: half, radii: i.radii))
      * clip.alpha(at: p) * UberSDF.clamp01(i.fill.w)
    if cov <= 0.0 { return .zero }
    let sampled = backdrop.buffer.sampleBilinearPixel(
      x: p.x - backdrop.origin.x - 0.5, y: p.y - backdrop.origin.y - 0.5, clampToEdge: true
    )
    return sampled * cov
  }
  static func captureEffectBackdrop(
    from framebuffer: RGBA8Framebuffer,
    payload: GPUEffectPayload,
    srgbDecode: Bool
  ) -> PreparedEffectBackdrop {
    let cap = payload.backdropCaptureRegion(
      targetOrigin: .zero, targetWidth: framebuffer.width, targetHeight: framebuffer.height
    )
    var region = LinearFramebuffer(width: cap.width, height: cap.height)
    for y in 0..<cap.height {
      for x in 0..<cap.width {
        region.setPixel(
          x: x, y: y,
          framebuffer.linearPixel(x: cap.x0 + x, y: cap.y0 + y, srgbDecode: srgbDecode)
        )
      }
    }
    let blurred = cap.blurSigma > 0.05 ? region.dualFilterBlurCoarse(sigma: cap.blurSigma) : region
    return PreparedEffectBackdrop(
      origin: SIMD2(Float(cap.x0), Float(cap.y0)),
      size: SIMD2(Float(cap.width), Float(cap.height)),
      backdrop: region,
      blurred: blurred
    )
  }

  static func captureEffectBackdropFromLinear(
    _ target: LinearFramebuffer,
    origin: SIMD2<Float>,
    payload: GPUEffectPayload
  ) -> PreparedEffectBackdrop {
    let cap = payload.backdropCaptureRegion(
      targetOrigin: origin, targetWidth: target.width, targetHeight: target.height
    )
    var region = LinearFramebuffer(width: cap.width, height: cap.height)
    for y in 0..<cap.height {
      for x in 0..<cap.width {
        region.setPixel(x: x, y: y, target.pixel(x: cap.x0 + x, y: cap.y0 + y))
      }
    }
    let blurred = cap.blurSigma > 0.05 ? region.dualFilterBlurCoarse(sigma: cap.blurSigma) : region
    return PreparedEffectBackdrop(
      origin: SIMD2(origin.x + Float(cap.x0), origin.y + Float(cap.y0)),
      size: SIMD2(Float(cap.width), Float(cap.height)),
      backdrop: region,
      blurred: blurred
    )
  }
}

/// Pure-Swift CPU reference `RenderBackend` implementing Serena's 128-byte uber-quad ABI.
public struct SerenaRefBackend: RenderBackend, ~Copyable {
  public typealias BackendError = Never

  public var framebuffer: RGBA8Framebuffer
  public var clearColor: SIMD4<Float>
  public var atlasImages: [RGBA8Framebuffer]
  public var glyphPages: [GlyphPage]
  public var outlineStore: WindfoilOutlineStore?
  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  public var effectRegistry: EffectRegistry?

  public init(width: Int, height: Int, clearColor: SIMD4<Float> = .zero) {
    self.framebuffer = RGBA8Framebuffer(width: width, height: height)
    self.clearColor = clearColor
    self.atlasImages = []
    self.glyphPages = []
    self.outlineStore = nil
    self.outlineEvaluator = nil
    self.effectRegistry = nil
  }

  public var imageCount: Int { atlasImages.count }

  public mutating func registerImage(_ image: RGBA8Framebuffer) -> Int {
    let index = atlasImages.count
    atlasImages.append(image)
    return index
  }

  public mutating func replaceImage(at index: Int, _ image: RGBA8Framebuffer) {
    guard index >= 0 && index < atlasImages.count else {
      return
    }
    atlasImages[index] = image
  }

  public mutating func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < atlasImages.count {
      atlasImages.removeSubrange(clamped..<atlasImages.count)
    }
  }

  public var glyphPageCount: Int { glyphPages.count }

  public mutating func registerGlyphPage(_ page: GlyphPage) -> Int {
    let index = glyphPages.count
    glyphPages.append(page)
    return index
  }

  public mutating func replaceGlyphPage(at index: Int, _ page: GlyphPage) {
    guard index >= 0 && index < glyphPages.count else {
      return
    }
    glyphPages[index] = page
  }

  public mutating func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < glyphPages.count {
      glyphPages.removeSubrange(clamped..<glyphPages.count)
    }
  }

  public mutating func submit(globals: GlobalsUniform, instances: Span<GPUInstance>) throws(Never) {
    submit(globals: globals, instances: instances, effectPayloads: [])
  }

  public mutating func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) {
    var copied: [GPUInstance] = []
    copied.reserveCapacity(instances.count)
    for idx in 0..<instances.count {
      copied.append(instances[idx])
    }
    let resources = AtlasResources(
      images: atlasImages, glyphPages: glyphPages,
      outlineStore: outlineStore, outlineEvaluator: outlineEvaluator,
      effectPayloads: effectPayloads, effectRegistry: effectRegistry
    )
    TiledRasterizer.render(
      into: &framebuffer, clearColor: clearColor,
      globals: globals, instances: copied, resources: resources
    )
  }

  public mutating func submitParallel(
    globals: GlobalsUniform,
    instances: [GPUInstance],
    effectPayloads: [GPUEffectPayload] = []
  ) async {
    let resources = AtlasResources(
      images: atlasImages, glyphPages: glyphPages,
      outlineStore: outlineStore, outlineEvaluator: outlineEvaluator,
      effectPayloads: effectPayloads, effectRegistry: effectRegistry
    )
    framebuffer = await TiledRasterizer.renderParallel(
      width: framebuffer.width, height: framebuffer.height,
      clearColor: clearColor, globals: globals, instances: instances, resources: resources
    )
  }
}
