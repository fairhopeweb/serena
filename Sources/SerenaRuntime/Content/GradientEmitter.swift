import SerenaCore
import SerenaRender

extension NodeGradient {
  /// Returns a copy with multi-stop arrays stably sorted and sanitized to `[0, 1]` once at commit
  /// staging so `@RenderActor` emits gradient slices with zero per-frame sorting allocations.
  internal func normalizedForRender() -> Self {
    switch self {
    case .vertical, .radial:
      return self
    case .linear(let stops, let start, let end):
      guard !Self.areStopsCanonical(stops) else { return self }
      return .linear(stops: Self.canonicalizeStops(stops), start: start, end: end)
    case .radialStops(let stops, let center, let startRadius, let endRadius):
      guard !Self.areStopsCanonical(stops) else { return self }
      return .radialStops(
        stops: Self.canonicalizeStops(stops),
        center: center, startRadius: startRadius, endRadius: endRadius
      )
    case .angular(let stops, let center, let startAngle, let endAngle):
      guard !Self.areStopsCanonical(stops) else { return self }
      return .angular(
        stops: Self.canonicalizeStops(stops),
        center: center, startAngle: startAngle, endAngle: endAngle
      )
    }
  }

  internal static func areStopsCanonical(_ stops: [GradientStop]) -> Bool {
    guard let first = stops.first else { return true }
    var prev = first.location
    if !prev.isFinite || prev < 0.0 || prev > 1.0 { return false }
    for idx in 1..<stops.count {
      let loc = stops[idx].location
      if !loc.isFinite || loc < 0.0 || loc > 1.0 || loc < prev { return false }
      prev = loc
    }
    return true
  }

  internal static func canonicalizeStops(_ stops: [GradientStop]) -> [GradientStop] {
    var result: [GradientStop] = []
    result.reserveCapacity(stops.count)
    canonicalizeStops(stops, into: &result)
    return result
  }

  internal static func canonicalizeStops(
    _ stops: [GradientStop],
    into buffer: inout [GradientStop]
  ) {
    buffer.removeAll(keepingCapacity: true)
    buffer.reserveCapacity(stops.count)
    for raw in stops {
      let sanitized = GradientStop(color: raw.color, location: raw.location)
      var insertIdx = buffer.count
      while insertIdx > 0 && buffer[insertIdx - 1].location > sanitized.location {
        insertIdx -= 1
      }
      buffer.insert(sanitized, at: insertIdx)
    }
  }
}

/// Leaf encoder emitting vertical, radial, linear, and angular multi-stop gradients into
/// `UniqueArray<GPUInstance>` using a retained scratch stop buffer for zero steady-frame allocs.
@RenderActor
internal final class GradientEmitter {
  internal var stopsScratch: [GradientStop] = []

