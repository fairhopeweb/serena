internal import SerenaCore
internal import SerenaRender

/// 64-byte uniform struct matching `BackdropLevelUniform` in `MetalShaders.swift`.
internal struct MetalBackdropLevelUniform: BitwiseCopyable {
  var w: SIMD4<Float>
  var region: SIMD4<Float>
  var map: SIMD4<Float>
  var place: SIMD4<Float>
}

/// 2080-byte uniform struct matching `LayerBlurUniforms` in `MetalShaders.swift`.
internal struct MetalLayerBlurUniforms: BitwiseCopyable {
  var config: SIMD4<Float>
  var mapping: SIMD4<Float>
  var taps: InlineArray<128, SIMD4<Float>>
}

// MARK: - Layer Gaussian Blur & Backdrop Dual-Filter Blur

extension MetalRenderer {
  internal func encodeLayerGaussianBlur(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    width: Int,
    height: Int,
    sigma: Float
  ) throws(SerenaGPUError) {
    let (taps, tapCount) = Self.buildGaussianTaps(sigma: sigma)
    let scratch = try resources.makeScratchLinearTarget(width: width, height: height)

    let horizUniforms = MetalLayerBlurUniforms(
      config: SIMD4(Float(width), Float(height), 0.0, Float(tapCount)),
      mapping: SIMD4(1.0, 1.0, 0.0, 0.0),
      taps: taps
    )
    let vertUniforms = MetalLayerBlurUniforms(
      config: SIMD4(Float(width), Float(height), 1.0, Float(tapCount)),
      mapping: SIMD4(1.0, 1.0, 0.0, 0.0),
      taps: taps
    )

    let pipeline = try context.pipelines.layerBlur(mode: 0)

    try runLayerBlurPass(
      cmd: cmd, source: target, destination: scratch,
      width: width, height: height, pipeline: pipeline, uniforms: horizUniforms
    )
    try runLayerBlurPass(
      cmd: cmd, source: scratch, destination: target,
      width: width, height: height, pipeline: pipeline, uniforms: vertUniforms
    )
  }

  func encodeLayerShadow(
    cmd: MetalCommandBuffer, target: MetalOwnedTexture, width: Int, height: Int, shadow: LayerShadow
  ) throws(SerenaGPUError) {
    let step = shadow.stride
    let w = (width + step - 1) / step
    let h = (height + step - 1) / step
    let mask = try resources.makeScratchLinearTarget(width: w, height: h)
    var uniforms = MetalLayerBlurUniforms(
      config: SIMD4(Float(width), Float(height), 0, 0),
      mapping: SIMD4(Float(step), Float(step), 0, 0),
      taps: .init(repeating: .zero)
    )
    try runLayerBlurPass(
      cmd: cmd, source: target, destination: mask, width: w, height: h,
      pipeline: context.pipelines.layerBlur(mode: 2), uniforms: uniforms)
    try encodeLayerGaussianBlur(
      cmd: cmd, target: mask, width: w, height: h, sigma: shadow.sigma / Float(step))
    uniforms.config = SIMD4(Float(w), Float(h), 0, 0)
    uniforms.mapping = shadow.mapping
    uniforms.taps[0] = shadow.color
    try runLayerBlurPass(
      cmd: cmd, source: mask, destination: target, width: width, height: height,
      pipeline: context.pipelines.layerBlur(mode: 3), uniforms: uniforms,
      preserve: true)
  }

  private func runLayerBlurPass(
    cmd: MetalCommandBuffer,
    source: MetalOwnedTexture,
    destination: MetalOwnedTexture,
    width: Int,
    height: Int,
    pipeline: MetalRenderPipeline,
    uniforms: MetalLayerBlurUniforms, preserve: Bool = false
  ) throws(SerenaGPUError) {
    let enc = try cmd.beginRenderPass(target: destination, loadClear: !preserve, clearColor: .zero)
    defer { enc.end() }
    enc.setPipeline(pipeline)
    enc.setViewport(width: width, height: height)
    enc.setScissor(
      x: 0, y: 0, width: width, height: height,
      targetWidth: destination.width, targetHeight: destination.height
    )
    enc.setFragmentTexture(source, index: 0)
    enc.setFragmentSampler(context.linearSampler, index: 0)
    enc.setFragmentBytes(uniforms, index: 0)
    enc.draw(primitive: .triangle, vertexCount: 3)
    activeDrawCallCount &+= 1
  }

  internal func encodeBackdropBlurAndComposite(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    backdropIndex: Int,
    projection: SIMD4<Float>,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    let inst = frame.instances[backdropIndex]
    guard inst.fill.w > 0.0 && inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return }
    let sigma = (inst.params.x.isFinite && inst.params.x > 0.0) ? inst.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let maxW = clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = clampedInt(targetSize.y, min: 0, max: target.height)
    let x0 = clampedInt(
      (inst.rect.x - reach - targetOrigin.x).rounded(.down), min: 0, max: maxW)
    let y0 = clampedInt(
      (inst.rect.y - reach - targetOrigin.y).rounded(.down), min: 0, max: maxH)
    let x1 = clampedInt(
      (inst.rect.x + inst.rect.z + reach - targetOrigin.x).rounded(.up), min: x0, max: maxW)
    let y1 = clampedInt(
      (inst.rect.y + inst.rect.w + reach - targetOrigin.y).rounded(.up), min: y0, max: maxH)
    let regionW = x1 - x0
    let regionH = y1 - y0
    guard regionW > 0 && regionH > 0 else { return }

