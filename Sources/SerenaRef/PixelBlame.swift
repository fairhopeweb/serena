public import SerenaRender

/// Single primitive, effect, backdrop blur, or prerendered layer contribution to a blamed pixel.
public struct PixelBlameContribution: Sendable, Equatable {
  public let instanceIndex: Int
  public let kind: PrimitiveKind
  public let layerDepth: Int
  public let sourceAlpha: Float
  public let effectiveAlpha: Float
  public let sourceLinear: SIMD4<Float>
  public let provenanceID: UInt32
  public let wasClipped: Bool

  public init(
    instanceIndex: Int,
    kind: PrimitiveKind,
    layerDepth: Int,
    sourceAlpha: Float,
    effectiveAlpha: Float,
    sourceLinear: SIMD4<Float>,
    provenanceID: UInt32,
    wasClipped: Bool
  ) {
    self.instanceIndex = instanceIndex
    self.kind = kind
    self.layerDepth = layerDepth
    self.sourceAlpha = sourceAlpha
    self.effectiveAlpha = effectiveAlpha
    self.sourceLinear = sourceLinear
    self.provenanceID = provenanceID
    self.wasClipped = wasClipped
  }
}

/// Complete back-to-front pixel provenance and compositing attribution report at `(x, y)`.
public struct PixelBlameReport: Sendable, Equatable {
  public let x: Int
  public let y: Int
  public let finalLinear: SIMD4<Float>
  public let finalRGBA: SIMD4<UInt8>
  public let contributions: [PixelBlameContribution]

  public init(
    x: Int,
    y: Int,
    finalLinear: SIMD4<Float>,
    finalRGBA: SIMD4<UInt8>,
    contributions: [PixelBlameContribution]
  ) {
    self.x = x
    self.y = y
    self.finalLinear = finalLinear
    self.finalRGBA = finalRGBA
    self.contributions = contributions
  }
}

extension TiledRasterizer {
  /// Deterministically evaluates pixel provenance and compositing attribution at `(x, y)` in
  /// back-to-front paint order, agreeing with `TiledRasterizer.render` within `<= 1` channel delta.
  ///
  /// Out-of-bounds coordinates or non-positive viewport dimensions safely return an empty report
  /// with zero color and zero contributions.
  public static func blamePixel(
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources(),
    effectPayloads: [GPUEffectPayload] = [],
    provenanceIDs: [UInt32] = []
  ) -> PixelBlameReport {
    guard width > 0 && height > 0 && x >= 0 && y >= 0 && x < width && y < height else {
      return PixelBlameReport(
        x: x, y: y, finalLinear: .zero, finalRGBA: .zero, contributions: []
      )
    }

    var resolvedResources = resources
    if !effectPayloads.isEmpty {
      resolvedResources.effectPayloads = effectPayloads
    }
    var evaluator = PixelBlameEvaluator(
      x: x,
      y: y,
      width: width,
      height: height,
      clearColor: clearColor,
      globals: globals,
      instances: instances,
      resources: resolvedResources,
      provenanceIDs: provenanceIDs
    )
    return evaluator.run()
  }
}

internal struct BlameLayerScratch {
  var color: SIMD4<Float> = .zero
  let additive: Bool
  var dirty = false
}

internal struct PixelBlameEvaluator {
  let x: Int
  let y: Int
  let width: Int
  let height: Int
  let point: SIMD2<Float>
  let viewportRect: PixelRect
  let fadeStops: SIMD2<Float>
  let srgbTarget: Bool
  let globals: GlobalsUniform
  let instances: [GPUInstance]
  let resources: AtlasResources
  let provenanceIDs: [UInt32]

  var pixelFB: RGBA8Framebuffer
  var finalLinear: SIMD4<Float>
  var contributions: [PixelBlameContribution] = []
  var backdrops: [PreparedBackdrop] = []
  var effectBackdrops: [PreparedEffectBackdrop] = []
  var backdropCursor = 0
  var effectBackdropCursor = 0

  init(
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources,
    provenanceIDs: [UInt32]
  ) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.point = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
    self.viewportRect = PixelRect(x0: 0, y0: 0, x1: width, y1: height)
    self.fadeStops = SIMD2(globals.flags.z, globals.flags.w)
    self.srgbTarget = globals.flags.x <= 0.5
    self.globals = globals
    self.instances = instances
    self.resources = resources
    self.provenanceIDs = provenanceIDs

