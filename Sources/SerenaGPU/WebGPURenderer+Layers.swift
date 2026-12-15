internal import CWebGPU
import SerenaRender

extension WebGPURenderer {
  func renderAllIsolatedLayers(
    encoder: CommandEncoderHandle,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    try frame.layers.renderIsolated(isRendered: isLayerTargetRendered) {
      scope, targetID, target, rect, childRange throws(SerenaGPUError) in
      let targetW = clampedInt(rect.z, min: 1, max: target.width)
      let targetH = clampedInt(rect.w, min: 1, max: target.height)
      activeLayerPassCount &+= 1
      try encodeTargetRange(
        encoder: encoder,
        target: target,
        targetOrigin: SIMD2(rect.x, rect.y),
        targetSize: SIMD2(Float(targetW), Float(targetH)),
        range: childRange,
        scissor: PixelRect(x0: 0, y0: 0, x1: targetW, y1: targetH),
        clearTarget: true,
        clearColor: .zero,
        additive: scope.isAdditive,
        isMainTarget: false,
        frame: frame,
        ephemeralTextures: &ephemeralTextures,
        ephemeralBindGroups: &ephemeralBindGroups
      )
      let sigma = scope.effectiveBlurSigma
      if sigma > 0.05 {
        try encodeLayerGaussianBlur(
          encoder: encoder,
          target: target,
          width: targetW,
          height: targetH,
          sigma: sigma,
          isAdditive: scope.isAdditive,
          ephemeralTextures: &ephemeralTextures,
          ephemeralBindGroups: &ephemeralBindGroups
        )
      }
      markLayerTargetRendered(targetID, size: SIMD2(targetW, targetH))
    }
  }
}

