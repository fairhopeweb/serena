import SerenaRef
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

/// Zero-allocation monotonic clock helper for `MetalSubmitTimings`.
internal enum MetalClock {
  @inlinable
  static func now() -> ContinuousClock.Instant {
    ContinuousClock.now
  }

  @inlinable
  static func elapsedMs(
    since start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant = ContinuousClock.now
  ) -> Double {
    let duration = start.duration(to: end)
    let (seconds, attoseconds) = duration.components
    let ms = Double(seconds) * 1_000.0 + Double(attoseconds) / 1_000_000_000_000_000.0
    return ms.isFinite ? max(ms, 0.0) : 0.0
  }
}

/// 64-byte uniform struct matching `BackdropLevelUniform` in `MetalShaders.swift`.
internal struct MetalBackdropLevelUniform: BitwiseCopyable {
  var w: SIMD4<Float>
  var region: SIMD4<Float>
  var map: SIMD4<Float>
  var place: SIMD4<Float>
}

/// 2080-byte uniform struct matching `LayerBlurUniforms` in `MetalShaders.swift`.
internal struct MetalLayerBlurUniforms: BitwiseCopyable {
  var config: SIMD4<Float>
  var mapping: SIMD4<Float>
  var taps: InlineArray<128, SIMD4<Float>>
}

/// Homogeneous kind-pinned pipeline split planner matching `SerenaGPU.PinnedSpanPlanner`.
internal enum MetalPinnedPlanner {
  static let maxRuns = 64
  static let minAverageRunLength = 8

  enum SpanPlan {
    case singleUber(Range<Int>)
    case pinnedRuns([(range: Range<Int>, kind: PrimitiveKind?)])
  }

  @inlinable
  static func isPinnedKind(_ kind: PrimitiveKind) -> Bool {
    kind == .rect || kind == .shadow || kind == .glyph
  }

  @inlinable
  static func decodeKind(_ instance: GPUInstance) -> PrimitiveKind? {
    let raw = instance.params.y
    guard raw.isFinite && raw >= 0.0 && raw <= 255.0 else { return nil }
    let rounded = Int((raw + 0.5).rounded(.down))
    guard abs(raw - Float(rounded)) < 1e-4 else { return nil }
    return PrimitiveKind(rawValue: UInt8(rounded))
  }

  static func fewRuns(instances: [GPUInstance], range: Range<Int>) -> Bool {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    let len = hi - lo
    guard len > 0 else { return false }

    var runCount = 0
    var cursor = lo
    while cursor < hi {
      let first = decodeKind(instances[cursor])
      cursor += 1
      while cursor < hi && decodeKind(instances[cursor]) == first {
        cursor += 1
      }
      runCount += 1
      if runCount > maxRuns { return false }
    }
    return runCount <= 1 || (runCount <= maxRuns && runCount * minAverageRunLength <= len)
  }

  static func plan(
    instances: [GPUInstance],
    range: Range<Int>,
    pinnedAvailable: Bool,
    isMainFrameTarget: Bool,
    isLCDDualSource: Bool
  ) -> SpanPlan {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    let clamped = lo..<hi
    guard !clamped.isEmpty else { return .singleUber(clamped) }
    guard pinnedAvailable && isMainFrameTarget && !isLCDDualSource,
      fewRuns(instances: instances, range: clamped)
    else {
      return .singleUber(clamped)
    }

    var planned: [(range: Range<Int>, kind: PrimitiveKind?)] = []
    var hasAnyPinned = false
    var cursor = lo
    while cursor < hi {
      let start = cursor
      let first = decodeKind(instances[cursor])
      cursor += 1
      while cursor < hi && decodeKind(instances[cursor]) == first {
        cursor += 1
      }
      if let kind = first, isPinnedKind(kind) {
        hasAnyPinned = true
        planned.append((range: start..<cursor, kind: kind))
      } else if let last = planned.last, last.kind == nil {
        planned[planned.count - 1] = (range: last.range.lowerBound..<cursor, kind: nil)
      } else {
        planned.append((range: start..<cursor, kind: nil))
      }
    }
    return hasAnyPinned ? .pinnedRuns(planned) : .singleUber(clamped)
  }
}

