/// A backend supplies the actual texture, while layer geometry, composites, cache eligibility
/// and child-before-parent scheduling are independent of the command API.
package struct GPUPreparedLayers<Texture> {
  private var scopeByBegin: [Int: Int] = [:]
  package private(set) var compositeIndices: [Int: Int] = [:]
  private var layerTextures: [Int: Texture] = [:]
  private var layerRects: [Int: SIMD4<Float>] = [:]
  private var freshLayerScopes: Set<Int> = []
  private let layerPlan: LayerFramePlan

  package init(
    instances: Span<GPUInstance>, composites: inout [GPUInstance],
    layerPlan: LayerFramePlan,
    maxDim: Int,
    acquire: (UInt64, Int, Int) throws(SerenaGPUError) -> (Texture, Bool)
  ) throws(SerenaGPUError) {
    self.layerPlan = layerPlan
    let originalCount = instances.count
    composites.removeAll(keepingCapacity: true)
    composites.reserveCapacity(layerPlan.scopes.count)

    for (arrayIdx, scope) in layerPlan.scopes.enumerated() {
      guard scope.beginIndex >= 0 && scope.beginIndex < originalCount,
        scope.endIndex >= scope.beginIndex && scope.endIndex <= originalCount
      else {
        continue
      }
      scopeByBegin[scope.beginIndex] = arrayIdx
      switch scope.disposition {
      case .render(let plannedRect, let targetID, _), .cached(let plannedRect, let targetID, _):
        let rect = LayerPlanner.layerPixelRect(
          plannedRect, begin: scope.beginIndex, end: scope.endIndex,
          sigma: scope.effectiveBlurSigma, transformed: scope.isTurned || scope.isScaled,
          instances: instances, maxDim: maxDim
        )
        let texW = clampedInt(rect.z, min: 1, max: maxDim)
        let texH = clampedInt(rect.w, min: 1, max: maxDim)
        let (texture, isFresh) = try acquire(targetID, texW, texH)
        if isFresh { freshLayerScopes.insert(scope.index) }
        var comp = instances[scope.beginIndex]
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
        let compIndex = originalCount + composites.count
        composites.append(comp)
        compositeIndices[scope.index] = compIndex
        layerRects[scope.index] = rect
        layerTextures[scope.index] = texture
      case .inline, .skip:
        break
      }
    }
  }

  package func renderIsolated(
    isRendered: (UInt64, SIMD2<Int>) -> Bool,
    encode: (PlannedLayerScope, UInt64, Texture, SIMD4<Float>, Range<Int>) throws(SerenaGPUError)
      -> Void
  ) throws(SerenaGPUError) {
    let ordered = layerPlan.scopes.indices.sorted { left, right in
      let lhs = layerPlan.scopes[left]
      let rhs = layerPlan.scopes[right]
      if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
      return lhs.index < rhs.index
    }
    for index in ordered {
      let scope = layerPlan.scopes[index]
      guard let targetID = scope.disposition.targetID,
        let target = layerTextures[scope.index], let rect = layerRects[scope.index],
        scopeByBegin[scope.beginIndex] == index
      else { continue }
      if scope.isCached && !freshLayerScopes.contains(scope.index),
        isRendered(targetID, SIMD2(Int(rect.z), Int(rect.w)))
      {
        continue
      }
      let childStart = min(scope.beginIndex + 1, scope.endIndex)
      try encode(scope, targetID, target, rect, childStart..<scope.endIndex)
    }
  }

}

