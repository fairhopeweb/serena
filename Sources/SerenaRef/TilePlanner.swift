internal import SerenaRender

struct PrerenderedLayer: Sendable {
  let origin: SIMD2<Float>
  let dstRect: SIMD4<Float>
  let buffer: LinearFramebuffer
  let begin: GPUInstance
  let blendMode: LayerBlendMode
  let hasScale: Bool
  let flipX: Bool
  let flipY: Bool
}

struct PreparedBackdrop: Sendable {
  let origin: SIMD2<Float>
  let buffer: LinearFramebuffer
  let instance: GPUInstance
}

/// A layer whose first effect samples its parent at this point in paint order.
struct BackdropLayer: Sendable {
  let index: Int
  let children: [GPUInstance]
  let viewport: PixelRect
  let origin: SIMD2<Float>

  func render(
    into layers: inout [PrerenderedLayer], backdrop: PreparedEffectBackdrop,
    globals: GlobalsUniform, resources: AtlasResources
  ) {
    layers[index] =
      TilePlanner.prerenderLayer(
        begin: layers[index].begin, children: children, parentOrigin: origin,
        viewportRect: viewport, globals: globals, resources: resources, parentBackdrop: backdrop
      ).0
  }
}

enum PhaseBackdropCapture: Sendable {
  case layer(BackdropLayer, GPUEffectPayload)
  case blur(GPUInstance)
  case effect(GPUEffectPayload)
}

enum TileOp: Sendable {
  case primitive(instance: GPUInstance, kind: PrimitiveKind, clip: ClipEvaluator, bounds: PixelRect)
  case openLocalLayer(
    begin: GPUInstance, clip: ClipEvaluator, blendMode: LayerBlendMode, bounds: PixelRect)
  case closeLocalLayer(
    begin: GPUInstance, clip: ClipEvaluator, blendMode: LayerBlendMode, bounds: PixelRect)
  case compositeLayer(layerIndex: Int, clip: ClipEvaluator, bounds: PixelRect)
  case compositeBackdrop(blurIndex: Int, clip: ClipEvaluator, bounds: PixelRect)
  case compositeEffect(
    payload: GPUEffectPayload, backdropIndex: Int?, clip: ClipEvaluator, bounds: PixelRect)

  var bounds: PixelRect {
    switch self {
    case .primitive(_, _, _, let b): return b
    case .openLocalLayer(_, _, _, let b): return b
    case .closeLocalLayer(_, _, _, let b): return b
    case .compositeLayer(_, _, let b): return b
    case .compositeBackdrop(_, _, let b): return b
    case .compositeEffect(_, _, _, let b): return b
    }
  }
}

struct RasterPhase: Sendable {
  let tileCols: Int
  let tileRows: Int
  let tileOps: [[Int]]
  let ops: [TileOp]
  let backdropAfter: PhaseBackdropCapture?
}

struct FramePlan: Sendable {
  let phases: [RasterPhase]
  let prerenderedLayers: [PrerenderedLayer]
}

enum TilePlanner {
  static func buildPlan(
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources
  ) -> FramePlan {
    let fadeStops = SIMD2(globals.flags.z, globals.flags.w)
    let viewportRect = PixelRect(x0: 0, y0: 0, x1: width, y1: height)
    var phases: [RasterPhase] = []
    var currentOps: [TileOp] = []
    var prerendered: [PrerenderedLayer] = []
    var backdropCount = 0
    var effectBackdropCount = 0

    var idx = 0
    while idx < instances.count {
      let inst = instances[idx]
      let kind = decodeKind(inst)
      switch kind {
      case .layer:
        let endIdx = matchingLayerEnd(in: instances, startingAt: idx)
        let children = Array(instances[(idx + 1)..<endIdx])
        if canInlineLayer(inst, children: children) {
          idx += 1
          continue
        }
        if let first = children.first, first.samplesParentBackdrop,
          let payload = decodeEffectPayload(first, in: resources.effectPayloads),
          payload.needsBackdrop
        {
          let deferred = BackdropLayer(
            index: prerendered.count, children: children, viewport: viewportRect, origin: origin)
          phases.append(
            binPhase(
              width: width, height: height, ops: currentOps,
              backdropAfter: .layer(deferred, payload)))
          currentOps.removeAll(keepingCapacity: true)
          appendDeferredLayer(
            deferred, begin: inst, fadeStops: fadeStops, into: &currentOps, layers: &prerendered)
          idx = endIdx + 1
          continue
        }
        planLayerOp(
          begin: inst, children: children, origin: origin, viewportRect: viewportRect,
          fadeStops: fadeStops, globals: globals, resources: resources,
          into: &currentOps, prerendered: &prerendered
        )
        idx = endIdx + 1

      case .backdropBlur:
        planBackdropBlurOp(
          inst: inst, width: width, height: height, origin: origin, viewportRect: viewportRect,
          fadeStops: fadeStops, backdropCount: &backdropCount,
          phases: &phases, currentOps: &currentOps
        )
        idx += 1

      case .effect:
        planEffectOp(
          inst: inst, width: width, height: height, origin: origin, viewportRect: viewportRect,
          fadeStops: fadeStops, resources: resources, effectBackdropCount: &effectBackdropCount,
          phases: &phases, currentOps: &currentOps
        )
        idx += 1

      case .layerEnd:
        idx += 1

      default:
        let bounds = computeBounds(
          for: inst, kind: kind, origin: origin, viewportRect: viewportRect)
        if !bounds.isEmpty {
          let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
          currentOps.append(.primitive(instance: inst, kind: kind, clip: clip, bounds: bounds))
        }
        idx += 1
      }
    }

    if !currentOps.isEmpty || phases.isEmpty {
      phases.append(binPhase(width: width, height: height, ops: currentOps, backdropAfter: nil))
    }
    return FramePlan(phases: phases, prerenderedLayers: prerendered)
  }
}