/// World-space bounding helpers matching `LayerPlanner` and `DamagePlanner`.
internal enum MetalLayerBounds {
  static func clampedInt(_ value: Float, min lo: Int, max hi: Int) -> Int {
    guard lo <= hi else { return lo }
    if value.isNaN { return lo }
    let safeLo = max(lo, -1_073_741_824)
    let safeHi = min(hi, 1_073_741_824)
    if value <= Float(safeLo) { return lo }
    if value >= Float(safeHi) { return hi }
    return Int(value)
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

  static func decodeLayerScale(
    _ inst: GPUInstance
  ) -> (pivot: SIMD2<Float>, scale: SIMD2<Float>)? {
    guard inst.params.w == 0.0 else { return nil }
    guard inst.uv.z != 0.0 || inst.uv.w != 0.0 else { return nil }
    let sx: Float = (inst.uv.z.isFinite && inst.uv.z != 0.0) ? inst.uv.z : 1.0
    let sy: Float = (inst.uv.w.isFinite && inst.uv.w != 0.0) ? inst.uv.w : 1.0
    guard abs(sx - 1.0) > 1e-5 || abs(sy - 1.0) > 1e-5 else { return nil }
    let px = inst.uv.x.isFinite ? inst.uv.x : 0.0
    let py = inst.uv.y.isFinite ? inst.uv.y : 0.0
    return (SIMD2(px, py), SIMD2(sx, sy))
  }

  static func scaledLayerRect(
    src: SIMD4<Float>,
    pivot: SIMD2<Float>,
    scale: SIMD2<Float>
  ) -> (dst: SIMD4<Float>, flipX: Bool, flipY: Bool) {
    let x0 = pivot.x + scale.x * (src.x - pivot.x)
    let x1 = pivot.x + scale.x * (src.x + src.z - pivot.x)
    let y0 = pivot.y + scale.y * (src.y - pivot.y)
    let y1 = pivot.y + scale.y * (src.y + src.w - pivot.y)
    let loX = min(x0, x1)
    let loY = min(y0, y1)
    return (SIMD4<Float>(loX, loY, abs(x1 - x0), abs(y1 - y0)), scale.x < 0.0, scale.y < 0.0)
  }

  static func unionEdges(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    if a.z <= a.x || a.w <= a.y { return b }
    if b.z <= b.x || b.w <= b.y { return a }
    return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
  }

  static func rotatedRectBounds(
    rect: SIMD4<Float>,
    angle: Float,
    pad: Float = 1.0
  ) -> SIMD4<Float> {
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

  static func primitiveEdges(_ inst: GPUInstance, kind: PrimitiveKind) -> SIMD4<Float>? {
    switch kind {
    case .segment:
      let pad = min(max(inst.params.x, 0.5), 4_096.0) + 1.5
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

/// Partial-damage scissor-rect instance culler matching `DamagePlanner.cullInstances`.
internal enum MetalDamageCuller {
  static let cullGapBridge = 16

  static func cullInstances(
    instances: [GPUInstance],
    count: Int,
    to rects: [PixelRect],
    viewport: SIMD2<Float>
  ) -> [[Range<Int>]] {
    let width = MetalLayerBounds.clampedInt(viewport.x.rounded(.down), min: 0, max: 1_073_741_824)
    let height = MetalLayerBounds.clampedInt(viewport.y.rounded(.down), min: 0, max: 1_073_741_824)
    let limit = min(max(count, 0), instances.count)
    guard !rects.isEmpty && limit > 0 else {
      return rects.map { _ in [] }
    }
    let units = buildUnits(from: instances, limit: limit, width: width, height: height)
    return rects.map { dirty in
      var runs: [Range<Int>] = []
      for (unitRange, bounds) in units {
        let touches =
          !bounds.isEmpty && (bounds.x0 - 1) < dirty.x1 && dirty.x0 < (bounds.x1 + 1)
          && (bounds.y0 - 1) < dirty.y1 && dirty.y0 < (bounds.y1 + 1)
        if !touches { continue }
        if let last = runs.last, unitRange.lowerBound - last.upperBound <= cullGapBridge {
          runs[runs.count - 1] = last.lowerBound..<unitRange.upperBound
        } else {
          runs.append(unitRange)
        }
      }
      return runs
    }
  }

  private static func buildUnits(
    from instances: [GPUInstance],
    limit: Int,
    width: Int,
    height: Int
  ) -> [(Range<Int>, PixelRect)] {
    var units: [(Range<Int>, PixelRect)] = []
    var idx = 0
    while idx < limit {
      let start = idx
      var bounds = instanceBounds(instances[idx], width: width, height: height)
      if MetalPinnedPlanner.decodeKind(instances[idx]) == .layer {
        var depth = 1
        while depth > 0 && idx + 1 < limit {
          idx += 1
          bounds = unionRect(bounds, instanceBounds(instances[idx], width: width, height: height))
          let kind = MetalPinnedPlanner.decodeKind(instances[idx])
          if kind == .layer { depth += 1 } else if kind == .layerEnd { depth -= 1 }
        }
      }
      idx += 1
      units.append((start..<idx, bounds))
    }
    return units
  }

  private static func instanceBounds(_ inst: GPUInstance, width: Int, height: Int) -> PixelRect {
    guard let kind = MetalPinnedPlanner.decodeKind(inst),
      let w = MetalLayerBounds.primitiveEdges(inst, kind: kind),
      w.x.isFinite && w.y.isFinite && w.z.isFinite && w.w.isFinite
    else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let rect = PixelRect(
      x0: MetalLayerBounds.clampedInt(w.x.rounded(.down), min: 0, max: width),
      y0: MetalLayerBounds.clampedInt(w.y.rounded(.down), min: 0, max: height),
      x1: MetalLayerBounds.clampedInt(w.z.rounded(.up), min: 0, max: width),
      y1: MetalLayerBounds.clampedInt(w.w.rounded(.up), min: 0, max: height)
    )
    if inst.clip == GPUInstance.noClip { return rect }
    let clipRect = PixelRect(
      x0: MetalLayerBounds.clampedInt((inst.clip.x - 1.0).rounded(.down), min: 0, max: width),
      y0: MetalLayerBounds.clampedInt((inst.clip.y - 1.0).rounded(.down), min: 0, max: height),
      x1: MetalLayerBounds.clampedInt((inst.clip.z + 1.0).rounded(.up), min: 0, max: width),
      y1: MetalLayerBounds.clampedInt((inst.clip.w + 1.0).rounded(.up), min: 0, max: height)
    )
    return rect.intersected(with: clipRect)
  }

  private static func unionRect(_ a: PixelRect, _ b: PixelRect) -> PixelRect {
    if a.isEmpty { return b }
    if b.isEmpty { return a }
    return PixelRect(
      x0: min(a.x0, b.x0), y0: min(a.y0, b.y0), x1: max(a.x1, b.x1), y1: max(a.y1, b.y1))
  }
}
