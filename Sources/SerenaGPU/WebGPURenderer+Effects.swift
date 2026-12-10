internal import CWebGPU
import SerenaRef
import SerenaRender

// MARK: - PrimitiveKind.effect Encoding (Draw-Phase & Backdrop-Phase)

extension WebGPURenderer {
  func handleBackdropSplitAt(
    cursor: Int,
    segmentStart: inout Int,
    needClear: inout Bool,
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    clearColor: SIMD4<Float>,
    projValue: SIMD4<Float>,
    projSlice: UniformSlice,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) -> Bool {
    let kind = PinnedSpanPlanner.decodeKind(frame.instances[cursor])
    let isBackdropBlur = kind == .backdropBlur
    let backdropEffect: GPUEffectPayload? =
      if kind == .effect,
        let payload = decodeEffectPayload(at: cursor, frame: frame),
        payload.needsBackdrop
      {
        payload
      } else {
        nil
      }
    guard isBackdropBlur || backdropEffect != nil else { return false }
    if segmentStart < cursor || needClear {
      try runTargetSubPass(
        encoder: encoder, target: target, targetSize: targetSize, scissor: scissor,
        subRange: segmentStart..<cursor, clear: needClear, clearColor: clearColor,
        projValue: projValue, projSlice: projSlice, additive: additive,
        isMainTarget: isMainTarget, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
      )
      needClear = false
    }
    if let payload = backdropEffect {
      try encodeEffectWithBackdrop(
        encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
        scissor: scissor, effectIndex: cursor, payload: payload, projection: projValue,
        frame: frame, ephemeralTextures: &ephemeralTextures,
        ephemeralBindGroups: &ephemeralBindGroups
      )
    } else {
      try encodeBackdropBlurAndComposite(
        encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
        scissor: scissor, backdropIndex: cursor, projectionSlice: projSlice, frame: frame,
        ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
      )
    }
    segmentStart = cursor + 1
    return true
  }

  func drawInlineEffectIfNeeded(
    pass: RenderPassEncoderHandle,
    cursor: Int,
    projection: SIMD4<Float>,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard let payload = decodeEffectPayload(at: cursor, frame: frame), !payload.needsBackdrop else {
      return
    }
    try drawEffectInActivePass(
      pass: pass, effectIndex: cursor, payload: payload,
      backdropView: resources.dummyImageTexture.view,
      blurredView: resources.dummyImageTexture.view,
      backdropPlace: SIMD4(0.0, 0.0, 1.0, 1.0),
      projection: projection, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
    )
  }

  func decodeEffectPayload(
    at instanceIndex: Int,
    frame: FrameRenderContext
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

  func encodeEffectWithBackdrop(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    effectIndex: Int,
    payload: GPUEffectPayload,
    projection: SIMD4<Float>,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard Self.isValidPayload(payload) else { return }
    let maxW = clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = clampedInt(targetSize.y, min: 0, max: target.height)
    let cap = payload.backdropCaptureRegion(
      targetOrigin: targetOrigin, targetWidth: maxW, targetHeight: maxH
    )
    guard cap.width > 0 && cap.height > 0 else { return }

    let backdropTex = try resources.makeScratchLinearTarget(
      label: "serena.tex.effect.backdrop", width: cap.width, height: cap.height
    )
    ephemeralTextures.append(backdropTex)
    copyTextureRegion(
      encoder: encoder,
      src: target.texture,
      srcX: cap.x0,
      srcY: cap.y0,
      dst: backdropTex.texture,
      width: cap.width,
      height: cap.height
    )
    let blurredTex: OwnedGPUTexture =
      if cap.blurSigma > 0.05 {
        try runDualFilterPyramid(
          encoder: encoder, regionTex: backdropTex, sigma: cap.blurSigma,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
      } else {
        backdropTex
      }
    let place = SIMD4<Float>(
      targetOrigin.x + Float(cap.x0), targetOrigin.y + Float(cap.y0),
      Float(cap.width), Float(cap.height)
    )
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: WGPULoadOp_Load, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin backdrop effect render pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(pass: pass, width: maxW, height: maxH)
    setPassScissor(
      pass: pass, rect: scissor, targetWidth: target.width, targetHeight: target.height
    )
    try drawEffectInActivePass(
      pass: pass,
      effectIndex: effectIndex,
      payload: payload,
      backdropView: backdropTex.view,
      blurredView: blurredTex.view,
      backdropPlace: place,
      projection: projection,
      frame: frame,
      ephemeralBindGroups: &ephemeralBindGroups
    )
  }

  func drawEffectInActivePass(
    pass: RenderPassEncoderHandle,
    effectIndex: Int,
    payload: GPUEffectPayload,
    backdropView: TextureViewHandle,
    blurredView: TextureViewHandle,
    backdropPlace: SIMD4<Float>,
    projection: SIMD4<Float>,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    guard Self.isValidPayload(payload) else { return }
    let pipe = try resolveEffectPipeline(for: payload)
    let inst = frame.instances[effectIndex]
    let passUniform = EffectPassUniform(
      globals: frame.globals,
      projection: projection,
      backdropPlace: backdropPlace,
      fade: inst.fade
    )
    let passSlice = try uniformArena.write(passUniform)
    let payloadSlice = try uniformArena.write(payload)
    let bg = try makeEffectBindGroup(
      passSlice: passSlice,
      payloadSlice: payloadSlice,
      backdropView: backdropView,
      blurredView: blurredView
    )
    ephemeralBindGroups.append(bg)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipe.opaque)
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderDraw(pass.opaque, 6, 1, 0, 0)
    }
    activeDrawCallCount &+= 1
  }

  private func resolveEffectPipeline(
    for payload: GPUEffectPayload
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    if payload.kind == .custom && payload.customShaderID != 0,
      let custom = effectRegistry?.shader(for: payload.customShaderID)
        ?? EffectRegistry.shared.shader(for: payload.customShaderID),
      let wgslBody = custom.wgslFunction
    {
      let failKey = "\(payload.customShaderID):\(wgslBody)"
      if !failedCustomEffectKeys.contains(failKey) {
        do {
          return try pipelines.customEffect(shaderID: payload.customShaderID, wgslBody: wgslBody)
        } catch {
          failedCustomEffectKeys.insert(failKey)
        }
      }
    }
    return try pipelines.effect()
  }

  func makeEffectBindGroup(
    passSlice: UniformSlice,
    payloadSlice: UniformSlice,
    backdropView: TextureViewHandle,
    blurredView: TextureViewHandle
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.effect",
      layout: pipelines.effectBGL,
      entries: [
        bufferBGEntry(binding: 0, slice: passSlice),
        bufferBGEntry(binding: 1, slice: payloadSlice),
        textureBGEntry(binding: 2, view: backdropView),
        textureBGEntry(binding: 3, view: blurredView),
        samplerBGEntry(binding: 4, sampler: pipelines.linearSampler),
      ]
    )
  }
}

extension WebGPUPipelineCache {
  static func createEffectBGL(
    context: WebGPUContext
  ) throws(SerenaGPUError) -> BindGroupLayoutHandle {
    let vsFs = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment
    return try unsafe createBGL(
      context: context,
      label: "serena.bgl.effect",
      entries: [
        uniformEntry(binding: 0, visibility: vsFs),
        uniformEntry(binding: 1, visibility: vsFs),
        texture2DEntry(binding: 2, sampleType: WGPUTextureSampleType_Float),
        texture2DEntry(binding: 3, sampleType: WGPUTextureSampleType_Float),
        samplerEntry(binding: 4),
      ]
    )
  }
}
