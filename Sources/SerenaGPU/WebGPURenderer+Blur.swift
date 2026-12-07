internal import CWebGPU
import SerenaRef
import SerenaRender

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

private struct BackdropLevelUniform: BitwiseCopyable {
  var w: SIMD4<Float>
  var region: SIMD4<Float>
  var map: SIMD4<Float>
  var place: SIMD4<Float>
}

// MARK: - Layer Gaussian Blur & Backdrop Dual-Filter Blur

extension WebGPURenderer {
  func encodeLayerGaussianBlur(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    width: Int,
    height: Int,
    sigma: Float,
    isAdditive: Bool,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let (taps, tapCount) = Self.buildGaussianTaps(sigma: sigma)
    let scratch = try resources.makeScratchLinearTarget(
      label: "serena.tex.layerBlurScratch", width: width, height: height)
    ephemeralTextures.append(scratch)

    let horizBytes = Self.packLayerBlurUniforms(
      width: width, height: height, vertical: false, tapCount: tapCount, taps: taps)
    let vertBytes = Self.packLayerBlurUniforms(
      width: width, height: height, vertical: true, tapCount: tapCount, taps: taps)
    let horizSlice = try uniformArena.writeBytes(horizBytes)
    let vertSlice = try uniformArena.writeBytes(vertBytes)

    let horizBG = try makeLayerBlurBindGroup(sourceView: target.view, uniformSlice: horizSlice)
    let vertBG = try makeLayerBlurBindGroup(sourceView: scratch.view, uniformSlice: vertSlice)
    ephemeralBindGroups.append(horizBG)
    ephemeralBindGroups.append(vertBG)

    let horizPipe = try pipelines.layerBlur(additive: isAdditive)
    let vertPipe = try pipelines.layerBlur(additive: false)

    try runFullscreenBlurPass(
      encoder: encoder, targetView: scratch.view, width: width, height: height,
      pipeline: horizPipe, bindGroup: horizBG.bindGroup
    )
    try runFullscreenBlurPass(
      encoder: encoder, targetView: target.view, width: width, height: height,
      pipeline: vertPipe, bindGroup: vertBG.bindGroup
    )
  }