extension TilePlanner {
  private static func appendDeferredLayer(
    _ layer: BackdropLayer, begin: GPUInstance, fadeStops: SIMD2<Float>,
    into ops: inout [TileOp], layers: inout [PrerenderedLayer]
  ) {
    let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
    var bounds = layer.viewport
    if begin.layerBlendMode != .destinationIn,
      let world = layerWorldBounds(begin: begin, children: layer.children)
    {
      bounds = clipAndConvert(
        world: world, clip: begin.clip, origin: layer.origin, viewport: layer.viewport)
    }
    layers.append(
      PrerenderedLayer(
        origin: .zero, dstRect: .zero, buffer: LinearFramebuffer(width: 0, height: 0),
        begin: begin, blendMode: begin.layerBlendMode, hasScale: false, flipX: false, flipY: false))
    ops.append(.compositeLayer(layerIndex: layer.index, clip: clip, bounds: bounds))
  }

  private static func planBackdropBlurOp(
    inst: GPUInstance,
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    viewportRect: PixelRect,
    fadeStops: SIMD2<Float>,
    backdropCount: inout Int,
    phases: inout [RasterPhase],
    currentOps: inout [TileOp]
  ) {
    let bounds = computeBounds(
      for: inst, kind: .backdropBlur, origin: origin, viewportRect: viewportRect)
    guard !bounds.isEmpty && inst.fill.w > 0.0 else { return }
    phases.append(
      binPhase(width: width, height: height, ops: currentOps, backdropAfter: .blur(inst))
    )
    currentOps.removeAll(keepingCapacity: true)
    let id = backdropCount
    backdropCount += 1
    let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
    currentOps.append(.compositeBackdrop(blurIndex: id, clip: clip, bounds: bounds))
  }

  private static func planEffectOp(
    inst: GPUInstance,
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    viewportRect: PixelRect,
    fadeStops: SIMD2<Float>,
    resources: AtlasResources,
    effectBackdropCount: inout Int,
    phases: inout [RasterPhase],
    currentOps: inout [TileOp]
  ) {
    guard let payload = decodeEffectPayload(inst, in: resources.effectPayloads) else { return }
    let bounds = computeEffectBounds(
      payload: payload, instance: inst, origin: origin, viewportRect: viewportRect
    )
    guard !bounds.isEmpty && payload.timing.w > 0.0 else { return }
    let clip = ClipEvaluator(clip: payload.clip, fade: inst.fade, fadeStops: fadeStops)
    if payload.needsBackdrop {
      phases.append(
        binPhase(width: width, height: height, ops: currentOps, backdropAfter: .effect(payload))
      )
      currentOps.removeAll(keepingCapacity: true)
      let id = effectBackdropCount
      effectBackdropCount += 1
      currentOps.append(
        .compositeEffect(payload: payload, backdropIndex: id, clip: clip, bounds: bounds))
    } else {
      currentOps.append(
        .compositeEffect(payload: payload, backdropIndex: nil, clip: clip, bounds: bounds))
    }
  }