    let sanitizedClear = Self.sanitize(clearColor)
    var fb = RGBA8Framebuffer(width: 1, height: 1)
    fb.clear(linear: sanitizedClear, srgbEncode: srgbTarget)
    self.pixelFB = fb
    self.finalLinear = sanitizedClear
  }

  mutating func run() -> PixelBlameReport {
    if !instances.isEmpty {
      if hasTopLevelBackdropWork() {
        let captured = TiledRasterizer.captureFrameBackdrops(
          width: width,
          height: height,
          clearColor: finalLinear,
          globals: globals,
          instances: instances,
          resources: resources
        )
        backdrops = captured.backdrops
        effectBackdrops = captured.effectBackdrops
      }
      var scratchStack: [BlameLayerScratch] = []
      walkRange(0..<instances.count, depth: 0, allowTopBackdrops: true, stack: &scratchStack)
    }

    let px = pixelFB.pixel(x: 0, y: 0)
    return PixelBlameReport(
      x: x,
      y: y,
      finalLinear: finalLinear,
      finalRGBA: SIMD4<UInt8>(px.r, px.g, px.b, px.a),
      contributions: contributions
    )
  }

  private func hasTopLevelBackdropWork() -> Bool {
    var idx = 0
    while idx < instances.count {
      let inst = instances[idx]
      let kind = TilePlanner.decodeKind(inst)
      if kind == .layer {
        let endIdx = TilePlanner.matchingLayerEnd(in: instances, startingAt: idx)
        let children = Array(instances[(idx + 1)..<endIdx])
        if TilePlanner.canInlineLayer(inst, children: children) {
          idx += 1
        } else {
          idx = endIdx + 1
        }
      } else if kind == .backdropBlur {
        return true
      } else if kind == .effect {
        if let payload = TilePlanner.decodeEffectPayload(inst, in: resources.effectPayloads),
          payload.needsBackdrop
        {
          return true
        }
        idx += 1
      } else {
        idx += 1
      }
    }
    return false
  }

  mutating func walkRange(
    _ range: Range<Int>,
    depth: Int,
    allowTopBackdrops: Bool,
    stack: inout [BlameLayerScratch]
  ) {
    var idx = range.lowerBound
    while idx < range.upperBound {
      let inst = instances[idx]
      let kind = TilePlanner.decodeKind(inst)
      switch kind {
      case .layer:
        let endIdx = min(
          TilePlanner.matchingLayerEnd(in: instances, startingAt: idx), range.upperBound
        )
        let childRange = (idx + 1)..<endIdx
        let children = Array(instances[childRange])
        if allowTopBackdrops && TilePlanner.canInlineLayer(inst, children: children) {
          walkRange(childRange, depth: depth + 1, allowTopBackdrops: true, stack: &stack)
        } else {
          evaluateIsolatedLayer(
            beginIndex: idx,
            begin: inst,
            childRange: childRange,
            children: children,
            depth: depth,
            stack: &stack
          )
        }
        idx = endIdx + 1

      case .backdropBlur:
        if allowTopBackdrops {
          evaluateBackdropBlur(index: idx, instance: inst, depth: depth, stack: &stack)
        }
        idx += 1

      case .effect:
        evaluateEffect(
          index: idx,
          instance: inst,
          depth: depth,
          allowBackdropEffects: allowTopBackdrops,
          stack: &stack
        )
        idx += 1

      case .layerEnd:
        idx += 1

      default:
        evaluatePrimitive(index: idx, instance: inst, kind: kind, depth: depth, stack: &stack)
        idx += 1
      }
    }
  }

  private mutating func evaluatePrimitive(
    index: Int,
    instance: GPUInstance,
    kind: PrimitiveKind,
    depth: Int,
    stack: inout [BlameLayerScratch]
  ) {
    guard let wb = TilePlanner.worldBounds(for: instance, kind: kind) else { return }
    if point.x < wb.x - 1.0 || point.x > wb.z + 1.0 || point.y < wb.y - 1.0 || point.y > wb.w + 1.0
    {
      return
    }
    let unclipped = UberSDF.evaluateUnclipped(
      instance: instance, kind: kind, at: point, globals: globals, resources: resources
    )
    if unclipped == .zero { return }

    let clip = ClipEvaluator(clip: instance.clip, fade: instance.fade, fadeStops: fadeStops)
    let clipAlpha = clip.alpha(at: point)
    let clipped = clipAlpha > 0.0 ? (unclipped * clipAlpha) : .zero
    contributions.append(
      PixelBlameContribution(
        instanceIndex: index,
        kind: kind,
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

  internal mutating func emitColor(_ color: SIMD4<Float>, stack: inout [BlameLayerScratch]) {
    guard color.x.isFinite && color.y.isFinite && color.z.isFinite && color.w.isFinite else {
      return
    }
    if stack.isEmpty {
      pixelFB.blendOver(x: 0, y: 0, source: color, srgbTarget: srgbTarget)
      let alpha = UberSDF.clamp01(color.w)
      finalLinear = color + finalLinear * (1.0 - alpha)
    } else {
      let topIdx = stack.count - 1
      if stack[topIdx].additive {
        stack[topIdx].color += color
      } else {
        let alpha = UberSDF.clamp01(color.w)
        stack[topIdx].color = color + stack[topIdx].color * (1.0 - alpha)
      }
      stack[topIdx].dirty = true
    }
  }

  internal mutating func emitDstIn(_ alpha: Float, stack: inout [BlameLayerScratch]) {
    let a = alpha.isFinite ? UberSDF.clamp01(alpha) : 0.0
    if stack.isEmpty {
      pixelFB.blendDstIn(x: 0, y: 0, alpha: a, srgbTarget: srgbTarget)
      finalLinear *= a
    } else {
      let topIdx = stack.count - 1
      stack[topIdx].color *= a
    }
  }

  internal func provenanceID(for index: Int) -> UInt32 {
    index >= 0 && index < provenanceIDs.count ? provenanceIDs[index] : 0
  }

  private static func sanitize(_ color: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      color.x.isFinite ? color.x : 0.0,
      color.y.isFinite ? color.y : 0.0,
      color.z.isFinite ? color.z : 0.0,
      color.w.isFinite ? color.w : 0.0
    )
  }
}