  private func runFullscreenBlurPass(
    encoder: CommandEncoderHandle,
    targetView: TextureViewHandle,
    width: Int,
    height: Int,
    pipeline: RenderPipelineHandle,
    bindGroup: BindGroupHandle
  ) throws(SerenaGPUError) {
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: targetView, loadOp: WGPULoadOp_Clear, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin fullscreen blur pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(pass: pass, width: width, height: height)
    setPassScissor(
      pass: pass, rect: PixelRect(x0: 0, y0: 0, x1: width, y1: height),
      targetWidth: width, targetHeight: height
    )
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipeline.opaque)
      unsafe context.procs.renderPassEncoderSetBindGroup(pass.opaque, 0, bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderDraw(pass.opaque, 3, 1, 0, 0)
    }
    activeDrawCallCount &+= 1
  }

  func encodeBackdropBlurAndComposite(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    backdropIndex: Int,
    projectionSlice: UniformSlice,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let inst = frame.instances[backdropIndex]
    guard inst.fill.w > 0.0 && inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return }
    let sigma = (inst.params.x.isFinite && inst.params.x > 0.0) ? inst.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let maxW = clampedInt(targetSize.x, min: 0, max: target.width)
    let maxH = clampedInt(targetSize.y, min: 0, max: target.height)
    let x0 = clampedInt((inst.rect.x - reach - targetOrigin.x).rounded(.down), min: 0, max: maxW)
    let y0 = clampedInt((inst.rect.y - reach - targetOrigin.y).rounded(.down), min: 0, max: maxH)
    let x1 = clampedInt(
      (inst.rect.x + inst.rect.z + reach - targetOrigin.x).rounded(.up), min: x0, max: maxW)
    let y1 = clampedInt(
      (inst.rect.y + inst.rect.w + reach - targetOrigin.y).rounded(.up), min: y0, max: maxH)
    let regionW = x1 - x0
    let regionH = y1 - y0
    guard regionW > 0 && regionH > 0 else { return }

    let regionTex = try resources.makeScratchLinearTarget(
      label: "serena.tex.backdrop.region", width: regionW, height: regionH)
    ephemeralTextures.append(regionTex)
    copyTextureRegion(
      encoder: encoder,
      src: target.texture,
      srcX: x0,
      srcY: y0,
      dst: regionTex.texture,
      width: regionW,
      height: regionH
    )

    let blurredTex: OwnedGPUTexture =
      if sigma > 0.05 {
        try runDualFilterPyramid(
          encoder: encoder, regionTex: regionTex, sigma: sigma,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
      } else {
        regionTex
      }

    let place = SIMD4<Float>(
      targetOrigin.x + Float(x0), targetOrigin.y + Float(y0), Float(regionW), Float(regionH))
    try drawBackdropCompositePass(
      encoder: encoder, target: target, width: maxW, height: maxH, scissor: scissor,
      blurredView: blurredTex.view, place: place, backdropIndex: backdropIndex,
      projectionSlice: projectionSlice, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
    )
  }

  private func drawBackdropCompositePass(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    width: Int,
    height: Int,
    scissor: PixelRect,
    blurredView: TextureViewHandle,
    place: SIMD4<Float>,
    backdropIndex: Int,
    projectionSlice: UniformSlice,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let compUniform = BackdropLevelUniform(
      w: .zero, region: SIMD4(0, 0, 1, 1), map: SIMD4(1, 1, 0, 0), place: place)
    let compSlice = try uniformArena.write(compUniform)
    let group0 = try makeUberBindGroup(
      variant: .classic, globalsSlice: frame.globalsSlice,
      glyphView: resources.dummyGlyphTexture.view, imageView: resources.dummyImageTexture.view,
      projectionSlice: projectionSlice
    )
    let group1 = try makeBackdropCompositeBindGroup(
      blurredView: blurredView, levelSlice: compSlice)
    ephemeralBindGroups.append(group0)
    ephemeralBindGroups.append(group1)

    let compPipe = try pipelines.backdropComposite()
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: WGPULoadOp_Load, clearColor: .zero)
    else {
      throw .deviceError("Failed to begin backdrop composite pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(pass: pass, width: width, height: height)
    setPassScissor(
      pass: pass, rect: scissor, targetWidth: target.width, targetHeight: target.height)
    let instBufSize = UInt64(frame.instanceBuffer.size)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, compPipe.opaque)
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, group0.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 1, group1.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetVertexBuffer(
        pass.opaque, 0, frame.instanceBuffer.buffer.opaque, 0, instBufSize)
      unsafe context.procs.renderPassEncoderDraw(pass.opaque, 4, 1, 0, UInt32(backdropIndex))
    }
    activeDrawCallCount &+= 1
  }

  private func runDualFilterPyramid(
    encoder: CommandEncoderHandle,
    regionTex: OwnedGPUTexture,
    sigma: Float,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) -> OwnedGPUTexture {
    let sigmas = LinearFramebuffer.dualFilterSigmas
    let topMax = sigmas.count - 1
    let clamped = min(max(sigma, sigmas[0]), sigmas[topMax])
    var targetLevel = topMax
    for level in 1...topMax where clamped <= sigmas[level] {
      targetLevel = level
      break
    }
    let sigmaLo = sigmas[targetLevel - 1]
    let sigmaHi = sigmas[targetLevel]
    let denom = max(sigmaHi * sigmaHi - sigmaLo * sigmaLo, 1e-6)
    let share = min(max((clamped * clamped - sigmaLo * sigmaLo) / denom, 0.0), 1.0)

    let downPipe = try pipelines.backdropDown()
    let upPipe = try pipelines.backdropUp()
    var downChain: [OwnedGPUTexture] = []
    downChain.reserveCapacity(targetLevel + 1)

    for level in 0...targetLevel {
      let src = level == 0 ? regionTex : downChain[level - 1]
      let dstW = max(src.width / 2, 1)
      let dstH = max(src.height / 2, 1)
      let dst = try resources.makeScratchLinearTarget(
        label: "serena.tex.backdrop.down.\(level)", width: dstW, height: dstH)
      ephemeralTextures.append(dst)
      let levelU = BackdropLevelUniform(
        w: .zero, region: SIMD4(0, 0, 1, 1), map: SIMD4(1, 1, 0, 0), place: .zero)
      let slice = try uniformArena.write(levelU)
      let bg = try makeBackdropBlurBindGroup(
        srcView: src.view, fineView: src.view, levelSlice: slice)
      ephemeralBindGroups.append(bg)
      try runFullscreenBlurPass(
        encoder: encoder, targetView: dst.view, width: dstW, height: dstH,
        pipeline: downPipe, bindGroup: bg.bindGroup
      )
      downChain.append(dst)
    }

    var coarse = downChain[targetLevel]
    for level in stride(from: targetLevel - 1, through: 0, by: -1) {
      let fine = downChain[level]
      let weight: Float = (level + 1 == targetLevel) ? share : 1.0
      let dst = try resources.makeScratchLinearTarget(
        label: "serena.tex.backdrop.up.\(level)", width: fine.width, height: fine.height)
      ephemeralTextures.append(dst)
      let levelU = BackdropLevelUniform(
        w: SIMD4(weight, 0, 0, 0),
        region: SIMD4(0, 0, 1, 1),
        map: SIMD4(1, 1, 0, 0),
        place: .zero
      )
      let slice = try uniformArena.write(levelU)
      let bg = try makeBackdropBlurBindGroup(
        srcView: coarse.view, fineView: fine.view, levelSlice: slice)
      ephemeralBindGroups.append(bg)
      try runFullscreenBlurPass(
        encoder: encoder, targetView: dst.view, width: fine.width, height: fine.height,
        pipeline: upPipe, bindGroup: bg.bindGroup
      )
      coarse = dst
    }
    return coarse
  }

  private func copyTextureRegion(
    encoder: CommandEncoderHandle,
    src: TextureHandle,
    srcX: Int,
    srcY: Int,
    dst: TextureHandle,
    width: Int,
    height: Int
  ) {
    withExtendedLifetime(context.libraryBox) {
      var srcInfo = unsafe WGPUTexelCopyTextureInfo(
        texture: src.opaque,
        mipLevel: 0,
        origin: WGPUOrigin3D(x: UInt32(srcX), y: UInt32(srcY), z: 0),
        aspect: WGPUTextureAspect_All
      )
      var dstInfo = unsafe WGPUTexelCopyTextureInfo(
        texture: dst.opaque,
        mipLevel: 0,
        origin: WGPUOrigin3D(x: 0, y: 0, z: 0),
        aspect: WGPUTextureAspect_All
      )
      var extent = WGPUExtent3D(
        width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
      unsafe context.procs.commandEncoderCopyTextureToTexture(
        encoder.opaque, &srcInfo, &dstInfo, &extent)
    }
  }

  private static func buildGaussianTaps(sigma: Float) -> ([SIMD4<Float>], Int) {
    // 1 center tap + 127 bilinear-paired taps cover radius <= 254 with exact unit energy.
    let radius = clampedInt((sigma * 3.0).rounded(.up), min: 1, max: 254)
    var weights = [Float](repeating: 0, count: radius + 1)
    let invTwoSigmaSq: Float = 1.0 / (2.0 * sigma * sigma)
    weights[0] = 1.0
    var sum: Float = 1.0
    for k in 1...radius {
      let fk = Float(k)
      let w = expf(-(fk * fk) * invTwoSigmaSq)
      weights[k] = w
      sum += 2.0 * w
    }
    let invSum = 1.0 / sum
    for k in 0...radius {
      weights[k] *= invSum
    }
    var taps = [SIMD4<Float>](repeating: .zero, count: 128)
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

  private static func packLayerBlurUniforms(
    width: Int,
    height: Int,
    vertical: Bool,
    tapCount: Int,
    taps: [SIMD4<Float>]
  ) -> [UInt8] {
    var vectors: [SIMD4<Float>] = []
    vectors.reserveCapacity(130)
    vectors.append(SIMD4(Float(width), Float(height), vertical ? 1.0 : 0.0, Float(tapCount)))
    vectors.append(SIMD4(1.0, 1.0, 0.0, 0.0))
    vectors.append(contentsOf: taps)
    var out = [UInt8](repeating: 0, count: vectors.count * 16)
    vectors.withUnsafeBytes { raw in
      out.withUnsafeMutableBytes { dst in
        guard let srcBase = raw.baseAddress, let dstBase = dst.baseAddress else {
          return
        }
        unsafe dstBase.copyMemory(from: srcBase, byteCount: raw.count)
      }
    }
    return out
  }
}

// MARK: - Bind Group Helpers

extension WebGPURenderer {
  private func bufferBGEntry(binding: UInt32, slice: UniformSlice) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: slice.buffer.opaque,
      offset: slice.offset,
      size: slice.size,
      sampler: nil,
      textureView: nil
    )
  }

  private func textureBGEntry(binding: UInt32, view: TextureViewHandle) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: nil,
      offset: 0,
      size: 0,
      sampler: nil,
      textureView: view.opaque
    )
  }

  private func samplerBGEntry(binding: UInt32, sampler: SamplerHandle) -> WGPUBindGroupEntry {
    unsafe WGPUBindGroupEntry(
      nextInChain: nil,
      binding: binding,
      buffer: nil,
      offset: 0,
      size: 0,
      sampler: sampler.opaque,
      textureView: nil
    )
  }

  private func createBindGroup(
    label: String,
    layout: BindGroupLayoutHandle,
    entries: [WGPUBindGroupEntry]
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    let created: BindGroupHandle? = withExtendedLifetime(context.libraryBox) {
      entries.withUnsafeBufferPointer { buf in
        unsafe WGPUStringBridge.withStringView(label) { labelView in
          var desc = unsafe WGPUBindGroupDescriptor(
            nextInChain: nil,
            label: labelView,
            layout: layout.opaque,
            entryCount: buf.count,
            entries: buf.baseAddress
          )
          guard let raw = unsafe context.procs.deviceCreateBindGroup(context.device.opaque, &desc)
          else {
            return nil
          }
          return unsafe BindGroupHandle(raw)
        }
      }
    }
    guard let created else {
      throw .deviceError("Failed to create BindGroup \(label)")
    }
    return OwnedBindGroup(context: context, bindGroup: created)
  }

  func makeUberBindGroup(
    variant: ActiveUberVariant,
    globalsSlice: UniformSlice,
    glyphView: TextureViewHandle,
    imageView: TextureViewHandle,
    projectionSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    var entries = unsafe [
      bufferBGEntry(binding: 0, slice: globalsSlice),
      textureBGEntry(binding: 1, view: glyphView),
      textureBGEntry(binding: 2, view: imageView),
      bufferBGEntry(binding: 3, slice: projectionSlice),
    ]
    let layout: BindGroupLayoutHandle
    if variant == .classic {
      layout = pipelines.uberClassicBGL
    } else {
      layout = pipelines.uberWindfoilBGL
      unsafe entries.append(textureBGEntry(binding: 4, view: resources.activeOutlineView))
    }
    return try unsafe createBindGroup(label: "serena.bg.uber", layout: layout, entries: entries)
  }

  func makeBackdropBlurBindGroup(
    srcView: TextureViewHandle,
    fineView: TextureViewHandle,
    levelSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.backdrop.blur",
      layout: pipelines.backdropBlurBGL,
      entries: [
        textureBGEntry(binding: 0, view: srcView),
        textureBGEntry(binding: 1, view: fineView),
        samplerBGEntry(binding: 2, sampler: pipelines.linearSampler),
        bufferBGEntry(binding: 3, slice: levelSlice),
      ]
    )
  }

  func makeBackdropCompositeBindGroup(
    blurredView: TextureViewHandle,
    levelSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.backdrop.composite",
      layout: pipelines.backdropCompositeGroup1BGL,
      entries: [
        textureBGEntry(binding: 0, view: blurredView),
        samplerBGEntry(binding: 1, sampler: pipelines.linearSampler),
        bufferBGEntry(binding: 2, slice: levelSlice),
      ]
    )
  }

  func makeLayerBlurBindGroup(
    sourceView: TextureViewHandle,
    uniformSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.layer.blur",
      layout: pipelines.layerBlurBGL,
      entries: [
        textureBGEntry(binding: 0, view: sourceView),
        samplerBGEntry(binding: 1, sampler: pipelines.linearSampler),
        bufferBGEntry(binding: 2, slice: uniformSlice),
      ]
    )
  }

  func makePresentBlitBindGroup(
    sourceView: TextureViewHandle,
    modeSlice: UniformSlice
  ) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.present.blit",
      layout: pipelines.presentBlitBGL,
      entries: [
        textureBGEntry(binding: 0, view: sourceView),
        bufferBGEntry(binding: 1, slice: modeSlice),
      ]
    )
  }

  func makeClearColorBindGroup(clearSlice: UniformSlice) throws(SerenaGPUError) -> OwnedBindGroup {
    try unsafe createBindGroup(
      label: "serena.bg.clear.color",
      layout: pipelines.clearColorBGL,
      entries: [bufferBGEntry(binding: 0, slice: clearSlice)]
    )
  }
}
