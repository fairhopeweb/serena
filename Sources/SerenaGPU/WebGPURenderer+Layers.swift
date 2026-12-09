internal import CWebGPU
import SerenaRef
import SerenaRender

internal struct PreparedLayers {
  let scopeByBegin: [Int: Int]
  let compositeIndices: [Int: Int]
  let layerRects: [Int: SIMD4<Float>]
  let layerTextures: [Int: OwnedGPUTexture]
  let freshLayerScopes: Set<Int>
}

extension WebGPURenderer {
  func prepareIsolatedLayers(
    allInstances: inout [GPUInstance],
    layerPlan: LayerFramePlan,
    viewportWidth: Int,
    viewportHeight: Int
  ) throws(SerenaGPUError) -> PreparedLayers {
    var scopeByBegin: [Int: Int] = [:]
    var compositeIndices: [Int: Int] = [:]
    var layerRects: [Int: SIMD4<Float>] = [:]
    var layerTextures: [Int: OwnedGPUTexture] = [:]
    var freshLayerScopes: Set<Int> = []
    let maxDim = context.maxTextureDimension2D

    for scope in layerPlan.scopes {
      scopeByBegin[scope.beginIndex] = scope.index
      switch scope.disposition {
      case .render(let plannedRect, let targetID, _), .cached(let plannedRect, let targetID, _):
        let rect = computeLayerPixelRect(
          scope: scope,
          plannedRect: plannedRect,
          instances: allInstances,
          viewportWidth: viewportWidth,
          viewportHeight: viewportHeight,
          maxDim: maxDim
        )
        let texW = clampedInt(rect.z, min: 1, max: maxDim)
        let texH = clampedInt(rect.w, min: 1, max: maxDim)
        let (texture, isFresh) = try resources.ensureLayerTarget(
          targetID: targetID, width: texW, height: texH)
        if isFresh { freshLayerScopes.insert(scope.index) }
        var comp = allInstances[scope.beginIndex]
        if scope.isScaled, let scaleInfo = LayerPlanner.decodeLayerScale(comp) {
          let scaled = LayerPlanner.scaledLayerRect(
            src: rect, pivot: scaleInfo.pivot, scale: scaleInfo.scale)
          comp.rect = scaled.dst
          comp.uv = SIMD4(
            scaled.flipX ? -1.0 : 0.0,
            scaled.flipY ? -1.0 : 0.0,
            rect.z,
            rect.w
          )
        } else {
          comp.rect = rect
          comp.uv = .zero
        }
        let compIndex = allInstances.count
        allInstances.append(comp)
        compositeIndices[scope.index] = compIndex
        layerRects[scope.index] = rect
        layerTextures[scope.index] = texture
      case .inline, .skip:
        break
      }
    }
    return PreparedLayers(
      scopeByBegin: scopeByBegin,
      compositeIndices: compositeIndices,
      layerRects: layerRects,
      layerTextures: layerTextures,
      freshLayerScopes: freshLayerScopes
    )
  }

  private func computeLayerPixelRect(
    scope: PlannedLayerScope,
    plannedRect: SIMD4<Float>,
    instances: [GPUInstance],
    viewportWidth: Int,
    viewportHeight: Int,
    maxDim: Int
  ) -> SIMD4<Float> {
    if scope.blurSigma > 0.05 || scope.isTurned || scope.isScaled {
      let begin = instances[scope.beginIndex]
      let childStart = min(scope.beginIndex + 1, scope.endIndex)
      var edges = LayerPlanner.initialEdges(for: begin)
      if scope.blurSigma <= 0.05 && plannedRect.z > 0.0 && plannedRect.w > 0.0 {
        edges = LayerPlanner.unionEdges(
          edges,
          SIMD4(
            plannedRect.x, plannedRect.y,
            plannedRect.x + plannedRect.z, plannedRect.y + plannedRect.w)
        )
      }
      var dstInSkipDepth = 0
      for idx in childStart..<scope.endIndex {
        let child = instances[idx]
        guard let kind = PinnedSpanPlanner.decodeKind(child) else { continue }
        if kind == .layer {
          if dstInSkipDepth > 0 || child.params.x == 2.0 {
            dstInSkipDepth += 1
            continue
          }
        } else if kind == .layerEnd {
          if dstInSkipDepth > 0 { dstInSkipDepth -= 1 }
          continue
        }
        if dstInSkipDepth > 0 { continue }
        if let b = LayerPlanner.primitiveEdges(child, kind: kind) {
          edges = LayerPlanner.unionEdges(edges, b)
        }
      }
      let pad: Float = scope.blurSigma > 0.05 ? (scope.blurSigma * 3.0).rounded(.up) + 1.0 : 1.0
      if edges.z > edges.x && edges.w > edges.y {
        let ox = (edges.x - pad).rounded(.down)
        let oy = (edges.y - pad).rounded(.down)
        let w = Float(clampedInt((edges.z + pad).rounded(.up) - ox, min: 1, max: maxDim))
        let h = Float(clampedInt((edges.w + pad).rounded(.up) - oy, min: 1, max: maxDim))
        return SIMD4(ox, oy, w, h)
      }
    }
    let ox = plannedRect.x.rounded(.down)
    let oy = plannedRect.y.rounded(.down)
    let rawX1 = (plannedRect.x + plannedRect.z).rounded(.up)
    let rawY1 = (plannedRect.y + plannedRect.w).rounded(.up)
    let x1 = scope.parentIndex == nil ? min(rawX1, Float(viewportWidth)) : rawX1
    let y1 = scope.parentIndex == nil ? min(rawY1, Float(viewportHeight)) : rawY1
    let w = Float(clampedInt(max(x1 - ox, 1.0), min: 1, max: maxDim))
    let h = Float(clampedInt(max(y1 - oy, 1.0), min: 1, max: maxDim))
    return SIMD4(ox, oy, w, h)
  }

