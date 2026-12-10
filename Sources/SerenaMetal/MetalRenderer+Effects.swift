import SerenaRef
import SerenaRender

// MARK: - PrimitiveKind.effect Encoding (Draw-Phase & Backdrop-Phase)

extension MetalRenderer {
  internal func decodeEffectPayload(
    at instanceIndex: Int,
    frame: MetalFrameContext
  ) -> GPUEffectPayload? {
    let inst = frame.instances[instanceIndex]
    let raw = Double(inst.params.x)
    guard raw.isFinite && raw >= -0.5 && raw < Double(frame.effectPayloads.count) else {
      return nil
    }
    let slot = Int(raw.rounded())
    guard slot >= 0 && slot < frame.effectPayloads.count else { return nil }
    return frame.effectPayloads[slot]
  }

  private static func isValidPayload(_ payload: GPUEffectPayload) -> Bool {
    payload.timing.w.isFinite && payload.timing.w > 0.0
      && payload.rect.x.isFinite && payload.rect.y.isFinite
      && payload.rect.z.isFinite && payload.rect.w.isFinite
      && payload.rect.z > 0.0 && payload.rect.w > 0.0
  }

  internal func encodeEffectWithBackdrop(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    effectIndex: Int,
    payload: GPUEffectPayload,
    projection: SIMD4<Float>,
    frame: MetalFrameContext
  ) throws(MetalError) {
    guard Self.isValidPayload(payload) else { return }
    let maxW = MetalLayerBounds.clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = MetalLayerBounds.clampedInt(targetSize.y, min: 0, max: target.height)
    let cap = payload.backdropCaptureRegion(
      targetOrigin: targetOrigin, targetWidth: maxW, targetHeight: maxH
    )
    guard cap.width > 0 && cap.height > 0 else { return }

    let backdropTex = try resources.makeScratchLinearTarget(width: cap.width, height: cap.height)
    try cmd.blitCopyTexture(
      src: target, srcX: cap.x0, srcY: cap.y0, dst: backdropTex,
      width: cap.width, height: cap.height
    )
    let blurredTex: MetalOwnedTexture =
      if cap.blurSigma > 0.05 {
        try runDualFilterPyramid(cmd: cmd, regionTex: backdropTex, sigma: cap.blurSigma)
      } else {
        backdropTex
      }
    let place = SIMD4<Float>(
      targetOrigin.x + Float(cap.x0), targetOrigin.y + Float(cap.y0),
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
  ) throws(MetalError) {
    guard Self.isValidPayload(payload) else { return }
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
    enc.setFragmentTexture(backdrop, index: 0)
    enc.setFragmentTexture(blurred, index: 1)
    enc.setFragmentSampler(context.linearSampler, index: 0)
    enc.draw(primitive: .triangleStrip, vertexStart: 0, vertexCount: 4)
    activeDrawCallCount &+= 1
  }

  private func resolveEffectPipeline(
    for payload: GPUEffectPayload
  ) throws(MetalError) -> MetalRenderPipeline {
    if payload.kind == .custom && payload.customShaderID != 0,
      let custom = effectRegistry?.shader(for: payload.customShaderID)
        ?? EffectRegistry.shared.shader(for: payload.customShaderID),
      let mslBody = custom.mslFunction
    {
      let failKey = MetalLibraryCacheKey.fnv1a64("\(payload.customShaderID):\(mslBody)")
      if !failedCustomEffectKeys.contains(failKey) {
        do {
          return try context.pipelines.customEffectPipeline(
            shaderID: payload.customShaderID, mslFunction: mslBody
          )
        } catch {
          failedCustomEffectKeys.insert(failKey)
        }
      }
    }
    return try context.pipelines.effectPipeline()
  }
}