  private static func isScissorAlignedClip(_ clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> Bool {
    if clip == GPUInstance.noClip { return true }
    guard fade == .zero else { return false }
    return abs(clip.x - clip.x.rounded()) < 1e-3
      && abs(clip.y - clip.y.rounded()) < 1e-3
      && abs(clip.z - clip.z.rounded()) < 1e-3
      && abs(clip.w - clip.w.rounded()) < 1e-3
  }

  internal static func canInlineLayer(_ begin: GPUInstance, children: [GPUInstance]) -> Bool {
    guard !begin.forcesIsolation,
      begin.fill.w >= 0.999,
      begin.layerBlendMode == .normal,
      begin.params.z <= 0.05,
      !(begin.border.y.isFinite && begin.border.y != 0.0),
      decodeLayerScale(begin) == nil,
      begin.fade == .zero,
      begin.radii.w <= 0.0,
      isScissorAlignedClip(begin.clip, fade: begin.fade)
    else {
      return false
    }
    return !children.contains { decodeKind($0) == .layer && $0.layerBlendMode == .destinationIn }
  }

  internal static func planLayerOp(
    begin: GPUInstance,
    children: [GPUInstance],
    origin: SIMD2<Float>,
    viewportRect: PixelRect,
    fadeStops: SIMD2<Float>,
    globals: GlobalsUniform,
    resources: AtlasResources,
    into ops: inout [TileOp],
    prerendered: inout [PrerenderedLayer]
  ) {
    let mode = begin.layerBlendMode
    if mode != .destinationIn && !(begin.fill.w.isFinite && begin.fill.w > 0.0 && !children.isEmpty)
    {
      return
    }
    let hasScale = decodeLayerScale(begin) != nil
    let hasAngle = begin.border.y.isFinite && begin.border.y != 0.0
    let needsPrerender =
      begin.layerPadding > 0 || hasAngle || hasScale
      || children.contains { child in
        let childKind = decodeKind(child)
        if childKind == .backdropBlur { return true }
        if childKind == .effect,
          let payload = decodeEffectPayload(child, in: resources.effectPayloads),
          payload.needsBackdrop
        {
          return true
        }
        return false
      }
    if needsPrerender {
      let (layerObj, destBounds) = prerenderLayer(
        begin: begin, children: children, parentOrigin: origin,
        viewportRect: viewportRect, globals: globals, resources: resources
      )
      let effectiveBounds = mode == .destinationIn ? viewportRect : destBounds
      if !effectiveBounds.isEmpty {
        let id = prerendered.count
        prerendered.append(layerObj)
        let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
        ops.append(.compositeLayer(layerIndex: id, clip: clip, bounds: effectiveBounds))
      }
    } else {
      appendLocalLayerOps(
        begin: begin, children: children, origin: origin, viewportRect: viewportRect,
        fadeStops: fadeStops, globals: globals, resources: resources,
        into: &ops, prerendered: &prerendered
      )
    }
  }

  private static func appendLocalLayerOps(
    begin: GPUInstance,
    children: [GPUInstance],
    origin: SIMD2<Float>,
    viewportRect: PixelRect,
    fadeStops: SIMD2<Float>,
    globals: GlobalsUniform,
    resources: AtlasResources,
    into ops: inout [TileOp],
    prerendered: inout [PrerenderedLayer]
  ) {
    let mode = begin.layerBlendMode
    let layerBounds =
      mode == .destinationIn
      ? viewportRect
      : computeLayerBounds(
        begin: begin, children: children, origin: origin, viewportRect: viewportRect)
    guard !layerBounds.isEmpty else { return }
    let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
    ops.append(
      .openLocalLayer(
        begin: begin, clip: clip, blendMode: mode, bounds: layerBounds))

    var idx = 0
    while idx < children.count {
      let inst = children[idx]
      let kind = decodeKind(inst)
      if kind == .layer {
        let endIdx = matchingLayerEnd(in: children, startingAt: idx)
        let nested = Array(children[(idx + 1)..<endIdx])
        planLayerOp(
          begin: inst, children: nested, origin: origin, viewportRect: layerBounds,
          fadeStops: fadeStops, globals: globals, resources: resources,
          into: &ops, prerendered: &prerendered
        )
        idx = endIdx + 1
      } else if kind == .effect {
        if let payload = decodeEffectPayload(inst, in: resources.effectPayloads),
          !payload.needsBackdrop, payload.timing.w > 0.0
        {
          let b = computeEffectBounds(
            payload: payload, instance: inst, origin: origin, viewportRect: layerBounds
          )
          let clipped = b.intersected(with: layerBounds)
          if !clipped.isEmpty {
            let c = ClipEvaluator(clip: payload.clip, fade: inst.fade, fadeStops: fadeStops)
            ops.append(
              .compositeEffect(payload: payload, backdropIndex: nil, clip: c, bounds: clipped))
          }
        }
        idx += 1
      } else if kind == .layerEnd || kind == .backdropBlur {
        idx += 1
      } else {
        let b = computeBounds(for: inst, kind: kind, origin: origin, viewportRect: layerBounds)
        let clipped = b.intersected(with: layerBounds)
        if !clipped.isEmpty {
          let c = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
          ops.append(.primitive(instance: inst, kind: kind, clip: c, bounds: clipped))
        }
        idx += 1
      }
    }
    ops.append(
      .closeLocalLayer(
        begin: begin, clip: clip, blendMode: mode, bounds: layerBounds))
  }

  internal static func prerenderLayer(
    begin: GPUInstance,
    children: [GPUInstance],
    parentOrigin: SIMD2<Float>,
    viewportRect: PixelRect,
    globals: GlobalsUniform,
    resources: AtlasResources,
    parentBackdrop: PreparedEffectBackdrop? = nil
  ) -> (PrerenderedLayer, PixelRect) {
    let mode = begin.layerBlendMode
    let union = unionWorldBounds(begin: begin, children: children)
    let sigma = (begin.params.z.isFinite && begin.params.z > 0.0) ? min(begin.params.z, 256.0) : 0.0
    let pad = max(begin.layerPadding, 1)
    if !union.x.isFinite || !union.y.isFinite || !union.z.isFinite || !union.w.isFinite
      || union.z <= union.x || union.w <= union.y || children.isEmpty
    {
      let empty = PrerenderedLayer(
        origin: .zero, dstRect: .zero, buffer: LinearFramebuffer(width: 0, height: 0),
        begin: begin, blendMode: mode, hasScale: false,
        flipX: false, flipY: false
      )
      return (empty, PixelRect(x0: 0, y0: 0, x1: 0, y1: 0))
    }

    let ox = (union.x - pad).rounded(.down)
    let oy = (union.y - pad).rounded(.down)
    let targetW = UberSDF.clampedInt((union.z + pad).rounded(.up) - ox, min: 0, max: 4096)
    let targetH = UberSDF.clampedInt((union.w + pad).rounded(.up) - oy, min: 0, max: 4096)
    let layerOrigin = SIMD2(ox, oy)

    var buffer = TiledRasterizer.renderLinear(
      width: targetW, height: targetH, origin: layerOrigin,
      globals: globals, instances: children, resources: resources, parentBackdrop: parentBackdrop
    )
    if sigma > 0.05 {
      buffer = buffer.gaussianBlur(sigma: sigma)
    }

    if let shadow = begin.alphaShadow { buffer.applyShadow(shadow) }
    let srcRect = SIMD4<Float>(ox, oy, Float(targetW), Float(targetH))
    let dstRect: SIMD4<Float>
    let hasScale: Bool
    let flipX: Bool
    let flipY: Bool
    if let scaleInfo = decodeLayerScale(begin) {
      let scaled = scaledLayerRect(src: srcRect, pivot: scaleInfo.pivot, scale: scaleInfo.scale)
      dstRect = scaled.dst
      flipX = scaled.flipX
      flipY = scaled.flipY
      hasScale = true
    } else {
      dstRect = srcRect
      flipX = false
      flipY = false
      hasScale = false
    }

    let angle = begin.border.y.isFinite ? begin.border.y : 0.0
    let pivot = SIMD2(
      begin.border.z.isFinite ? begin.border.z : 0.0,
      begin.border.w.isFinite ? begin.border.w : 0.0
    )
    let destWorld = rotatedRectBounds(
      minX: dstRect.x, minY: dstRect.y,
      maxX: dstRect.x + dstRect.z, maxY: dstRect.y + dstRect.w,
      angle: angle, pivot: pivot
    )
    let destRect = clipAndConvert(
      world: destWorld, clip: begin.clip, origin: parentOrigin, viewport: viewportRect
    )
    let obj = PrerenderedLayer(
      origin: layerOrigin, dstRect: dstRect, buffer: buffer, begin: begin,
      blendMode: mode, hasScale: hasScale, flipX: flipX, flipY: flipY
    )
    return (obj, destRect)
  }

  internal static func binPhase(
    width: Int,
    height: Int,
    ops: [TileOp],
    backdropAfter: PhaseBackdropCapture?
  ) -> RasterPhase {
    let tw = TiledRasterizer.tileWidth
    let th = TiledRasterizer.tileHeight
    let cols = (width + tw - 1) / tw
    let rows = (height + th - 1) / th
    var tileOps = [[Int]](repeating: [], count: cols * rows)
    for (opIdx, op) in ops.enumerated() {
      let b = op.bounds
      if b.isEmpty { continue }
      let tx0 = max(b.x0 / tw, 0)
      let tx1 = min((b.x1 - 1) / tw, cols - 1)
      let ty0 = max(b.y0 / th, 0)
      let ty1 = min((b.y1 - 1) / th, rows - 1)
      if ty0 > ty1 || tx0 > tx1 { continue }
      for ty in ty0...ty1 {
        let rowStart = ty * cols
        for tx in tx0...tx1 {
          tileOps[rowStart + tx].append(opIdx)
        }
      }
    }
    return RasterPhase(
      tileCols: cols, tileRows: rows, tileOps: tileOps, ops: ops, backdropAfter: backdropAfter
    )
  }
}