extension LayerPlanner {
  /// Cache lookup and texture acquisition must cover the same pixels, including fractional edges.
  static func layerPixelRect(
    _ plannedRect: SIMD4<Float>, begin: Int, end: Int, sigma: Float, transformed: Bool,
    instances: Span<GPUInstance>, maxDim: Int
  ) -> SIMD4<Float> {
    if sigma > 0.05 || transformed {
      let childStart = min(begin + 1, end)
      var edges = Self.initialEdges(for: instances[begin])
      if sigma <= 0.05 && plannedRect.z > 0.0 && plannedRect.w > 0.0 {
        edges = Self.unionEdges(
          edges,
          SIMD4(
            plannedRect.x, plannedRect.y,
            plannedRect.x + plannedRect.z, plannedRect.y + plannedRect.w)
        )
      }
      var dstInSkipDepth = 0
      for idx in childStart..<end {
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
      let pad: Float = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 1.0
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
    // LayerPlanner clips transient targets. Retained layers and their children must cover the
    // entire planned rect so a translation can expose pixels outside the current viewport.
    let x1 = (plannedRect.x + plannedRect.z).rounded(.up)
    let y1 = (plannedRect.y + plannedRect.w).rounded(.up)
    let w = Float(clampedInt(max(x1 - ox, 1.0), min: 1, max: maxDim))
    let h = Float(clampedInt(max(y1 - oy, 1.0), min: 1, max: maxDim))
    return SIMD4(ox, oy, w, h)
  }
}

extension PlannedLayerScope {
  package var effectiveBlurSigma: Float {
    blurSigma.isFinite ? min(max(blurSigma, 0), 256) : 0
  }
}

extension LayerFramePlan {
  package func layerTargetsToKeep(including retained: Set<UInt64>) -> Set<UInt64> {
    var keep = retained
    for scope in scopes {
      if let id = scope.disposition.targetID { keep.insert(id) }
    }
    return keep
  }
}

/// The input must be closed before sampling a backdrop. Ordinary effects stay in the draw pass.
package enum GPUTargetStep {
  case draw(Range<Int>, clear: Bool)
  case blur(Int)
  case effect(Int, GPUEffectPayload)
}

extension GPUPreparedLayers {
  package func encodeTarget(
    range: Range<Int>,
    clear: Bool,
    instances: borrowing [GPUInstance],
    effects: EffectFrame,
    encode: (GPUTargetStep) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) {
    let bounds = range.clamped(to: 0..<instances.count)
    var needClear = clear
    var cursor = bounds.lowerBound
    var start = cursor
    while cursor < bounds.upperBound {
      if let index = scopeByBegin[cursor] {
        let scope = layerPlan.scopes[index]
        cursor =
          scope.disposition == .inline ? cursor + 1 : min(scope.endIndex + 1, bounds.upperBound)
        continue
      }
      let step: GPUTargetStep
      let instance = instances[cursor]
      switch PinnedSpanPlanner.decodeKind(instance) {
      case .backdropBlur:
        step = .blur(cursor)
      case .effect:
        guard let slot = instance.effectSlot(count: effects.count),
          effects[slot].needsBackdrop
        else {
          cursor += 1
          continue
        }
        step = .effect(cursor, effects[slot])
      default:
        cursor += 1
        continue
      }
      if start < cursor || needClear {
        try encode(.draw(start..<cursor, clear: needClear))
        needClear = false
      }
      try encode(step)
      cursor += 1
      start = cursor
    }
    if start < bounds.upperBound || needClear {
      try encode(.draw(start..<bounds.upperBound, clear: needClear))
    }
  }
}

extension GPUInstance {
  package func effectSlot(count: Int) -> Int? {
    let raw = Double(params.x)
    guard raw.isFinite, raw >= -0.5, raw < Double(count) else { return nil }
    let slot = Int(raw.rounded())
    return slot >= 0 && slot < count ? slot : nil
  }
}

extension GPUEffectPayload {
  package var isDrawable: Bool {
    timing.w.isFinite && timing.w > 0.0 && rect.x.isFinite && rect.y.isFinite
      && rect.z.isFinite && rect.w.isFinite && rect.z > 0.0 && rect.w > 0.0
  }
}

package enum GPUFramePasses {
  /// Downsample to the first level spanning the requested variance. Only the first upsample
  /// mixes in the adjacent level, and each finer level then receives the full result.
  package static func dualFilter<Texture>(
    source: Texture, sigma: Float,
    encode: (Texture, Texture?, Int, Float) throws(SerenaGPUError) -> Texture
  ) throws(SerenaGPUError) -> Texture {
    let sigmas = LinearFramebuffer.dualFilterSigmas
    let topMax = sigmas.count - 1
    let clamped = sigma.isFinite ? min(max(sigma, sigmas[0]), sigmas[topMax]) : sigmas[0]
    var targetLevel = topMax
    for level in 1...topMax where clamped <= sigmas[level] {
      targetLevel = level
      break
    }
    let sigmaLo = sigmas[targetLevel - 1]
    let sigmaHi = sigmas[targetLevel]
    let denom = max(sigmaHi * sigmaHi - sigmaLo * sigmaLo, 1e-6)
    let share = min(max((clamped * clamped - sigmaLo * sigmaLo) / denom, 0.0), 1.0)
    var chain: [Texture] = []
    chain.reserveCapacity(targetLevel + 1)
    var result = source
    for level in 0...targetLevel {
      result = try encode(result, nil, level, 0)
      chain.append(result)
    }
    for level in stride(from: targetLevel - 1, through: 0, by: -1) {
      let weight: Float = level + 1 == targetLevel ? share : 1
      result = try encode(result, chain[level], level, weight)
    }
    return result
  }

  package static func renderDamage(
    instances: Span<GPUInstance>, rects: [PixelRect], width: Int, height: Int,
    encode: (PixelRect, [Range<Int>]) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) {
    let viewport = SIMD2(Float(width), Float(height))
    let culled = DamagePlanner.cullInstances(instances: instances, to: rects, viewport: viewport)
    let bounds = PixelRect(x0: 0, y0: 0, x1: width, y1: height)
    for (index, rect) in rects.enumerated() {
      let clamped = rect.intersected(with: bounds)
      guard !clamped.isEmpty else { continue }
      try encode(clamped, culled[index])
    }
  }
}

/// Draws are emitted directly to the active pass, without allocating an intermediate run list.
package enum GPUActiveDraw<Texture> {
  case primitives(Range<Int>, glyphPage: Int, imagePage: Int)
  case external(Int, ExternalTextureID)
  case composite(Int, Texture, isDstIn: Bool)
  case effect(Int, slot: Int)
}

/// Keep mutable batching state on the stack, including in unoptimized builds.
private struct PrimitiveRun {
  var start: Int
  var glyphPage: Int?
  var imagePage: Int?

  mutating func flush<Texture>(
    until cursor: Int, _ encode: (GPUActiveDraw<Texture>) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) {
    if start < cursor {
      try encode(.primitives(start..<cursor, glyphPage: glyphPage ?? 0, imagePage: imagePage ?? 0))
    }
    glyphPage = nil
    imagePage = nil
  }
}

extension GPUPreparedLayers {
  package func encodeActivePass(
    range: Range<Int>, instances: borrowing [GPUInstance], effects: EffectFrame,
    encode: (GPUActiveDraw<Texture>) throws(SerenaGPUError) -> Void
  ) throws(SerenaGPUError) {
    let bounds = range.clamped(to: 0..<instances.count)
    var cursor = bounds.lowerBound
    var run = PrimitiveRun(start: cursor)

    while cursor < bounds.upperBound {
      if let index = scopeByBegin[cursor] {
        try run.flush(until: cursor, encode)
        let scope = layerPlan.scopes[index]
        switch scope.disposition {
        case .inline:
          cursor += 1
        case .skip:
          cursor = min(scope.endIndex + 1, bounds.upperBound)
        case .render, .cached:
          if let composite = compositeIndices[scope.index], let texture = layerTextures[scope.index]
          {
            try encode(.composite(composite, texture, isDstIn: scope.isDstIn))
          }
          cursor = min(scope.endIndex + 1, bounds.upperBound)
        }
        run.start = cursor
        continue
      }
      let instance = instances[cursor]
      switch PinnedSpanPlanner.decodeKind(instance) {
      case .layer, .layerEnd, .backdropBlur:
        // Unplanned structural markers never draw as ordinary textured quads.
        try run.flush(until: cursor, encode)
        run.start = cursor + 1
      case .effect:
        try run.flush(until: cursor, encode)
        if let slot = instance.effectSlot(count: effects.count), !effects[slot].needsBackdrop {
          try encode(.effect(cursor, slot: slot))
        }
        run.start = cursor + 1
      case .glyph where instance.radii.w <= 0:
        let page = clampedInt(instance.params.z, min: -1, max: 1_000_000)
        if let glyphPage = run.glyphPage, glyphPage != page {
          try run.flush(until: cursor, encode)
          run.start = cursor
        }
        run.glyphPage = page
      case .image:
        if let id = instance.externalTextureID {
          try run.flush(until: cursor, encode)
          try encode(.external(cursor, id))
          cursor += 1
          run.start = cursor
          continue
        }
        let page = clampedInt(instance.params.x, min: -1, max: 1_000_000)
        if let imagePage = run.imagePage, imagePage != page {
          try run.flush(until: cursor, encode)
          run.start = cursor
        }
        run.imagePage = page
      default:
        break
      }
      cursor += 1
    }
    try run.flush(until: cursor, encode)
  }
}
