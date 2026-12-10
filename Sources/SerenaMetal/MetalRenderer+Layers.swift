import SerenaRef
import SerenaRender

internal struct MetalPreparedLayers {
  let scopeByBegin: [Int: Int]
  let compositeIndices: [Int: Int]
  let layerRects: [Int: SIMD4<Float>]
  let layerTextures: [Int: MetalOwnedTexture]
  let freshLayerScopes: Set<Int>
}

// MARK: - Isolated Layer Preparation & Rendering

extension MetalRenderer {
  internal func prepareIsolatedLayers(
    allInstances: inout [GPUInstance],
    layerPlan: MetalLayerPlan,
    viewportWidth: Int,
    viewportHeight: Int
  ) throws(MetalError) -> MetalPreparedLayers {
    var scopeByBegin: [Int: Int] = [:]
    var compositeIndices: [Int: Int] = [:]
    var layerRects: [Int: SIMD4<Float>] = [:]
    var layerTextures: [Int: MetalOwnedTexture] = [:]
    var freshLayerScopes: Set<Int> = []
    let maxDim = context.adapterInfo.maxTextureDimension2D
    let originalCount = allInstances.count

    for (arrayIdx, scope) in layerPlan.scopes.enumerated() {
      guard scope.beginIndex >= 0 && scope.beginIndex < originalCount,
        scope.endIndex >= scope.beginIndex && scope.endIndex <= originalCount
      else {
        continue
      }
      scopeByBegin[scope.beginIndex] = arrayIdx
      switch scope.disposition {
      case .render(let plannedRect, let targetID), .cached(let plannedRect, let targetID):
        let rect = computeLayerPixelRect(
          scope: scope,
          plannedRect: plannedRect,
          instances: allInstances,
          viewportWidth: viewportWidth,
          viewportHeight: viewportHeight,
          maxDim: maxDim
        )
        let texW = MetalLayerBounds.clampedInt(rect.z, min: 1, max: maxDim)
        let texH = MetalLayerBounds.clampedInt(rect.w, min: 1, max: maxDim)
        let (texture, isFresh) = try resources.ensureLayerTarget(
          targetID: targetID, width: texW, height: texH)
        if isFresh { freshLayerScopes.insert(scope.index) }
        var comp = allInstances[scope.beginIndex]
        if scope.isScaled, let scaleInfo = MetalLayerBounds.decodeLayerScale(comp) {
          let scaled = MetalLayerBounds.scaledLayerRect(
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
    return MetalPreparedLayers(
      scopeByBegin: scopeByBegin,
      compositeIndices: compositeIndices,
      layerRects: layerRects,
      layerTextures: layerTextures,
      freshLayerScopes: freshLayerScopes
    )
  }

  private func computeLayerPixelRect(
    scope: MetalLayerScope,
    plannedRect: SIMD4<Float>,
    instances: [GPUInstance],
    viewportWidth: Int,
    viewportHeight: Int,
    maxDim: Int
  ) -> SIMD4<Float> {
    let sigma =
      (scope.blurSigma.isFinite && scope.blurSigma > 0.0) ? min(scope.blurSigma, 256.0) : 0.0
    if sigma > 0.05 || scope.isTurned || scope.isScaled {
      let begin = instances[scope.beginIndex]
      let childStart = min(scope.beginIndex + 1, scope.endIndex)
      var edges = MetalLayerBounds.initialEdges(for: begin)
      if sigma <= 0.05 && plannedRect.z > 0.0 && plannedRect.w > 0.0 {
        edges = MetalLayerBounds.unionEdges(
          edges,
          SIMD4(
            plannedRect.x, plannedRect.y,
            plannedRect.x + plannedRect.z, plannedRect.y + plannedRect.w)
        )
      }
      var dstInSkipDepth = 0
      for idx in childStart..<scope.endIndex {
        let child = instances[idx]
        guard let kind = MetalPinnedPlanner.decodeKind(child) else { continue }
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
        if let b = MetalLayerBounds.primitiveEdges(child, kind: kind) {
          edges = MetalLayerBounds.unionEdges(edges, b)
        }
      }
      let pad: Float = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 1.0
      if edges.z > edges.x && edges.w > edges.y {
        let ox = (edges.x - pad).rounded(.down)
        let oy = (edges.y - pad).rounded(.down)
        let w = Float(
          MetalLayerBounds.clampedInt((edges.z + pad).rounded(.up) - ox, min: 1, max: maxDim))
        let h = Float(
          MetalLayerBounds.clampedInt((edges.w + pad).rounded(.up) - oy, min: 1, max: maxDim))
        return SIMD4(ox, oy, w, h)
      }
    }
    let ox = plannedRect.x.rounded(.down)
    let oy = plannedRect.y.rounded(.down)
    let rawX1 = (plannedRect.x + plannedRect.z).rounded(.up)
    let rawY1 = (plannedRect.y + plannedRect.w).rounded(.up)
    let x1 = scope.parentIndex == nil ? min(rawX1, Float(viewportWidth)) : rawX1
    let y1 = scope.parentIndex == nil ? min(rawY1, Float(viewportHeight)) : rawY1
    let w = Float(MetalLayerBounds.clampedInt(max(x1 - ox, 1.0), min: 1, max: maxDim))
    let h = Float(MetalLayerBounds.clampedInt(max(y1 - oy, 1.0), min: 1, max: maxDim))
    return SIMD4(ox, oy, w, h)
  }

  internal func renderAllIsolatedLayers(
    cmd: MetalCommandBuffer,
    frame: MetalFrameContext,
    originalCount: Int
  ) throws(MetalError) {
    let ordered = frame.layerPlan.scopes.sorted { lhs, rhs in
      if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
      return lhs.index < rhs.index
    }
    for scope in ordered {
      let targetID: UInt64
      let isCachedHit: Bool
      switch scope.disposition {
      case .render(_, let id):
        targetID = id
        isCachedHit = false
      case .cached(_, let id):
        targetID = id
        isCachedHit =
          scope.isCached && isLayerTargetRendered(id)
          && !frame.freshLayerScopes.contains(scope.index)
      case .inline, .skip:
        continue
      }
      if isCachedHit { continue }
      guard let target = frame.layerTextures[scope.index],
        let rect = frame.layerRects[scope.index]
      else {
        continue
      }
      let targetW = MetalLayerBounds.clampedInt(rect.z, min: 1, max: target.width)
      let targetH = MetalLayerBounds.clampedInt(rect.w, min: 1, max: target.height)
      let childStart = min(scope.beginIndex + 1, min(scope.endIndex, originalCount))
      let childEnd = min(scope.endIndex, originalCount)
      activeLayerPassCount &+= 1
      try encodeTargetRange(
        cmd: cmd,
        target: target,
        targetOrigin: SIMD2(rect.x, rect.y),
        targetSize: SIMD2(Float(targetW), Float(targetH)),
        range: childStart..<childEnd,
        scissor: PixelRect(x0: 0, y0: 0, x1: targetW, y1: targetH),
        clearTarget: true,
        clearColor: .zero,
        additive: scope.isAdditive,
        isMainTarget: false,
        frame: frame
      )
      let sigma =
        (scope.blurSigma.isFinite && scope.blurSigma > 0.0) ? min(scope.blurSigma, 256.0) : 0.0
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
      markLayerTargetRendered(targetID)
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
  ) throws(MetalError) {
    let projection =
      isMainTarget
      ? SIMD4<Float>.zero
      : SIMD4<Float>(targetOrigin.x, targetOrigin.y, targetSize.x, targetSize.y)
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
      let cursorKind = MetalPinnedPlanner.decodeKind(frame.instances[cursor])
      if cursorKind == .backdropBlur {
        if segmentStart < cursor || needClear {
          try runTargetSubPass(
            cmd: cmd, target: target, targetSize: targetSize, scissor: scissor,
            subRange: segmentStart..<cursor, clear: needClear, clearColor: clearColor,
            projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
          )
          needClear = false
        }
        try encodeBackdropBlurAndComposite(
          cmd: cmd, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, backdropIndex: cursor, projection: projection, frame: frame
        )
        cursor += 1
        segmentStart = cursor
        continue
      }
      if cursorKind == .effect,
        let payload = decodeEffectPayload(at: cursor, frame: frame),
        payload.needsBackdrop
      {
        if segmentStart < cursor || needClear {
          try runTargetSubPass(
            cmd: cmd, target: target, targetSize: targetSize, scissor: scissor,
            subRange: segmentStart..<cursor, clear: needClear, clearColor: clearColor,
            projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
          )
          needClear = false
        }
        try encodeEffectWithBackdrop(
          cmd: cmd, target: target, targetOrigin: targetOrigin, targetSize: targetSize,
          scissor: scissor, effectIndex: cursor, payload: payload,
          projection: projection, frame: frame
        )
        cursor += 1
        segmentStart = cursor
        continue
      }
      cursor += 1
    }
    if segmentStart < hi || needClear {
      try runTargetSubPass(
        cmd: cmd, target: target, targetSize: targetSize, scissor: scissor,
        subRange: segmentStart..<hi, clear: needClear, clearColor: clearColor,
        projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
      )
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
  ) throws(MetalError) {
    let enc = try cmd.beginRenderPass(target: target, loadClear: clear, clearColor: clearColor)
    defer { enc.end() }
    enc.setViewport(
      width: MetalLayerBounds.clampedInt(targetSize.x, min: 1, max: target.width),
      height: MetalLayerBounds.clampedInt(targetSize.y, min: 1, max: target.height)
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
  ) throws(MetalError) {
    let lo = min(max(range.lowerBound, 0), frame.instances.count)
    let hi = min(max(range.upperBound, lo), frame.instances.count)
    var cursor = lo
    var runStart: Int?
    var runGlyphPage: Int?
    var runImagePage: Int?

    func flushRun(upTo end: Int) throws(MetalError) {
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
        enc: enc, range: start..<end, glyphPage: gPage, imagePage: iPage,
        projection: projection, additive: additive, isMainTarget: isMainTarget, frame: frame
      )
    }

    while cursor < hi {
      if let scopeIdx = frame.scopeByBegin[cursor] {
        try flushRun(upTo: cursor)
        cursor = try compositeScopeIfNeeded(
          enc: enc, scope: frame.layerPlan.scopes[scopeIdx], cursor: cursor, hi: hi,
          projection: projection, additive: additive, frame: frame
        )
        continue
      }
      let inst = frame.instances[cursor]
      let kind = MetalPinnedPlanner.decodeKind(inst)
      if kind == .layer || kind == .layerEnd || kind == .backdropBlur {
        try flushRun(upTo: cursor)
        cursor += 1
        continue
      }
      if kind == .effect {
        try flushRun(upTo: cursor)
        if let payload = decodeEffectPayload(at: cursor, frame: frame), !payload.needsBackdrop {
          try drawEffectInActivePass(
            enc: enc, effectIndex: cursor, payload: payload,
            backdrop: resources.dummyImageTexture, blurred: resources.dummyImageTexture,
            backdropPlace: SIMD4(0.0, 0.0, 1.0, 1.0), projection: projection, frame: frame
          )
        }
        cursor += 1
        continue
      }
      let neededGlyph: Int? =
        (kind == .glyph && inst.radii.w <= 0.0)
        ? MetalLayerBounds.clampedInt(inst.params.z, min: -1, max: 1_000_000) : nil
      let neededImage: Int? =
        (kind == .image)
        ? MetalLayerBounds.clampedInt(inst.params.x, min: -1, max: 1_000_000) : nil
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
    enc: MetalRenderEncoder,
    scope: MetalLayerScope,
    cursor: Int,
    hi: Int,
    projection: SIMD4<Float>,
    additive: Bool,
    frame: MetalFrameContext
  ) throws(MetalError) -> Int {
    switch scope.disposition {
    case .render, .cached:
      if let compIdx = frame.compositeIndices[scope.index],
        let layerTex = frame.layerTextures[scope.index]
      {
        try drawLayerComposite(
          enc: enc, compositeInstanceIndex: compIdx, layerTexture: layerTex,
          projection: projection, additive: additive, isDstIn: scope.isDstIn, frame: frame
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
    enc: MetalRenderEncoder,
    range: Range<Int>,
    glyphPage: Int,
    imagePage: Int,
    projection: SIMD4<Float>,
    additive: Bool,
    isMainTarget: Bool,
    frame: MetalFrameContext
  ) throws(MetalError) {
    let blendMode: MetalBlendMode
    if additive {
      blendMode = .additive
    } else if frame.variant == .lcdDualSource && isMainTarget {
      blendMode = .dualSourceLCD
    } else {
      blendMode = .sourceOver
    }
    let effectiveVariant: MetalUberVariant =
      (frame.variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : frame.variant

    bindUberResources(
      enc: enc,
      frame: frame,
      projection: projection,
      glyphTexture: resources.glyphTexture(at: glyphPage),
      imageTexture: resources.imageTexture(at: imagePage)
    )
    let spanPlan = MetalPinnedPlanner.plan(
      instances: frame.instances,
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
        let pipe = try context.pipelines.uberPipeline(
          variant: effectiveVariant, blendMode: blendMode, pinnedKind: run.kind)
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
  ) throws(MetalError) {
    let effectiveVariant: MetalUberVariant =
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
