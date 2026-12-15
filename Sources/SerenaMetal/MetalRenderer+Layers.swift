internal import SerenaRender

extension MetalRenderer {
  internal func renderAllIsolatedLayers(
    cmd: MetalCommandBuffer,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    try frame.layers.renderIsolated(isRendered: isLayerTargetRendered) {
      scope, targetID, target, rect, childRange throws(SerenaGPUError) in
      let targetW = clampedInt(rect.z, min: 1, max: target.width)
      let targetH = clampedInt(rect.w, min: 1, max: target.height)
      activeLayerPassCount &+= 1
      try encodeTargetRange(
        cmd: cmd,
        target: target,
        targetOrigin: SIMD2(rect.x, rect.y),
        targetSize: SIMD2(Float(targetW), Float(targetH)),
        range: childRange,
        scissor: PixelRect(x0: 0, y0: 0, x1: targetW, y1: targetH),
        clearTarget: true,
        clearColor: .zero,
        additive: scope.isAdditive,
        isMainTarget: false,
        frame: frame
      )
      let sigma = scope.effectiveBlurSigma
      if sigma > 0.05 {
        try encodeLayerGaussianBlur(
          cmd: cmd,
          target: target,
          width: targetW,
          height: targetH,
          sigma: sigma,
          isAdditive: scope.isAdditive
        )
      }
      markLayerTargetRendered(targetID, size: SIMD2(targetW, targetH))
    }
  }
}

// MARK: - Target Range & Instance Stream Encoding

extension MetalRenderer {
  internal func encodeTargetRange(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    targetOrigin: SIMD2<Float>,
    targetSize: SIMD2<Float>,
    range: Range<Int>,
    scissor: PixelRect,
    clearTarget: Bool,
    clearColor: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    let projection =
      isMainTarget
      ? SIMD4<Float>.zero
      : SIMD4<Float>(targetOrigin.x, targetOrigin.y, targetSize.x, targetSize.y)
    try frame.layers.encodeTarget(
      range: range, clear: clearTarget, instances: frame.instances,
      effects: frame.effects
    ) { step throws(SerenaGPUError) in
      switch step {
      case .draw(let subRange, let clear):
        try runTargetSubPass(
          cmd: cmd, target: target, targetSize: targetSize, scissor: scissor,
          subRange: subRange, clear: clear, clearColor: clearColor,
          projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
        )
      case .blur(let cursor):
        try encodeBackdropBlurAndComposite(
          cmd: cmd, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, backdropIndex: cursor, projection: projection, frame: frame
        )
      case .effect(let cursor, let payload):
        try encodeEffectWithBackdrop(
          cmd: cmd, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, effectIndex: cursor, payload: payload,
          projection: projection, frame: frame
        )
      }
    }
  }

  private func runTargetSubPass(
    cmd: MetalCommandBuffer,
    target: MetalOwnedTexture,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    subRange: Range<Int>,
    clear: Bool,
    clearColor: SIMD4<Float>,
    projection: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    let enc = try cmd.beginRenderPass(target: target, loadClear: clear, clearColor: clearColor)
    defer { enc.end() }
    enc.setViewport(
      width: clampedInt(targetSize.x, min: 1, max: target.width),
      height: clampedInt(targetSize.y, min: 1, max: target.height)
    )
    enc.setScissor(
      x: scissor.x0, y: scissor.y0, width: scissor.width, height: scissor.height,
      targetWidth: target.width, targetHeight: target.height
    )
    if !subRange.isEmpty {
      try encodeInstanceRange(
        enc: enc, range: subRange, projection: projection, additive: additive,
        isMainTarget: isMainTarget, frame: frame
      )
    }
  }

  internal func encodeInstanceRange(
    enc: MetalRenderEncoder,
    range: Range<Int>,
    projection: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    try frame.layers.encodeActivePass(
      range: range, instances: frame.instances, effects: frame.effects
    ) { draw throws(SerenaGPUError) in
      switch draw {
      case .external(let index, let id):
        guard let texture = resources.external[id]?.active else { return }
        try drawPrimitiveRun(
          enc: enc, range: index..<(index + 1), glyphPage: 0, imagePage: 0,
          projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame,
          external: texture)
      case .primitives(let range, let glyphPage, let imagePage):
        try drawPrimitiveRun(
          enc: enc, range: range, glyphPage: glyphPage, imagePage: imagePage,
          projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
        )
      case .composite(let index, let texture, let isDstIn):
        try drawLayerComposite(
          enc: enc, compositeInstanceIndex: index, layerTexture: texture,
          projection: projection, additive: additive, isDstIn: isDstIn, frame: frame
        )
      case .effect(let index, let slot):
        try drawEffectInActivePass(
          enc: enc, effectIndex: index, payload: frame.effects[slot],
          backdrop: resources.dummyImageTexture, blurred: resources.dummyImageTexture,
          backdropPlace: SIMD4(0.0, 0.0, 1.0, 1.0), projection: projection, frame: frame
        )
      }
    }
  }

