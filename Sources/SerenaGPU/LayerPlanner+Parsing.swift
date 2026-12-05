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

/// Safely converts any `Float` (including `NaN`, `±infinity`, or values past `Int` range) to a
/// clamped `Int` in `[lo, hi]` without trapping.
@inlinable
internal func clampedInt(_ value: Float, min lo: Int, max hi: Int) -> Int {
  guard lo <= hi else { return lo }
  if value.isNaN { return lo }
  let safeLo = max(lo, -1_073_741_824)
  let safeHi = min(hi, 1_073_741_824)
  if value <= Float(safeLo) { return lo }
  if value >= Float(safeHi) { return hi }
  return Int(value)
}

/// Computes the world-space axis-aligned bounding box `[minX, minY, maxX, maxY]` of `rect` rotated
/// by `angle` radians about its center, expanded by `pad` pixels.
internal func rotatedRectBounds(rect: SIMD4<Float>, angle: Float, pad: Float = 1.0) -> SIMD4<Float>
{
  let minX = rect.x
  let minY = rect.y
  let maxX = rect.x + rect.z
  let maxY = rect.y + rect.w
  let cx = minX + rect.z * 0.5
  let cy = minY + rect.w * 0.5
  let c = cosf(angle)
  let s = sinf(angle)
  let xs = [minX, maxX, maxX, minX]
  let ys = [minY, minY, maxY, maxY]
  var loX = Float.greatestFiniteMagnitude
  var loY = Float.greatestFiniteMagnitude
  var hiX = -Float.greatestFiniteMagnitude
  var hiY = -Float.greatestFiniteMagnitude
  for k in 0..<4 {
    let qx = xs[k] - cx
    let qy = ys[k] - cy
    let rx = cx + c * qx - s * qy
    let ry = cy + s * qx + c * qy
    loX = min(loX, rx)
    loY = min(loY, ry)
    hiX = max(hiX, rx)
    hiY = max(hiY, ry)
  }
  return SIMD4(loX - pad, loY - pad, hiX + pad, hiY + pad)
}

extension LayerPlanner {
  func oldestIndex(in targets: [LayerTargetDescriptor]) -> Int {
    var bestIdx = 0
    var bestStamp = targets[0].lastUsedFrame
    for idx in 1..<targets.count where targets[idx].lastUsedFrame < bestStamp {
      bestStamp = targets[idx].lastUsedFrame
      bestIdx = idx
    }
    return bestIdx
  }

  func isCoveredByParent(_ parent: LayerDisposition?) -> Bool {
    switch parent {
    case .skip, .cached:
      return true
    case .inline, .render, .none:
      return false
    }
  }

  func clampedTargetRect(
    _ rect: SIMD4<Float>,
    viewport: SIMD2<Float>,
    hasCache: Bool
  ) -> SIMD4<Float> {
    if hasCache { return rect }
    let x0 = max(rect.x.rounded(.down), 0.0)
    let y0 = max(rect.y.rounded(.down), 0.0)
    let x1 = min((rect.x + rect.z).rounded(.up), max(viewport.x, 0.0))
    let y1 = min((rect.y + rect.w).rounded(.up), max(viewport.y, 0.0))
    return SIMD4(x0, y0, max(x1 - x0, 0.0), max(y1 - y0, 0.0))
  }