    let regionTex = try resources.makeScratchLinearTarget(width: regionW, height: regionH)
    try cmd.blitCopyTexture(
      src: target, srcX: x0, srcY: y0, dst: regionTex, width: regionW, height: regionH)

    let blurredTex: MetalOwnedTexture =
      if sigma > 0.05 {
        try runDualFilterPyramid(cmd: cmd, regionTex: regionTex, sigma: sigma)
      } else {
        regionTex
      }

    let place = SIMD4<Float>(
      targetOrigin.x + Float(x0), targetOrigin.y + Float(y0), Float(regionW), Float(regionH))
    try drawBackdropCompositePass(
      cmd: cmd, target: target, width: maxW, height: maxH, scissor: scissor,
      blurred: blurredTex, place: place, backdropIndex: backdropIndex,
      projection: projection, frame: frame
    )
  }

  internal func runDualFilterPyramid(
    cmd: MetalCommandBuffer,
    regionTex: MetalOwnedTexture,
    sigma: Float
  ) throws(SerenaGPUError) -> MetalOwnedTexture {
    let downPipe = try context.pipelines.backdropDown()
    let upPipe = try context.pipelines.backdropUp()
    return try GPUFramePasses.dualFilter(source: regionTex, sigma: sigma) {
      src, fine, _, weight throws(SerenaGPUError) in
      let width = fine?.width ?? max(src.width / 2, 1)
      let height = fine?.height ?? max(src.height / 2, 1)
      let dst = try resources.makeScratchLinearTarget(width: width, height: height)
      let levelU = MetalBackdropLevelUniform(
        w: SIMD4(weight, 0, 0, 0), region: SIMD4(0, 0, 1, 1), map: SIMD4(1, 1, 0, 0), place: .zero)
      let enc = try cmd.beginRenderPass(target: dst, loadClear: true, clearColor: .zero)
      enc.setPipeline(fine == nil ? downPipe : upPipe)
      enc.setViewport(width: width, height: height)
      enc.setScissor(
        x: 0, y: 0, width: width, height: height, targetWidth: width, targetHeight: height
      )
      enc.setFragmentTexture(src, index: 0)
      if let fine { enc.setFragmentTexture(fine, index: 1) }
      enc.setFragmentSampler(context.linearSampler, index: 0)
      enc.setFragmentBytes(levelU, index: 0)
      enc.draw(primitive: .triangle, vertexCount: 3)
      enc.end()
      activeDrawCallCount &+= 1
      return dst
    }
  }

  private func drawBackdropCompositePass(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    width: Int,
    height: Int,
    scissor: PixelRect,
    blurred: MetalOwnedTexture,
    place: SIMD4<Float>,
    backdropIndex: Int,
    projection: SIMD4<Float>,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    let compUniform = MetalBackdropLevelUniform(
      w: .zero, region: SIMD4(0, 0, 1, 1), map: SIMD4(1, 1, 0, 0), place: place)
    let compPipe = try context.pipelines.backdropComposite()
    let enc = try cmd.beginRenderPass(target: target, loadClear: false)
    defer { enc.end() }
    enc.setPipeline(compPipe)
    enc.setViewport(width: width, height: height)
    enc.setScissor(
      x: scissor.x0, y: scissor.y0, width: scissor.width, height: scissor.height,
      targetWidth: target.width, targetHeight: target.height
    )
    enc.setVertexBytes(frame.globals, index: 0)
    enc.setVertexBuffer(frame.instanceBuffer, offset: 0, index: 1)
    enc.setVertexBytes(projection, index: 2)
    enc.setFragmentBytes(frame.globals, index: 0)
    enc.setFragmentBytes(projection, index: 2)
    enc.setFragmentBytes(compUniform, index: 3)
    enc.setFragmentTexture(blurred, index: 0)
    enc.setFragmentSampler(context.linearSampler, index: 0)
    enc.draw(
      primitive: .triangleStrip, vertexStart: 0, vertexCount: 4,
      instanceCount: 1, baseInstance: backdropIndex
    )
    activeDrawCallCount &+= 1
  }

  internal static func buildGaussianTaps(
    sigma: Float
  ) -> (InlineArray<128, SIMD4<Float>>, Int) {
    // 1 center tap + 127 bilinear-paired taps cover radius <= 254 with exact unit energy.
    let safeSigma = (sigma.isFinite && sigma > 0.05) ? sigma : 0.05
    let radius = clampedInt((safeSigma * 3.0).rounded(.up), min: 1, max: 254)
    var weights = [Float](repeating: 0, count: radius + 1)
    let invTwoSigmaSq = 1.0 / (2.0 * safeSigma * safeSigma)
    weights[0] = 1.0
    var sum: Float = 1.0
    for k in 1...radius {
      let fk = Float(k)
      let w = SerenaMath.exp(-(fk * fk) * invTwoSigmaSq)
      weights[k] = w
      sum += 2.0 * w
    }
    let invSum = 1.0 / sum
    for k in 0...radius {
      weights[k] *= invSum
    }
    var taps = InlineArray<128, SIMD4<Float>>(repeating: .zero)
    taps[0] = SIMD4(0.0, weights[0], 0.0, 0.0)
    if radius <= 127 {
      for k in 1...radius {
        taps[k] = SIMD4(Float(k), weights[k], 0.0, 0.0)
      }
      return (taps, radius + 1)
    }
    var tapIdx = 1
    var k = 1
    while k <= radius && tapIdx < 128 {
      if k + 1 <= radius {
        let wA = weights[k]
        let wB = weights[k + 1]
        let wSum = wA + wB
        let off = wSum > 1e-12 ? (Float(k) * wA + Float(k + 1) * wB) / wSum : Float(k)
        taps[tapIdx] = SIMD4(off, wSum, 0.0, 0.0)
        k += 2
      } else {
        taps[tapIdx] = SIMD4(Float(k), weights[k], 0.0, 0.0)
        k += 1
      }
      tapIdx += 1
    }
    return (taps, tapIdx)
  }
}