  internal func emit(
    _ gradient: NodeGradient,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    borderColor: Color,
    borderWidthPx: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    switch gradient {
    case .vertical(let top, let bottom):
      instances.append(
        GPUInstance(
          rect: rectPx, radii: radiiPx,
          fill: top.scaledOpacity(by: opacity).simd,
          border: .zero,
          params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0.5, 1.0),
          uv: bottom.scaledOpacity(by: opacity).simd,
          clip: clipPx, fade: clipFade
        )
      )
    case .radial(let inner, let outer):
      let halfW = max(rectPx.z * 0.5, 1.0)
      let halfH = max(rectPx.w * 0.5, 1.0)
      instances.append(
        GPUInstance(
          rect: rectPx, radii: radiiPx,
          fill: inner.scaledOpacity(by: opacity).simd,
          border: outer.scaledOpacity(by: opacity).simd,
          params: SIMD4(0, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0),
          uv: SIMD4(halfW, halfH, halfW, halfH),
          clip: clipPx, fade: clipFade
        )
      )
    case .linear(let stops, let start, let end):
      emitLinearMultiStop(
        stops: stops, start: start, end: end, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
      )
    case .radialStops(let stops, let center, let startRadius, let endRadius):
      emitRadialMultiStop(
        stops: stops, center: center, startRadius: startRadius, endRadius: endRadius,
        rectPx: rectPx, radiiPx: radiiPx, clipPx: clipPx, clipFade: clipFade,
        opacity: opacity, scale: scale, into: &instances
      )
    case .angular(let stops, let center, let startAngle, let endAngle):
      emitAngularMultiStop(
        stops: stops, center: center, startAngle: startAngle, endAngle: endAngle,
        rectPx: rectPx, radiiPx: radiiPx, clipPx: clipPx, clipFade: clipFade,
        opacity: opacity, into: &instances
      )
    }
    if borderWidthPx > 0 && borderColor.alpha > 0 {
      SceneEncoder.emitBorderRect(
        rectPx: rectPx, radiiPx: radiiPx, borderColor: borderColor, borderWidthPx: borderWidthPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
      )
    }
  }

  private func withCanonicalStops(
    _ rawStops: [GradientStop],
    _ body: ([GradientStop]) -> Void
  ) {
    if NodeGradient.areStopsCanonical(rawStops) {
      body(rawStops)
      return
    }
    NodeGradient.canonicalizeStops(rawStops, into: &stopsScratch)
    body(stopsScratch)
  }

  private func emitLinearMultiStop(
    stops rawStops: [GradientStop],
    start: SIMD2<Float>,
    end: SIMD2<Float>,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    withCanonicalStops(rawStops) { stops in
      guard let first = stops.first else { return }
      if stops.count == 1 {
        Self.emitSolidFallback(
          color: first.color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let p0 = SIMD2<Float>(
        rectPx.x + (start.x.isFinite ? start.x : 0.0) * rectPx.z,
        rectPx.y + (start.y.isFinite ? start.y : 0.0) * rectPx.w
      )
      let p1 = SIMD2<Float>(
        rectPx.x + (end.x.isFinite ? end.x : 0.0) * rectPx.z,
        rectPx.y + (end.y.isFinite ? end.y : 0.0) * rectPx.w
      )
      let d = p1 - p0
      let lenSq = d.x * d.x + d.y * d.y
      guard lenSq.isFinite && lenSq > 1e-6 else {
        Self.emitSolidFallback(
          color: stops[stops.count - 1].color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let k = d / lenSq
      let center = SIMD2<Float>(rectPx.x + rectPx.z * 0.5, rectPx.y + rectPx.w * 0.5)
      let centerT = (center.x - p0.x) * k.x + (center.y - p0.y) * k.y
      let uv = SIMD4<Float>(k.x, k.y, 0.0, centerT.isFinite ? (centerT - 0.5) : 0.0)
      Self.emitSlices(
        stops: stops, locationOffset: 0.0, locationScale: 1.0, reverse: false,
        uv: uv, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
      )
    }
  }

  private func emitRadialMultiStop(
    stops rawStops: [GradientStop],
    center: SIMD2<Float>,
    startRadius: Float,
    endRadius: Float,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    scale: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    withCanonicalStops(rawStops) { stops in
      guard let first = stops.first else { return }
      if stops.count == 1 {
        Self.emitSolidFallback(
          color: first.color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let cx = (center.x.isFinite ? center.x : 0.5) * rectPx.z
      let cy = (center.y.isFinite ? center.y : 0.5) * rectPx.w
      let r0 = (startRadius.isFinite ? max(startRadius, 0.0) : 0.0) * scale
      let r1 = (endRadius.isFinite ? max(endRadius, 0.0) : 0.0) * scale
      guard r1.isFinite && r1 > 1e-6 else {
        Self.emitSolidFallback(
          color: stops[stops.count - 1].color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let uv = SIMD4<Float>(cx, cy, r1, r1)
      if r0 >= r1 - 1e-6 {
        instances.append(
          GPUInstance(
            rect: rectPx, radii: radiiPx,
            fill: first.color.scaledOpacity(by: opacity).simd,
            border: stops[stops.count - 1].color.scaledOpacity(by: opacity).simd,
            params: SIMD4(1.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0),
            uv: uv, clip: clipPx, fade: clipFade
          )
        )
        return
      }
      let base = min(max(r0 / r1, 0.0), 1.0)
      Self.emitSlices(
        stops: stops, locationOffset: base, locationScale: 1.0 - base, reverse: false,
        uv: uv, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
      )
    }
  }

  private func emitAngularMultiStop(
    stops rawStops: [GradientStop],
    center: SIMD2<Float>,
    startAngle: Float,
    endAngle: Float,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    withCanonicalStops(rawStops) { stops in
      guard let first = stops.first else { return }
      if stops.count == 1 {
        Self.emitSolidFallback(
          color: first.color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let a0 = startAngle.isFinite ? startAngle : 0.0
      let a1 = endAngle.isFinite ? endAngle : (a0 + 2.0 * Float.pi)
      let rawSweep = a1 - a0
      guard rawSweep.isFinite && abs(rawSweep) > 1e-6 else {
        Self.emitSolidFallback(
          color: stops[stops.count - 1].color, rectPx: rectPx, radiiPx: radiiPx,
          clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
        )
        return
      }
      let reverse = rawSweep < 0.0
      let effectiveStart = reverse ? a1 : a0
      let sweepFrac = min(abs(rawSweep) / (2.0 * Float.pi), 1.0)
      let cx = (center.x.isFinite ? center.x : 0.5) * rectPx.z
      let cy = (center.y.isFinite ? center.y : 0.5) * rectPx.w
      let uv = SIMD4<Float>(cx, cy, -1.0, effectiveStart + Float.pi * 0.5)
      Self.emitSlices(
        stops: stops, locationOffset: 0.0, locationScale: sweepFrac, reverse: reverse,
        uv: uv, rectPx: rectPx, radiiPx: radiiPx,
        clipPx: clipPx, clipFade: clipFade, opacity: opacity, into: &instances
      )
    }
  }

  private static func emitSlices(
    stops: [GradientStop],
    locationOffset: Float,
    locationScale: Float,
    reverse: Bool,
    uv: SIMD4<Float>,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    let count = stops.count
    let lastSliceIndex = count - 2
    for idx in 0...lastSliceIndex {
      let isFirst = idx == 0
      let isLast = idx == lastSliceIndex
      let s0 = reverse ? stops[count - 1 - idx] : stops[idx]
      let s1 = reverse ? stops[count - 2 - idx] : stops[idx + 1]
      let raw0 = reverse ? (1.0 - s0.location) : s0.location
      let raw1 = reverse ? (1.0 - s1.location) : s1.location
      let t0 = min(max(locationOffset + raw0 * locationScale, 0.0), 1.0)
      let t1 = min(max(locationOffset + raw1 * locationScale, 0.0), 1.0)
      if !isFirst && !isLast && t1 <= t0 + 1e-6 { continue }
      let p0 = isFirst ? t0 : (t0 + 2.0)
      let p3 = isLast ? t1 : (t1 + 2.0)
      instances.append(
        GPUInstance(
          rect: rectPx, radii: radiiPx,
          fill: s0.color.scaledOpacity(by: opacity).simd,
          border: s1.color.scaledOpacity(by: opacity).simd,
          params: SIMD4(p0, PrimitiveKind.radialGradient.shaderValue, 0.5, p3),
          uv: uv, clip: clipPx, fade: clipFade
        )
      )
    }
  }

  private static func emitSolidFallback(
    color: Color,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    clipPx: SIMD4<Float>,
    clipFade: SIMD4<UInt32>,
    opacity: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    let scaled = color.scaledOpacity(by: opacity)
    guard scaled.alpha > 0.0 else { return }
    instances.append(
      GPUInstance(
        rect: rectPx, radii: radiiPx, fill: scaled.simd, border: .zero,
        params: SIMD4(0.0, PrimitiveKind.rect.shaderValue, 0.5, opacity),
        uv: .zero, clip: clipPx, fade: clipFade
      )
    )
  }
}
