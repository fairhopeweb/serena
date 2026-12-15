import SerenaRender

@testable import SerenaRef

extension PixelBlameEvaluator {
  internal mutating func evaluateBackdropBlur(
    index: Int,
    instance: GPUInstance,
    depth: Int,
    stack: inout [BlameLayerScratch]
  ) {
    let bounds = TilePlanner.computeBounds(
      for: instance, kind: .backdropBlur, origin: .zero, viewportRect: viewportRect
    )
    guard !bounds.isEmpty && instance.fill.w > 0.0 else { return }
    guard backdropCursor < backdrops.count else { return }
    let backdrop = backdrops[backdropCursor]
    backdropCursor += 1

    guard instance.rect.z > 0.0 && instance.rect.w > 0.0 else { return }
    let half = SIMD2(instance.rect.z * 0.5, instance.rect.w * 0.5)
    let local = SIMD2(point.x - instance.rect.x - half.x, point.y - instance.rect.y - half.y)
    let shapeCov =
      UberSDF.clamp01(0.5 - UberSDF.sdRounded(point: local, half: half, radii: instance.radii))
      * UberSDF.clamp01(instance.fill.w)
    if shapeCov <= 0.0 { return }

    let sampled = backdrop.buffer.sampleBilinearPixel(
      x: point.x - backdrop.origin.x - 0.5,
      y: point.y - backdrop.origin.y - 0.5,
      clampToEdge: true
    )
    let unclipped = sampled * shapeCov
    if unclipped == .zero { return }

    let clip = ClipEvaluator(clip: instance.clip, fade: instance.fade, fadeStops: fadeStops)
    let clipAlpha = clip.alpha(at: point)
    let clipped = clipAlpha > 0.0 ? (unclipped * clipAlpha) : .zero
    contributions.append(
      PixelBlameContribution(
        instanceIndex: index,
        kind: .backdropBlur,
        layerDepth: depth,
        sourceAlpha: UberSDF.clamp01(unclipped.w),
        effectiveAlpha: UberSDF.clamp01(clipped.w),
        sourceLinear: unclipped,
        provenanceID: provenanceID(for: index),
        wasClipped: clipAlpha < 1.0 - 1e-5
      )
    )
    if clipAlpha > 0.0 {
      emitColor(clipped, stack: &stack)
    }
  }

  internal mutating func evaluateEffect(
    index: Int,
    instance: GPUInstance,
    depth: Int,
    allowBackdropEffects: Bool,
    stack: inout [BlameLayerScratch]
  ) {
    guard let payload = TilePlanner.decodeEffectPayload(instance, in: resources.effectPayloads)
    else {
      return
    }
    guard payload.timing.w.isFinite && payload.timing.w > 0.0 else { return }
    let bounds = TilePlanner.computeEffectBounds(
      payload: payload, instance: instance, origin: .zero, viewportRect: viewportRect
    )
    guard !bounds.isEmpty else { return }
    var effBackdrop: PreparedEffectBackdrop?
    if payload.needsBackdrop {
      guard allowBackdropEffects else { return }
      if effectBackdropCursor < effectBackdrops.count {
        effBackdrop = effectBackdrops[effectBackdropCursor]
        effectBackdropCursor += 1
      }
    }
    guard x >= bounds.x0 && x < bounds.x1 && y >= bounds.y0 && y < bounds.y1 else { return }

    let unclipped = EffectEvaluator.evaluate(
      payload: payload, at: point, backdrop: effBackdrop, resources: resources
    )
    if unclipped == .zero { return }

    let clip = ClipEvaluator(clip: payload.clip, fade: instance.fade, fadeStops: fadeStops)
    let clipAlpha = clip.alpha(at: point)
    let clipped = clipAlpha > 0.0 ? (unclipped * clipAlpha) : .zero
    contributions.append(
      PixelBlameContribution(
        instanceIndex: index,
        kind: .effect,
        layerDepth: depth,
        sourceAlpha: UberSDF.clamp01(unclipped.w),
        effectiveAlpha: UberSDF.clamp01(clipped.w),
        sourceLinear: unclipped,
        provenanceID: provenanceID(for: index),
        wasClipped: clipAlpha < 1.0 - 1e-5
      )
    )
    if clipAlpha > 0.0 {
      emitColor(clipped, stack: &stack)
    }
  }