// MARK: - Clear Color & Present Blit Passes

extension MetalRenderer {
  internal func encodeClearColorPass(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    clearColor: SIMD4<Float>,
    scissor: PixelRect
  ) throws(SerenaGPUError) {
    let clearPipe = try context.pipelines.clearColor(pixelFormat: target.format)
    let enc = try cmd.beginRenderPass(target: target, loadClear: false)
    defer { enc.end() }
    enc.setPipeline(clearPipe)
    enc.setViewport(width: target.width, height: target.height)
    enc.setScissor(
      x: scissor.x0, y: scissor.y0, width: scissor.width, height: scissor.height,
      targetWidth: target.width, targetHeight: target.height
    )
    enc.setFragmentBytes(Self.sanitizeColor(clearColor), index: 0)
    enc.draw(primitive: .triangle, vertexCount: 3)
    activeDrawCallCount &+= 1
  }

  internal func encodePresentBlitPass(
    cmd: MetalCommandBuffer,
    source: MetalOwnedTexture,
    destination: MetalOwnedTexture,
    width: Int,
    height: Int,
    encodeSRGB: Bool,
    linearExtended: Bool = false
  ) throws(SerenaGPUError) {
    let blitPipe = try context.pipelines.presentBlit(format: destination.format)
    let fullOverwrite = width == destination.width && height == destination.height
    let enc = try cmd.beginRenderPass(
      target: destination, loadClear: !fullOverwrite, clearColor: .zero,
      discardContents: fullOverwrite
    )
    defer { enc.end() }
    encodePresentBlitBody(
      enc: enc, pipeline: blitPipe, source: source, width: width, height: height,
      targetWidth: destination.width, targetHeight: destination.height,
      encodeSRGB: encodeSRGB, linearExtended: linearExtended
    )
  }

  internal func encodePresentBlitPass(
    cmd: MetalCommandBuffer,
    source: MetalOwnedTexture,
    drawable: MetalOwnedDrawable,
    format: MetalPixelFormat,
    encodeSRGB: Bool,
    linearExtended: Bool = false
  ) throws(SerenaGPUError) {
    let blitPipe = try context.pipelines.presentBlit(format: format)
    let enc = try cmd.beginDrawablePass(
      drawable: drawable, loadClear: false, clearColor: .zero, discardContents: true
    )
    defer { enc.end() }
    encodePresentBlitBody(
      enc: enc, pipeline: blitPipe, source: source, width: drawable.width, height: drawable.height,
      targetWidth: drawable.width, targetHeight: drawable.height,
      encodeSRGB: encodeSRGB, linearExtended: linearExtended
    )
  }

  private func encodePresentBlitBody(
    enc: MetalRenderEncoder,
    pipeline: MetalRenderPipeline,
    source: MetalOwnedTexture,
    width: Int,
    height: Int,
    targetWidth: Int,
    targetHeight: Int,
    encodeSRGB: Bool,
    linearExtended: Bool
  ) {
    enc.setPipeline(pipeline)
    enc.setViewport(width: width, height: height)
    enc.setScissor(
      x: 0, y: 0, width: width, height: height,
      targetWidth: targetWidth, targetHeight: targetHeight
    )
    enc.setFragmentTexture(source, index: 0)
    enc.setFragmentBytes(
      SIMD4<Float>(encodeSRGB ? 1.0 : 0.0, linearExtended ? 1.0 : 0.0, 0.0, 0.0),
      index: 0
    )
    enc.draw(primitive: .triangle, vertexCount: 3)
    activeDrawCallCount &+= 1
  }
}
