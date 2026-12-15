internal import SerenaRender

// MARK: - PrimitiveKind.effect Encoding (Draw-Phase & Backdrop-Phase)

extension MetalRenderer {
  internal func encodeEffectWithBackdrop(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    parentBackdrop: GPUBackdropSource<MetalOwnedTexture>?,
    scissor: PixelRect,
    effectIndex: Int,
    payload: GPUEffectPayload,
    projection: SIMD4<Float>,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    guard payload.isDrawable else { return }
    let maxW = clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = clampedInt(targetSize.y, min: 0, max: target.height)
    let source =
      parentBackdrop
      ?? GPUBackdropSource(
        texture: target, origin: targetOrigin, size: targetSize)
    let cap = payload.backdropCaptureRegion(
      targetOrigin: source.origin,
      targetWidth: clampedInt(source.size.x, min: 0, max: source.texture.width),
      targetHeight: clampedInt(source.size.y, min: 0, max: source.texture.height)
    )
    guard cap.width > 0 && cap.height > 0 else { return }

    let backdropTex = try resources.makeScratchLinearTarget(width: cap.width, height: cap.height)
    try cmd.blitCopyTexture(
      src: source.texture, srcX: cap.x0, srcY: cap.y0, dst: backdropTex,
      width: cap.width, height: cap.height
    )
    let blurredTex: MetalOwnedTexture =
      if cap.blurSigma > 0.05 {
        try runDualFilterPyramid(cmd: cmd, regionTex: backdropTex, sigma: cap.blurSigma)
      } else {
        backdropTex
      }
    let place = SIMD4<Float>(
      source.origin.x + Float(cap.x0), source.origin.y + Float(cap.y0),
      Float(cap.width), Float(cap.height)
    )
    let enc = try cmd.beginRenderPass(target: target, loadClear: false)
    defer { enc.end() }
    enc.setViewport(width: maxW, height: maxH)
    enc.setScissor(
      x: scissor.x0, y: scissor.y0, width: scissor.width, height: scissor.height,
      targetWidth: target.width, targetHeight: target.height
    )
    try drawEffectInActivePass(
      enc: enc,
      effectIndex: effectIndex,
      payload: payload,
      backdrop: backdropTex,
      blurred: blurredTex,
      backdropPlace: place,
      projection: projection,
      frame: frame
    )
  }

  internal func drawEffectInActivePass(
    enc: MetalRenderEncoder,
    effectIndex: Int,
    payload: GPUEffectPayload,
    backdrop: MetalOwnedTexture,
    blurred: MetalOwnedTexture,
    backdropPlace: SIMD4<Float>,
    projection: SIMD4<Float>,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    guard payload.isDrawable else { return }
    let pipe = try resolveEffectPipeline(for: payload)
    let inst = frame.instances[effectIndex]
    let passUniform = EffectPassUniform(
      globals: frame.globals,
      projection: projection,
      backdropPlace: backdropPlace,
      fade: inst.fade
    )
    enc.setPipeline(pipe)
    enc.setVertexBytes(passUniform, index: 0)
    enc.setVertexBytes(payload, index: 1)
    enc.setFragmentBytes(passUniform, index: 0)
    enc.setFragmentBytes(payload, index: 1)
    if let buffer = frame.effectBuffer {
      enc.setFragmentBuffer(buffer, index: 2)
    } else {
      enc.setFragmentBytes(SIMD4<Float>.zero, index: 2)
    }
    for slot in 0..<2 {
      let image = payload.auxiliary(slot).flatMap { resources.external[$0]?.active }
      enc.setFragmentTexture(image ?? resources.dummyImageTexture, index: UInt32(slot + 2))
    }
    enc.setFragmentTexture(backdrop, index: 0)
    enc.setFragmentTexture(blurred, index: 1)
    enc.setFragmentSampler(context.linearSampler, index: 0)
    enc.draw(primitive: .triangleStrip, vertexStart: 0, vertexCount: 4)
    activeDrawCallCount &+= 1
  }

  private func resolveEffectPipeline(
    for payload: GPUEffectPayload
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    if payload.kind == .custom && payload.customShaderID != 0,
      let custom = effectRegistry?.shader(for: payload.customShaderID)
        ?? EffectRegistry.shared.shader(for: payload.customShaderID),
      let mslBody = custom.mslFunction
    {
      let failKey = custom.pipelineKey
      if !failedCustomEffectKeys.contains(failKey) {
        do {
          return try context.pipelines.customEffectPipeline(
            shader: custom, mslFunction: mslBody
          )
        } catch {
          failedCustomEffectKeys.insert(failKey)
        }
      }
    }
    return try context.pipelines.effectPipeline()
  }
}