  func buildFramePlan(
    parsed: [ParsedLayerScope],
    splits: [PassSplitMarker],
    hasUnbalanced: Bool,
    dispositions: [LayerDisposition],
    allocationsThisFrame: UInt64
  ) -> LayerFramePlan {
    var outScopes: [PlannedLayerScope] = []
    outScopes.reserveCapacity(parsed.count)
    var hasIsolated = false
    var hasTurned = false
    var hasBlurOrEffect = !splits.isEmpty
    for idx in parsed.indices {
      let p = parsed[idx]
      let d = dispositions[idx]
      if case .render = d { hasIsolated = true }
      if case .cached = d { hasIsolated = true }
      if p.isTurned { hasTurned = true }
      if p.blurSigma > 0.05 { hasBlurOrEffect = true }
      outScopes.append(
        PlannedLayerScope(
          index: idx,
          beginIndex: p.beginIndex,
          endIndex: p.endIndex,
          parentIndex: p.parentIndex,
          depth: p.depth,
          disposition: d,
          blurSigma: p.blurSigma,
          isAdditive: p.isAdditive,
          isTurned: p.isTurned
        )
      )
    }
    let activeCount = active.count { $0 != nil }
    return LayerFramePlan(
      scopes: outScopes,
      splits: splits,
      hasUnbalancedScopes: hasUnbalanced,
      hasIsolatedLayers: hasIsolated,
      hasTurnedLayers: hasTurned,
      hasBlurOrEffect: hasBlurOrEffect,
      activeTargetCount: activeCount,
      retainedBytes: retainedBytes,
      spareBytes: spareBytes,
      targetAllocationsThisFrame: allocationsThisFrame
    )
  }

  func parseScopes(
    instances: Span<GPUInstance>
  ) -> (scopes: [ParsedLayerScope], splits: [PassSplitMarker], hasUnbalanced: Bool) {
    var scopes: [ParsedLayerScope] = []
    var splits: [PassSplitMarker] = []
    var openStack: [Int] = []
    var hasUnbalanced = false

    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard let kind = PinnedSpanPlanner.decodeKind(inst) else { continue }
      switch kind {
      case .layer:
        let scope = makeParsedScope(inst, at: idx, openStack: openStack)
        openStack.append(scopes.count)
        scopes.append(scope)
      case .layerEnd:
        if let closedIdx = openStack.popLast() {
          closeParsedScope(closedIdx, at: idx, in: &scopes)
        } else {
          hasUnbalanced = true
        }
      case .backdropBlur:
        splits.append(
          PassSplitMarker(
            instanceIndex: idx, kind: .backdropBlur, enclosingLayerIndex: openStack.last))
        accumulateEdges(inst, kind: .backdropBlur, openStack: openStack, in: &scopes)
      case .effect:
        splits.append(
          PassSplitMarker(instanceIndex: idx, kind: .effect, enclosingLayerIndex: openStack.last))
        accumulateEdges(inst, kind: .effect, openStack: openStack, in: &scopes)
      default:
        accumulateEdges(inst, kind: kind, openStack: openStack, in: &scopes)
      }
    }