extension WebGPURenderer {
  func encodeTargetRange(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    range: Range<Int>,
    scissor: PixelRect,
    clearTarget: Bool,
    clearColor: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let projValue =
      isMainTarget
      ? SIMD4<Float>.zero
      : SIMD4<Float>(targetOrigin.x, targetOrigin.y, targetSize.x, targetSize.y)
    let projSlice = try uniformArena.write(projValue)
    try frame.layers.encodeTarget(
      range: range, clear: clearTarget, instances: frame.instances,
      effects: frame.effects
    ) { step throws(SerenaGPUError) in
      switch step {
      case .draw(let subRange, let clear):
        try runTargetSubPass(
          encoder: encoder, target: target, targetSize: targetSize, scissor: scissor,
          subRange: subRange, clear: clear, clearColor: clearColor,
          projValue: projValue, projSlice: projSlice, additive: additive,
          isMainTarget: isMainTarget, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .blur(let cursor):
        try encodeBackdropBlurAndComposite(
          encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, backdropIndex: cursor, projectionSlice: projSlice, frame: frame,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .effect(let cursor, let payload):
        try encodeEffectWithBackdrop(
          encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, effectIndex: cursor, payload: payload, projection: projValue,
          frame: frame, ephemeralTextures: &ephemeralTextures,
          ephemeralBindGroups: &ephemeralBindGroups
        )
      }
    }
  }

  func runTargetSubPass(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    subRange: Range<Int>,
    clear: Bool,
    clearColor: SIMD4<Float>,
    projValue: SIMD4<Float>,
    projSlice: UniformSlice,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let loadOp = clear ? WGPULoadOp_Clear : WGPULoadOp_Load
    guard
      let pass = beginRenderPass(
        encoder: encoder, view: target.view, loadOp: loadOp, clearColor: clearColor)
    else {
      throw .deviceError("Failed to begin target render pass")
    }
    defer { endAndReleasePass(pass) }
    setPassViewport(
      pass: pass,
      width: clampedInt(targetSize.x, min: 1, max: target.width),
      height: clampedInt(targetSize.y, min: 1, max: target.height)
    )
    setPassScissor(
      pass: pass, rect: scissor, targetWidth: target.width, targetHeight: target.height)
    if !subRange.isEmpty {
      try drawRangeInsideActivePass(
        pass: pass, range: subRange, projection: projValue, projectionSlice: projSlice,
        additive: additive, isMainTarget: isMainTarget, frame: frame,
        ephemeralBindGroups: &ephemeralBindGroups
      )
    }
  }

  func drawRangeInsideActivePass(
    pass: RenderPassEncoderHandle,
    range: Range<Int>,
    projection: SIMD4<Float> = .zero,
    projectionSlice: UniformSlice,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    try frame.layers.encodeActivePass(
      range: range, instances: frame.instances, effects: frame.effects
    ) { draw throws(SerenaGPUError) in
      switch draw {
      case .external(let index, let id):
        guard let texture = resources.external[id]?.texture else { return }
        try drawPrimitiveRun(
          pass: pass, range: index..<(index + 1), glyphPage: 0, imagePage: 0,
          projectionSlice: projectionSlice, additive: additive, isMainTarget: isMainTarget,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups, external: texture)
      case .primitives(let range, let glyphPage, let imagePage):
        try drawPrimitiveRun(
          pass: pass, range: range, glyphPage: glyphPage, imagePage: imagePage,
          projectionSlice: projectionSlice, additive: additive, isMainTarget: isMainTarget,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .composite(let index, let texture, let isDstIn):
        try drawLayerComposite(
          pass: pass, compositeInstanceIndex: index, layerTexture: texture,
          projectionSlice: projectionSlice, additive: additive, isDstIn: isDstIn,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      case .effect(let index, let slot):
        try drawEffectInActivePass(
          pass: pass, effectIndex: index, payload: frame.effects[slot],
          backdropView: resources.dummyImageTexture.view,
          blurredView: resources.dummyImageTexture.view,
          backdropPlace: SIMD4(0.0, 0.0, 1.0, 1.0),
          projection: projection, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      }
    }
  }

  private func drawPrimitiveRun(
    pass: RenderPassEncoderHandle,
    range: Range<Int>,
    glyphPage: Int,
    imagePage: Int,
    projectionSlice: UniformSlice,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup],
    external: OwnedGPUTexture? = nil
  ) throws(SerenaGPUError) {
    guard !range.isEmpty && !frame.instances.isEmpty else { return }
    let blendMode: WebGPUBlendMode
    if additive {
      blendMode = .additive
    } else if frame.variant == .lcdDualSource && isMainTarget {
      blendMode = .dualSourceLCD
    } else {
      blendMode = .sourceOver
    }
    let effectiveVariant: ActiveUberVariant =
      (frame.variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : frame.variant
    let bg = try pipelines.makeUberBindGroup(
      outlineView: effectiveVariant == .classic ? nil : resources.activeOutlineView,
      globalsSlice: frame.globalsSlice,
      glyphView: resources.glyphView(at: glyphPage),
      imageView: external?.view ?? resources.imageView(at: imagePage),
      projectionSlice: projectionSlice
    )
    ephemeralBindGroups.append(bg)
    let spanPlan = PinnedSpanPlanner.plan(
      instances: frame.instances.span,
      range: range,
      pinnedAvailable: frame.pinnedEnabled && effectiveVariant == .windfoil && !additive,
      isMainFrameTarget: isMainTarget,
      isLCDDualSource: blendMode == .dualSourceLCD
    )
    let instBufSize = UInt64(frame.instanceBuffer.size)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetVertexBuffer(
        pass.opaque, 0, frame.instanceBuffer.buffer.opaque, 0, instBufSize)
    }
    switch spanPlan {
    case .singleUber(let fullRange):
      let pipe = try pipelines.uberPipeline(
        variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil,
        classicRectShadowRun: (useClassicRectShadowFastPath && isMainTarget)
          ? frame.instances.span.extracting(fullRange) : Span()
      )
      issueInstancedDraw(pass: pass, pipeline: pipe, range: fullRange)
    case .pinnedRuns(let runs):
      for run in runs {
        let pinnedKind: PrimitiveKind? =
          if case .pinned(let k) = run.pipeline { k } else { nil }
        let pipe = try pipelines.uberPipeline(
          variant: effectiveVariant, blendMode: blendMode, pinnedKind: pinnedKind)
        issueInstancedDraw(pass: pass, pipeline: pipe, range: run.range)
      }
    }
  }

  private func drawLayerComposite(
    pass: RenderPassEncoderHandle,
    compositeInstanceIndex: Int,
    layerTexture: OwnedGPUTexture,
    projectionSlice: UniformSlice,
    additive: Bool,
    isDstIn: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let effectiveVariant: ActiveUberVariant =
      frame.variant == .lcdDualSource ? .windfoil : frame.variant
    let bg = try pipelines.makeUberBindGroup(
      outlineView: effectiveVariant == .classic ? nil : resources.activeOutlineView,
      globalsSlice: frame.globalsSlice,
      glyphView: resources.dummyGlyphTexture.view,
      imageView: layerTexture.view,
      projectionSlice: projectionSlice
    )
    ephemeralBindGroups.append(bg)
    let blendMode: WebGPUBlendMode = isDstIn ? .dstIn : (additive ? .additive : .sourceOver)
    let pipe = try pipelines.uberPipeline(
      variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil)
    let instBufSize = UInt64(frame.instanceBuffer.size)
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetBindGroup(
        pass.opaque, 0, bg.bindGroup.opaque, 0, nil)
      unsafe context.procs.renderPassEncoderSetVertexBuffer(
        pass.opaque, 0, frame.instanceBuffer.buffer.opaque, 0, instBufSize)
    }
    issueInstancedDraw(
      pass: pass, pipeline: pipe, range: compositeInstanceIndex..<(compositeInstanceIndex + 1))
  }

  private func issueInstancedDraw(
    pass: RenderPassEncoderHandle,
    pipeline: RenderPipelineHandle,
    range: Range<Int>
  ) {
    guard !range.isEmpty else { return }
    withExtendedLifetime(context.libraryBox) {
      unsafe context.procs.renderPassEncoderSetPipeline(pass.opaque, pipeline.opaque)
      unsafe context.procs.renderPassEncoderDraw(
        pass.opaque, 4, UInt32(range.count), 0, UInt32(range.lowerBound))
    }
    activeDrawCallCount &+= 1
  }
}