  func renderAllIsolatedLayers(
    encoder: CommandEncoderHandle,
    frame: FrameRenderContext,
    originalCount: Int,
    ephemeralTextures: inout [OwnedGPUTexture],
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let ordered = frame.layerPlan.scopes.sorted { lhs, rhs in
      if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
      return lhs.index < rhs.index
    }
    for scope in ordered {
      let targetID: UInt64
      let isCachedHit: Bool
      switch scope.disposition {
      case .render(_, let id, _):
        targetID = id
        isCachedHit = false
      case .cached(_, let id, _):
        targetID = id
        isCachedHit = !frame.freshLayerScopes.contains(scope.index) && isLayerTargetRendered(id)
      case .inline, .skip:
        continue
      }
      if isCachedHit { continue }
      guard let target = frame.layerTextures[scope.index],
        let rect = frame.layerRects[scope.index]
      else {
        continue
      }
      let targetW = clampedInt(rect.z, min: 1, max: target.width)
      let targetH = clampedInt(rect.w, min: 1, max: target.height)
      let childStart = min(scope.beginIndex + 1, min(scope.endIndex, originalCount))
      let childEnd = min(scope.endIndex, originalCount)
      activeLayerPassCount &+= 1
      try encodeTargetRange(
        encoder: encoder,
        target: target,
        targetOrigin: SIMD2(rect.x, rect.y),
        targetSize: SIMD2(Float(targetW), Float(targetH)),
        range: childStart..<childEnd,
        scissor: PixelRect(x0: 0, y0: 0, x1: targetW, y1: targetH),
        clearTarget: true,
        clearColor: .zero,
        additive: scope.isAdditive,
        isMainTarget: false,
        frame: frame,
        ephemeralTextures: &ephemeralTextures,
        ephemeralBindGroups: &ephemeralBindGroups
      )
      if scope.blurSigma > 0.05 {
        try encodeLayerGaussianBlur(
          encoder: encoder,
          target: target,
          width: targetW,
          height: targetH,
          sigma: scope.blurSigma,
          isAdditive: scope.isAdditive,
          ephemeralTextures: &ephemeralTextures,
          ephemeralBindGroups: &ephemeralBindGroups
        )
      }
      markLayerTargetRendered(targetID)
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
    let lo = min(max(range.lowerBound, 0), frame.instances.count)
    let hi = min(max(range.upperBound, lo), frame.instances.count)
    var needClear = clearTarget
    var cursor = lo
    var segmentStart = lo

    while cursor < hi {
      if let scopeIdx = frame.scopeByBegin[cursor] {
        let scope = frame.layerPlan.scopes[scopeIdx]
        cursor = scope.disposition == .inline ? (cursor + 1) : min(scope.endIndex + 1, hi)
        continue
      }
      if PinnedSpanPlanner.decodeKind(frame.instances[cursor]) == .backdropBlur {
        if segmentStart < cursor || needClear {
          try runTargetSubPass(
            encoder: encoder, target: target, targetSize: targetSize, scissor: scissor,
            subRange: segmentStart..<cursor, clear: needClear, clearColor: clearColor,
            projSlice: projSlice, additive: additive, isMainTarget: isMainTarget,
            frame: frame, ephemeralBindGroups: &ephemeralBindGroups
          )
          needClear = false
        }
        try encodeBackdropBlurAndComposite(
          encoder: encoder, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, backdropIndex: cursor, projectionSlice: projSlice, frame: frame,
          ephemeralTextures: &ephemeralTextures, ephemeralBindGroups: &ephemeralBindGroups
        )
        cursor += 1
        segmentStart = cursor
        continue
      }
      cursor += 1
    }
    if segmentStart < hi || needClear {
      try runTargetSubPass(
        encoder: encoder, target: target, targetSize: targetSize, scissor: scissor,
        subRange: segmentStart..<hi, clear: needClear, clearColor: clearColor,
        projSlice: projSlice, additive: additive, isMainTarget: isMainTarget,
        frame: frame, ephemeralBindGroups: &ephemeralBindGroups
      )
    }
  }

  private func runTargetSubPass(
    encoder: CommandEncoderHandle,
    target: OwnedGPUTexture,
    targetSize: SIMD2<Float>,
    scissor: PixelRect,
    subRange: Range<Int>,
    clear: Bool,
    clearColor: SIMD4<Float>,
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
        pass: pass, range: subRange, projectionSlice: projSlice, additive: additive,
        isMainTarget: isMainTarget, frame: frame, ephemeralBindGroups: &ephemeralBindGroups
      )
    }
  }

  func drawRangeInsideActivePass(
    pass: RenderPassEncoderHandle,
    range: Range<Int>,
    projectionSlice: UniformSlice,
    additive: Bool,
    isMainTarget: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) {
    let lo = min(max(range.lowerBound, 0), frame.instances.count)
    let hi = min(max(range.upperBound, lo), frame.instances.count)
    var cursor = lo
    var runStart: Int?
    var runGlyphPage: Int?
    var runImagePage: Int?

    func flushRun(upTo end: Int) throws(SerenaGPUError) {
      guard let start = runStart, start < end else {
        runStart = nil
        return
      }
      let gPage = runGlyphPage ?? 0
      let iPage = runImagePage ?? 0
      runStart = nil
      runGlyphPage = nil
      runImagePage = nil
      try drawPrimitiveRun(
        pass: pass, range: start..<end, glyphPage: gPage, imagePage: iPage,
        projectionSlice: projectionSlice, additive: additive, isMainTarget: isMainTarget,
        frame: frame, ephemeralBindGroups: &ephemeralBindGroups
      )
    }

    while cursor < hi {
      if let scopeIdx = frame.scopeByBegin[cursor] {
        try flushRun(upTo: cursor)
        cursor = try compositeScopeIfNeeded(
          pass: pass, scope: frame.layerPlan.scopes[scopeIdx], cursor: cursor, hi: hi,
          projectionSlice: projectionSlice, additive: additive, frame: frame,
          ephemeralBindGroups: &ephemeralBindGroups
        )
        continue
      }
      let inst = frame.instances[cursor]
      let kind = PinnedSpanPlanner.decodeKind(inst)
      if kind == .layerEnd || kind == .backdropBlur || kind == .effect {
        try flushRun(upTo: cursor)
        cursor += 1
        continue
      }
      let neededGlyph: Int? =
        (kind == .glyph && inst.radii.w <= 0.0)
        ? clampedInt(inst.params.z, min: -1, max: 1_000_000) : nil
      let neededImage: Int? =
        (kind == .image) ? clampedInt(inst.params.x, min: -1, max: 1_000_000) : nil
      if runStart != nil {
        let glyphConflict = neededGlyph != nil && runGlyphPage != nil && neededGlyph != runGlyphPage
        let imageConflict = neededImage != nil && runImagePage != nil && neededImage != runImagePage
        if glyphConflict || imageConflict { try flushRun(upTo: cursor) }
      }
      if runStart == nil { runStart = cursor }
      if let g = neededGlyph { runGlyphPage = g }
      if let img = neededImage { runImagePage = img }
      cursor += 1
    }
    try flushRun(upTo: hi)
  }

  private func compositeScopeIfNeeded(
    pass: RenderPassEncoderHandle,
    scope: PlannedLayerScope,
    cursor: Int,
    hi: Int,
    projectionSlice: UniformSlice,
    additive: Bool,
    frame: FrameRenderContext,
    ephemeralBindGroups: inout [OwnedBindGroup]
  ) throws(SerenaGPUError) -> Int {
    switch scope.disposition {
    case .render, .cached:
      if let compIdx = frame.compositeIndices[scope.index],
        let layerTex = frame.layerTextures[scope.index]
      {
        try drawLayerComposite(
          pass: pass, compositeInstanceIndex: compIdx, layerTexture: layerTex,
          projectionSlice: projectionSlice, additive: additive, isDstIn: scope.isDstIn,
          frame: frame, ephemeralBindGroups: &ephemeralBindGroups
        )
      }
      return min(scope.endIndex + 1, hi)
    case .skip:
      return min(scope.endIndex + 1, hi)
    case .inline:
      return cursor + 1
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
    ephemeralBindGroups: inout [OwnedBindGroup]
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
    let bg = try makeUberBindGroup(
      variant: effectiveVariant,
      globalsSlice: frame.globalsSlice,
      glyphView: resources.glyphView(at: glyphPage),
      imageView: resources.imageView(at: imagePage),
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
        variant: effectiveVariant, blendMode: blendMode, pinnedKind: nil)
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
    let bg = try makeUberBindGroup(
      variant: effectiveVariant,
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