  internal mutating func evaluateIsolatedLayer(
    beginIndex: Int,
    begin: GPUInstance,
    childRange: Range<Int>,
    children: [GPUInstance],
    depth: Int,
    stack: inout [BlameLayerScratch]
  ) {
    let mode = begin.layerBlendMode
    if mode != .destinationIn && !(begin.fill.w.isFinite && begin.fill.w > 0.0 && !children.isEmpty)
    {
      return
    }
    if needsPrerenderedLayer(begin: begin, children: children) {
      evaluatePrerenderedLayer(
        beginIndex: beginIndex, begin: begin, children: children, depth: depth, stack: &stack
      )
      return
    }

    let startContrib = contributions.count
    stack.append(BlameLayerScratch())
    walkRange(childRange, depth: depth + 1, allowTopBackdrops: false, stack: &stack)
    guard let closed = stack.popLast() else { return }

    let opacity = UberSDF.clamp01(begin.fill.w)
    let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
    let layerClipAlpha = clip.alpha(at: point)
    let hole = UberSDF.holeAlpha(at: point, hole: begin.layerHole)
    let mask = opacity * layerClipAlpha * hole
    let layerClipped = layerClipAlpha < 1.0 - 1e-5 || hole < 1.0 - 1e-5

    for idx in startContrib..<contributions.count {
      let c = contributions[idx]
      contributions[idx] = PixelBlameContribution(
        instanceIndex: c.instanceIndex,
        kind: c.kind,
        layerDepth: c.layerDepth,
        sourceAlpha: c.sourceAlpha,
        effectiveAlpha: UberSDF.clamp01(c.effectiveAlpha * mask),
        sourceLinear: c.sourceLinear,
        provenanceID: c.provenanceID,
        wasClipped: c.wasClipped || layerClipped
      )
    }

    if mode == .destinationIn || mode == .destinationOut {
      let alpha: Float =
        (closed.dirty && opacity > 0.0) ? (UberSDF.clamp01(closed.color.w) * mask) : 0.0
      emitDstIn(mode == .destinationIn ? alpha : 1 - alpha, stack: &stack)
    } else if closed.dirty && closed.color != .zero && mask > 0.0 {
      emitColor(begin.adjustedLayerColor(closed.color) * mask, mode: mode, stack: &stack)
    }
  }

  private func needsPrerenderedLayer(begin: GPUInstance, children: [GPUInstance]) -> Bool {
    if begin.layerPadding > 0 || TilePlanner.decodeLayerScale(begin) != nil {
      return true
    }
    if begin.border.y.isFinite && begin.border.y != 0.0 {
      return true
    }
    return children.contains { child in
      let childKind = TilePlanner.decodeKind(child)
      if childKind == .backdropBlur { return true }
      if childKind == .effect,
        let payload = TilePlanner.decodeEffectPayload(child, in: resources.effectPayloads),
        payload.needsBackdrop
      {
        return true
      }
      return false
    }
  }

  private mutating func evaluatePrerenderedLayer(
    beginIndex: Int,
    begin: GPUInstance,
    children: [GPUInstance],
    depth: Int,
    stack: inout [BlameLayerScratch]
  ) {
    let (layer, _) = TilePlanner.prerenderLayer(
      begin: begin, children: children, parentOrigin: .zero,
      viewportRect: viewportRect, globals: globals, resources: resources
    )
    let sampled = TiledRasterizer.samplePrerenderedLayerRaw(layer, at: point)
    let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
    let clipAlpha = clip.alpha(at: point)
    let hole = UberSDF.holeAlpha(at: point, hole: begin.layerHole)
    let mask = UberSDF.clamp01(begin.fill.w) * clipAlpha * hole
    let out = mask > 0.0 ? (begin.adjustedLayerColor(sampled) * mask) : .zero

    if sampled != .zero {
      contributions.append(
        PixelBlameContribution(
          instanceIndex: beginIndex,
          kind: .layer,
          layerDepth: depth,
          sourceAlpha: UberSDF.clamp01(sampled.w),
          effectiveAlpha: UberSDF.clamp01(out.w),
          sourceLinear: sampled,
          provenanceID: provenanceID(for: beginIndex),
          wasClipped: clipAlpha < 1.0 - 1e-5 || hole < 1.0 - 1e-5
        )
      )
    }

    if layer.blendMode == .destinationIn || layer.blendMode == .destinationOut {
      emitDstIn(layer.blendMode == .destinationIn ? out.w : 1 - out.w, stack: &stack)
    } else if out != .zero {
      emitColor(out, mode: layer.blendMode, stack: &stack)
    }
  }
}