  private func drawPrimitiveRun(
    enc: MetalRenderEncoder,
    range: Range<Int>,
    glyphPage: Int,
    imagePage: Int,
    projection: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: MetalFrameContext,
    external: MetalOwnedTexture? = nil
  ) throws(SerenaGPUError) {
    let blendMode: MetalBlendMode
    if additive {
      blendMode = .additive
    } else if frame.variant == .lcdDualSource && isMainTarget {
      blendMode = .dualSourceLCD
    } else {
      blendMode = .sourceOver
    }
    let effectiveVariant: ActiveUberVariant =
      (frame.variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : frame.variant

    bindUberResources(
      enc: enc,
      frame: frame,
      projection: projection,
      glyphTexture: resources.glyphTexture(at: glyphPage),
      imageTexture: external ?? resources.imageTexture(at: imagePage)
    )
    let spanPlan = PinnedSpanPlanner.plan(
      instances: frame.instances.span,
      range: range,
      pinnedAvailable: frame.pinnedEnabled && effectiveVariant != .lcdDualSource && !additive,
      isMainFrameTarget: isMainTarget,
      isLCDDualSource: blendMode == .dualSourceLCD
    )
    switch spanPlan {
    case .singleUber(let fullRange):
      let pipe = try context.pipelines.uberPipeline(
        variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil)
      issueInstancedDraw(enc: enc, pipeline: pipe, range: fullRange)
    case .pinnedRuns(let runs):
      for run in runs {
        let pinnedKind: PrimitiveKind? =
          switch run.pipeline {
          case .generalUber: nil
          case .pinned(let kind): kind
          }
        let pipe = try context.pipelines.uberPipeline(
          variant: effectiveVariant, blendMode: blendMode, pinnedKind: pinnedKind)
        issueInstancedDraw(enc: enc, pipeline: pipe, range: run.range)
      }
    }
  }

  private func drawLayerComposite(
    enc: MetalRenderEncoder,
    compositeInstanceIndex: Int,
    layerTexture: MetalOwnedTexture,
    projection: SIMD4<Float>,
    additive: Bool,
    isDstIn: Bool,
    frame: MetalFrameContext
  ) throws(SerenaGPUError) {
    let effectiveVariant: ActiveUberVariant =
      frame.variant == .lcdDualSource ? .windfoil : frame.variant
    let blendMode: MetalBlendMode = isDstIn ? .dstIn : (additive ? .additive : .sourceOver)
    let pipe = try context.pipelines.uberPipeline(
      variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil)
    bindUberResources(
      enc: enc,
      frame: frame,
      projection: projection,
      glyphTexture: resources.dummyGlyphTexture,
      imageTexture: layerTexture
    )
    issueInstancedDraw(
      enc: enc, pipeline: pipe, range: compositeInstanceIndex..<(compositeInstanceIndex + 1))
  }

  private func bindUberResources(
    enc: MetalRenderEncoder,
    frame: MetalFrameContext,
    projection: SIMD4<Float>,
    glyphTexture: MetalOwnedTexture,
    imageTexture: MetalOwnedTexture
  ) {
    enc.setVertexBytes(frame.globals, index: 0)
    enc.setVertexBuffer(frame.instanceBuffer, offset: 0, index: 1)
    enc.setVertexBytes(projection, index: 2)
    enc.setFragmentBytes(frame.globals, index: 0)
    enc.setFragmentBytes(projection, index: 2)
    enc.setFragmentTexture(glyphTexture, index: 0)
    enc.setFragmentTexture(imageTexture, index: 1)
    enc.setFragmentTexture(resources.activeOutlineTexture, index: 2)
    enc.setFragmentSampler(context.linearSampler, index: 0)
  }

  private func issueInstancedDraw(
    enc: MetalRenderEncoder,
    pipeline: MetalRenderPipeline,
    range: Range<Int>
  ) {
    guard !range.isEmpty else { return }
    enc.setPipeline(pipeline)
    enc.draw(
      primitive: .triangleStrip,
      vertexStart: 0,
      vertexCount: 4,
      instanceCount: range.count,
      baseInstance: range.lowerBound
    )
    activeDrawCallCount &+= 1
  }
}
