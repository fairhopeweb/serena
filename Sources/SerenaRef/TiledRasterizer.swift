package import SerenaRender

internal protocol TileTarget {
  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>, mode: LayerBlendMode)
  mutating func blendDstIn(x: Int, y: Int, alpha: Float)
  mutating func fillOpaqueRow(
    y: Int, x0: Int, x1: Int, source: SIMD4<Float>, cached: inout RGBA8Pixel?
  ) -> Bool
}

extension TileTarget {
  mutating func fillOpaqueRow(
    y: Int, x0: Int, x1: Int, source: SIMD4<Float>, cached: inout RGBA8Pixel?
  ) -> Bool {
    false
  }
}

internal struct RGBA8StripTarget: TileTarget {
  var framebuffer: RGBA8Framebuffer
  let stripOriginY: Int
  let srgbTarget: Bool

  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>, mode: LayerBlendMode) {
    framebuffer.composite(x: x, y: y - stripOriginY, source: source, mode: mode, srgb: srgbTarget)
  }

  mutating func blendDstIn(x: Int, y: Int, alpha: Float) {
    framebuffer.blendDstIn(x: x, y: y - stripOriginY, alpha: alpha, srgbTarget: srgbTarget)
  }

  mutating func fillOpaqueRow(
    y: Int, x0: Int, x1: Int, source: SIMD4<Float>, cached: inout RGBA8Pixel?
  ) -> Bool {
    let rowY = y - stripOriginY
    guard rowY >= 0 && rowY < framebuffer.height && x0 >= 0 && x1 <= framebuffer.width && x0 < x1
    else {
      return false
    }
    let pixel =
      cached
      ?? (srgbTarget ? RGBA8Framebuffer.encodeSRGB(source) : RGBA8Framebuffer.quantizeRaw(source))
    cached = pixel
    for x in x0..<x1 {
      framebuffer.setPixel(x: x, y: rowY, pixel)
    }
    return true
  }
}

private struct LinearTarget: TileTarget {
  var framebuffer: LinearFramebuffer

  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>, mode: LayerBlendMode) {
    framebuffer.composite(x: x, y: y, source: source, mode: mode)
  }

  mutating func blendDstIn(x: Int, y: Int, alpha: Float) {
    framebuffer.blendDstIn(x: x, y: y, alpha: alpha)
  }
}

internal struct LocalScratch {
  var buffer: LinearFramebuffer
  var begin: GPUInstance
  var clip: ClipEvaluator
  var blendMode: LayerBlendMode
  var dirty: Bool
}

