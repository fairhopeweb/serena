import Serena

@AppActor
struct ElevationProfile: View {
  let guide: TrailGuide

  var body: some View {
    let trail = guide.trail
    let selected = guide.selected
    let stops = trail.stops.map { position($0, on: trail) }
    return VStack(spacing: 0) {
      Canvas { context, _ in
        drawProfile(&context, stops: stops, selected: selected)
      }
      .frame(width: 328, height: 88)
      ForEach(stops.indices, id: \.self) { index in
        profileButton(index, stops: stops)
      }
    }
    .frame(width: 328, height: 88)
    .id("profile")
    .accessibilityLabel("Profile at \(guide.stop.name)")
  }

  private func position(_ stop: Waypoint, on trail: Trail) -> SIMD2<Float> {
    let progress = (Float(stop.distance) ?? 0) / (Float(trail.length) ?? 1)
    let x = 5 + progress * 318
    let y = 78 - Float(stop.altitude - 1_540) * 0.078
    return SIMD2(x, y)
  }

  private func drawProfile(
    _ context: inout GraphicsContext, stops: [SIMD2<Float>], selected: Int
  ) {
    for y: Float in [16, 48, 80] {
      context.strokeLine(from: [0, y], to: [328, y], color: Paper.rule)
    }
    for leg in 1..<stops.count {
      let start = stops[leg - 1]
      let end = stops[leg]
      let dips: [Float] = [0, 1, -2, -1, -5, 0, 3, -2, -3, -7, -4, -5, -2, 2, -2, 1, 0]
      var previous = start
      for i in 1..<dips.count {
        let t = Float(i) / Float(dips.count - 1)
        var next = start + (end - start) * t
        next.y += leg.isMultiple(of: 2) ? dips[i] : -dips[i]
        let columns = Int((next.x - previous.x).rounded(.up))
        for j in 0..<columns {
          let point = previous + (next - previous) * (Float(j) / Float(columns))
          context.strokeLine(from: point, to: [point.x, 85], width: 1.8, color: Paper.pine)
        }
        context.strokeLine(from: previous, to: next, width: 1.8, color: Paper.ink)
        previous = next
      }
    }
    let focus = stops[selected]
    context.strokeLine(from: [focus.x, 2], to: [focus.x, 86], width: 2, color: Paper.flame)
  }

  private func profileButton(_ index: Int, stops: [SIMD2<Float>]) -> some View {
    let stop = guide.trail.stops[index]
    let active = index == guide.selected
    let mark = stops[index]
    let left = index == 0 ? 0 : (mark.x + stops[index - 1].x) / 2
    let right = index == stops.count - 1 ? 328 : (mark.x + stops[index + 1].x) / 2
    let point = mark - SIMD2<Float>(left, 0)
    return Button(action: { guide.select(index) }) {
      Canvas { context, _ in
        context.fillCircle(center: point, radius: active ? 7 : 4.7, color: Paper.cream)
        context.fillCircle(
          center: point, radius: active ? 5 : 3.4, color: active ? Paper.flame : Paper.ink)
      }
      .frame(width: right - left, height: 88)
    }
    .buttonStyle(.plain)
    .frame(width: right - left, height: 88)
    .id("profile-stop-\(index + 1)")
    .accessibilityLabel("Elevation at \(stop.name)")
    .accessibilityValue(stop.elevation)
    .position(.absolute, insets: .init(top: 0, left: left))
  }
}