    if let firstOpen = openStack.first {
      hasUnbalanced = true
      let lastIdx = max(instances.count - 1, 0)
      for openIdx in openStack { scopes[openIdx].endIndex = lastIdx }
      for idx in firstOpen..<scopes.count { scopes[idx].hidden = true }
    }
    return (scopes, splits, hasUnbalanced)
  }

  private func makeParsedScope(
    _ inst: GPUInstance,
    at index: Int,
    openStack: [Int]
  ) -> ParsedLayerScope {
    let cacheKey: LayerCacheKey? = inst.params.w == 1.0 ? Self.decodeCacheKey(inst.uv) : nil
    let sigma = (inst.params.z.isFinite && inst.params.z > 0.0) ? min(inst.params.z, 256.0) : 0.0
    return ParsedLayerScope(
      beginIndex: index,
      endIndex: index,
      parentIndex: openStack.last,
      depth: openStack.count,
      edges: Self.initialEdges(for: inst),
      clip: inst.clip,
      fade: inst.fade,
      opacity: inst.fill.w.isFinite ? min(max(inst.fill.w, 0.0), 1.0) : 0.0,
      isAdditive: inst.params.x == 1.0,
      blurSigma: sigma,
      isTurned: inst.border.y.isFinite && inst.border.y != 0.0,
      hasHole: cacheKey == nil && inst.radii.w.isFinite && inst.radii.w > 0.0,
      cacheKey: cacheKey,
      hidden: false
    )
  }

  private func closeParsedScope(
    _ closedIdx: Int, at index: Int, in scopes: inout [ParsedLayerScope]
  ) {
    scopes[closedIdx].endIndex = index
    let sigma = scopes[closedIdx].blurSigma
    let pad = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 0.0
    if pad > 0.0 && scopes[closedIdx].edges.z > scopes[closedIdx].edges.x {
      scopes[closedIdx].edges += SIMD4(-pad, -pad, pad, pad)
    }
    if let parentIdx = scopes[closedIdx].parentIndex {
      scopes[parentIdx].edges = Self.unionEdges(scopes[parentIdx].edges, scopes[closedIdx].edges)
    }
  }

  private func accumulateEdges(
    _ inst: GPUInstance,
    kind: PrimitiveKind,
    openStack: [Int],
    in scopes: inout [ParsedLayerScope]
  ) {
    if let top = openStack.last, let b = Self.primitiveEdges(inst, kind: kind) {
      scopes[top].edges = Self.unionEdges(scopes[top].edges, b)
    }
  }

  static func decodeCacheKey(_ uv: SIMD4<Float>) -> LayerCacheKey {
    let nodeID = UInt64(uv.x.bitPattern) | (UInt64(uv.y.bitPattern) << 32)
    let signature = UInt64(uv.z.bitPattern) | (UInt64(uv.w.bitPattern) << 32)
    return LayerCacheKey(nodeID: nodeID, signature: signature)
  }

  static func initialEdges(for inst: GPUInstance) -> SIMD4<Float> {
    if inst.rect.z > 0.0 && inst.rect.w > 0.0 && inst.rect.x.isFinite && inst.rect.y.isFinite {
      return SIMD4(inst.rect.x, inst.rect.y, inst.rect.x + inst.rect.z, inst.rect.y + inst.rect.w)
    }
    return SIMD4(
      Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude,
      -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude
    )
  }

  static func unionEdges(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    if a.z <= a.x || a.w <= a.y { return b }
    if b.z <= b.x || b.w <= b.y { return a }
    return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
  }

  static func rectFromEdges(_ edges: SIMD4<Float>) -> SIMD4<Float> {
    guard edges.x.isFinite && edges.y.isFinite && edges.z.isFinite && edges.w.isFinite,
      edges.z > edges.x && edges.w > edges.y
    else {
      return .zero
    }
    return SIMD4(edges.x, edges.y, edges.z - edges.x, edges.w - edges.y)
  }

  static func primitiveEdges(_ inst: GPUInstance, kind: PrimitiveKind) -> SIMD4<Float>? {
    switch kind {
    case .segment:
      let pad = min(max(inst.params.x, 0.5), 4096.0) + 1.5
      return SIMD4(
        min(inst.radii.x, inst.radii.z) - pad, min(inst.radii.y, inst.radii.w) - pad,
        max(inst.radii.x, inst.radii.z) + pad, max(inst.radii.y, inst.radii.w) + pad
      )
    case .triangle:
      return SIMD4(
        min(min(inst.radii.x, inst.radii.z), inst.uv.x) - 1.5,
        min(min(inst.radii.y, inst.radii.w), inst.uv.y) - 1.5,
        max(max(inst.radii.x, inst.radii.z), inst.uv.x) + 1.5,
        max(max(inst.radii.y, inst.radii.w), inst.uv.y) + 1.5
      )
    case .shadow:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return nil }
      let g = min(max(inst.params.z, 0.0), 512.0) * 3.0 + 1.0
      return SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g
      )
    case .glyph:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return nil }
      let turn = inst.params.x.isFinite ? inst.params.x : 0.0
      if turn != 0.0 {
        return rotatedRectBounds(rect: inst.rect, angle: turn, pad: 1.0)
      }
      let g: Float = inst.radii.w > 0.0 ? 1.0 : 0.0
      return SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g
      )
    case .image, .insetShadow, .backdropBlur, .layer, .effect:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return nil }
      return SIMD4(
        inst.rect.x - 1.0, inst.rect.y - 1.0,
        inst.rect.x + inst.rect.z + 1.0, inst.rect.y + inst.rect.w + 1.0
      )
    case .layerEnd:
      return nil
    default:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else { return nil }
      let soft = inst.params.z.isFinite ? min(max(inst.params.z, 0.0), 512.0) : 0.0
      let g = 1.0 + soft * 2.0
      return SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g
      )
    }
  }
}