/// Deterministic 64×32 tiled CPU rasterizer mirroring Serena's GPU uber-quad pipeline.
package enum TiledRasterizer {
  package static let tileWidth = 64
  package static let tileHeight = 32

  /// Synchronously rasterizes `instances` into `framebuffer` using 64×32 tile binning.
  package static func render(
    into framebuffer: inout RGBA8Framebuffer,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources(),
    effectPayloads: [GPUEffectPayload] = []
  ) {
    let srgbTarget = globals.flags.x <= 0.5
    framebuffer.clear(linear: clearColor, srgbEncode: srgbTarget)
    guard framebuffer.width > 0 && framebuffer.height > 0 && !instances.isEmpty else { return }

    var resolvedResources = resources
    if !effectPayloads.isEmpty {
      resolvedResources.effectPayloads = effectPayloads
      resolvedResources.effectArena = nil
    }
    resolvedResources.resolveExternalImages(instances)
    let plan = TilePlanner.buildPlan(
      width: framebuffer.width, height: framebuffer.height, origin: .zero,
      globals: globals, instances: instances, resources: resolvedResources
    )
    var layers = plan.prerenderedLayers
    var backdrops: [PreparedBackdrop] = []
    var effectBackdrops: [PreparedEffectBackdrop] = []
    var target = RGBA8StripTarget(framebuffer: framebuffer, stripOriginY: 0, srgbTarget: srgbTarget)

    for phase in plan.phases {
      rasterizePhaseIntoTarget(
        &target, phase: phase, layers: layers, backdrops: backdrops,
        effectBackdrops: effectBackdrops, globals: globals, resources: resolvedResources
      )
      phase.backdropAfter?.capture(
        from: target.framebuffer, globals: globals, resources: resolvedResources,
        layers: &layers, backdrops: &backdrops, effectBackdrops: &effectBackdrops)
    }
    framebuffer = target.framebuffer
  }

  internal static func captureFrameBackdrops(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources
  ) -> (backdrops: [PreparedBackdrop], effectBackdrops: [PreparedEffectBackdrop]) {
    let srgbTarget = globals.flags.x <= 0.5
    let plan = TilePlanner.buildPlan(
      width: width, height: height, origin: .zero,
      globals: globals, instances: instances, resources: resources
    )
    guard let lastCapturePhase = plan.phases.lastIndex(where: { $0.backdropAfter != nil }) else {
      return ([], [])
    }

    var framebuffer = RGBA8Framebuffer(width: width, height: height)
    framebuffer.clear(linear: clearColor, srgbEncode: srgbTarget)
    var layers = plan.prerenderedLayers
    var backdrops: [PreparedBackdrop] = []
    var effectBackdrops: [PreparedEffectBackdrop] = []
    var target = RGBA8StripTarget(framebuffer: framebuffer, stripOriginY: 0, srgbTarget: srgbTarget)

    for phaseIndex in 0...lastCapturePhase {
      let phase = plan.phases[phaseIndex]
      rasterizePhaseIntoTarget(
        &target, phase: phase, layers: layers, backdrops: backdrops,
        effectBackdrops: effectBackdrops, globals: globals, resources: resources
      )
      phase.backdropAfter?.capture(
        from: target.framebuffer, globals: globals, resources: resources,
        layers: &layers, backdrops: &backdrops, effectBackdrops: &effectBackdrops)
    }
    return (backdrops, effectBackdrops)
  }

  private static func rasterizePhaseIntoTarget(
    _ target: inout RGBA8StripTarget,
    phase: RasterPhase,
    layers: [PrerenderedLayer],
    backdrops: [PreparedBackdrop],
    effectBackdrops: [PreparedEffectBackdrop],
    globals: GlobalsUniform,
    resources: AtlasResources
  ) {
    for tileRow in 0..<phase.tileRows {
      for tileCol in 0..<phase.tileCols {
        let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
        if opIndices.isEmpty { continue }
        let rect = tileBounds(
          col: tileCol, row: tileRow, width: target.framebuffer.width,
          height: target.framebuffer.height
        )
        rasterizeTile(
          into: &target, origin: .zero, tileRect: rect, opIndices: opIndices,
          phaseOps: phase.ops, layers: layers, backdrops: backdrops,
          effectBackdrops: effectBackdrops, globals: globals, resources: resources
        )
      }
    }
  }

  /// Parallel tiled CPU rasterizer dispatching disjoint 32-pixel tile rows concurrently via
  /// `@concurrent` `TaskGroup` tasks. Output is bit-exact with synchronous `render(...)`.
  package static func renderParallel(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources(),
    effectPayloads: [GPUEffectPayload] = []
  ) async -> RGBA8Framebuffer {
    let srgbTarget = globals.flags.x <= 0.5
    var framebuffer = RGBA8Framebuffer(width: width, height: height)
    framebuffer.clear(linear: clearColor, srgbEncode: srgbTarget)
    guard width > 0 && height > 0 && !instances.isEmpty else { return framebuffer }

    var resolvedResources = resources
    if !effectPayloads.isEmpty {
      resolvedResources.effectPayloads = effectPayloads
      resolvedResources.effectArena = nil
    }
    resolvedResources.resolveExternalImages(instances)
    let finalResources = resolvedResources
    let plan = TilePlanner.buildPlan(
      width: width, height: height, origin: .zero,
      globals: globals, instances: instances, resources: finalResources
    )
    var layers = plan.prerenderedLayers
    var backdrops: [PreparedBackdrop] = []
    var effectBackdrops: [PreparedEffectBackdrop] = []
    let rowByteStride = width * 4

    for phase in plan.phases {
      let currentLayers = layers
      let currentBackdrops = backdrops
      let currentEffectBackdrops = effectBackdrops
      let snapshotBytes = framebuffer.bytes
      let strips: [(Int, [UInt8])] = await withTaskGroup(of: (Int, [UInt8]).self) { group in
        for tileRow in 0..<phase.tileRows {
          let y0 = tileRow * tileHeight
          let y1 = min(y0 + tileHeight, height)
          let initialStrip = Array(snapshotBytes[(y0 * rowByteStride)..<(y1 * rowByteStride)])
          group.addTask {
            await renderStrip(
              tileRow: tileRow, y0: y0, stripHeight: y1 - y0, width: width,
              initialBytes: initialStrip, phase: phase, layers: currentLayers,
              backdrops: currentBackdrops, effectBackdrops: currentEffectBackdrops,
              globals: globals, resources: finalResources, srgbTarget: srgbTarget
            )
          }
        }
        var results: [(Int, [UInt8])] = []
        results.reserveCapacity(phase.tileRows)
        for await item in group {
          results.append(item)
        }
        return results
      }
      for (tileRow, stripBytes) in strips {
        let start = tileRow * tileHeight * rowByteStride
        framebuffer.bytes.replaceSubrange(start..<(start + stripBytes.count), with: stripBytes)
      }
      phase.backdropAfter?.capture(
        from: framebuffer, globals: globals, resources: finalResources,
        layers: &layers, backdrops: &backdrops, effectBackdrops: &effectBackdrops)
    }
    return framebuffer
  }

  @concurrent
  private static func renderStrip(
    tileRow: Int,
    y0: Int,
    stripHeight: Int,
    width: Int,
    initialBytes: [UInt8],
    phase: RasterPhase,
    layers: [PrerenderedLayer],
    backdrops: [PreparedBackdrop],
    effectBackdrops: [PreparedEffectBackdrop],
    globals: GlobalsUniform,
    resources: AtlasResources,
    srgbTarget: Bool
  ) async -> (Int, [UInt8]) {
    var target = RGBA8StripTarget(
      framebuffer: RGBA8Framebuffer(width: width, height: stripHeight, bytes: initialBytes),
      stripOriginY: y0,
      srgbTarget: srgbTarget
    )
    let y1 = y0 + stripHeight
    for tileCol in 0..<phase.tileCols {
      let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
      if opIndices.isEmpty { continue }
      let x0 = tileCol * tileWidth
      let tileRect = PixelRect(x0: x0, y0: y0, x1: min(x0 + tileWidth, width), y1: y1)
      rasterizeTile(
        into: &target, origin: .zero, tileRect: tileRect, opIndices: opIndices,
        phaseOps: phase.ops, layers: layers, backdrops: backdrops,
        effectBackdrops: effectBackdrops, globals: globals, resources: resources
      )
    }
    return (tileRow, target.framebuffer.bytes)
  }

  static func renderLinear(
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources,
    parentBackdrop: PreparedEffectBackdrop? = nil
  ) -> LinearFramebuffer {
    var target = LinearTarget(
      framebuffer: LinearFramebuffer(width: width, height: height)
    )
    guard width > 0 && height > 0 && !instances.isEmpty else { return target.framebuffer }
    let plan = TilePlanner.buildPlan(
      width: width, height: height, origin: origin,
      globals: globals, instances: instances, resources: resources
    )
    var layers = plan.prerenderedLayers
    var backdrops: [PreparedBackdrop] = []
    var effectBackdrops: [PreparedEffectBackdrop] = []

    for phase in plan.phases {
      for tileRow in 0..<phase.tileRows {
        for tileCol in 0..<phase.tileCols {
          let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
          if opIndices.isEmpty { continue }
          let rect = tileBounds(col: tileCol, row: tileRow, width: width, height: height)
          rasterizeTile(
            into: &target, origin: origin, tileRect: rect, opIndices: opIndices,
            phaseOps: phase.ops, layers: layers, backdrops: backdrops,
            effectBackdrops: effectBackdrops, globals: globals, resources: resources
          )
        }
      }
      if let capture = phase.backdropAfter {
        switch capture {
        case .blur(let blurInst):
          backdrops.append(
            captureBackdropFromLinear(target.framebuffer, origin: origin, instance: blurInst))
        case .layer(let layer, let payload):
          let backdrop = captureEffectBackdropFromLinear(
            target.framebuffer, origin: origin, payload: payload)
          layer.render(into: &layers, backdrop: backdrop, globals: globals, resources: resources)
        case .effect(let payload):
          if effectBackdrops.isEmpty, let parentBackdrop {
            effectBackdrops.append(parentBackdrop)
            continue
          }
          effectBackdrops.append(
            captureEffectBackdropFromLinear(
              target.framebuffer, origin: origin, payload: payload))
        }
      }
    }
    return target.framebuffer
  }

  // MARK: - Unified Per-Tile Execution

  private static func rasterizeTile<Target: TileTarget>(
    into target: inout Target,
    origin: SIMD2<Float>,
    tileRect: PixelRect,
    opIndices: [Int],
    phaseOps: [TileOp],
    layers: [PrerenderedLayer],
    backdrops: [PreparedBackdrop],
    effectBackdrops: [PreparedEffectBackdrop],
    globals: GlobalsUniform,
    resources: AtlasResources
  ) {
    var stack: [LocalScratch] = []
    for opIdx in opIndices {
      switch phaseOps[opIdx] {
      case .openLocalLayer(let begin, let clip, let mode, _):
        stack.append(
          LocalScratch(
            buffer: LinearFramebuffer(width: tileRect.width, height: tileRect.height),
            begin: begin, clip: clip, blendMode: mode, dirty: false
          )
        )
      case .closeLocalLayer(_, _, _, let bounds):
        guard let top = stack.popLast() else { continue }
        let region = bounds.intersected(with: tileRect)
        let opacity = UberSDF.clamp01(top.begin.fill.w)
        if top.blendMode == .destinationIn {
          closeDstInScratch(
            top, region: region, tileRect: tileRect, origin: origin, opacity: opacity,
            target: &target, stack: &stack
          )
        } else if top.dirty {
          closeNormalScratch(
            top, region: region, tileRect: tileRect, origin: origin, opacity: opacity,
            target: &target, stack: &stack
          )
        }
      case .primitive(let inst, let kind, let clip, let bounds):
        rasterizePrimitiveOp(
          inst: inst, kind: kind, clip: clip, region: bounds.intersected(with: tileRect),
          tileRect: tileRect, origin: origin, globals: globals, resources: resources,
          target: &target, stack: &stack
        )
      case .compositeLayer(let layerID, let clip, let bounds):
        rasterizeCompositeLayerOp(
          layer: layers[layerID], clip: clip, region: bounds.intersected(with: tileRect),
          tileRect: tileRect, origin: origin, target: &target, stack: &stack
        )
      case .compositeBackdrop(let blurID, let clip, let bounds):
        rasterizeBackdropOp(
          backdrop: backdrops[blurID], clip: clip, region: bounds.intersected(with: tileRect),
          tileRect: tileRect, origin: origin, target: &target, stack: &stack
        )
      case .compositeEffect(let payload, let backdropID, let clip, let bounds):
        let effBackdrop = backdropID.flatMap {
          $0 < effectBackdrops.count ? effectBackdrops[$0] : nil
        }
        rasterizeEffectOp(
          payload: payload, backdrop: effBackdrop, resources: resources,
          clip: clip, region: bounds.intersected(with: tileRect),
          tileRect: tileRect, origin: origin, target: &target, stack: &stack
        )
      }
    }
  }
}

extension PhaseBackdropCapture {
  func capture(
    from framebuffer: RGBA8Framebuffer, globals: GlobalsUniform, resources: AtlasResources,
    layers: inout [PrerenderedLayer], backdrops: inout [PreparedBackdrop],
    effectBackdrops: inout [PreparedEffectBackdrop]
  ) {
    let srgb = globals.flags.x <= 0.5
    switch self {
    case .blur(let instance):
      backdrops.append(
        TiledRasterizer.captureBackdrop(from: framebuffer, instance: instance, srgbDecode: srgb))
    case .layer(let layer, let payload):
      let backdrop = TiledRasterizer.captureEffectBackdrop(
        from: framebuffer, payload: payload, srgbDecode: srgb)
      layer.render(into: &layers, backdrop: backdrop, globals: globals, resources: resources)
    case .effect(let payload):
      effectBackdrops.append(
        TiledRasterizer.captureEffectBackdrop(from: framebuffer, payload: payload, srgbDecode: srgb)
      )
    }
  }
}
