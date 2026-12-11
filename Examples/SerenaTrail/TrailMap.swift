import Serena

/// All survey geometry and button bounds go through the same camera transform.
struct MapCamera {
  let extent: SIMD2<Float>
  let origin: SIMD2<Float>
  let size: SIMD2<Float>

  let scale: Float

  init(size: SIMD2<Float>, focus: SIMD2<Float>, zoom: Int) {
    self.size = size
    let fit = min(size.x / 896, size.y / 800)
    let fill = max(size.x / Survey.size.x, size.y / Survey.size.y)
    let overview = min(max(fit, fill), min(size.x / 812, size.y / 760))
    self.scale = overview * [1, 1.45, 2][zoom]
    self.extent = Survey.size * scale
    let frame = SIMD2<Float>(896, 800) * scale
    let edge = size - frame
    let center = size * 0.5 - focus * scale
    let clamped = SIMD2(min(0, max(edge.x, center.x)), min(0, max(edge.y, center.y)))
    self.origin = (zoom == 0 ? edge * 0.5 : clamped) - Survey.bleed * scale
  }

  func project(_ point: SIMD2<Float>) -> SIMD2<Float> {
    origin + (point + Survey.bleed) * scale
  }

  var kilometer: Float { scale * 100 }

  func compassAnchor(for trail: Trail) -> SIMD2<Float> {
    let occupied = trail.stops.contains { stop in
      let mark = project(stop.point)
      return contains(mark) && mark.x > size.x - 145 && mark.y < 174
    }
    return SIMD2(occupied ? 63 : size.x - 63, 72)
  }

  func rulerAnchor(for trail: Trail) -> SIMD2<Float> {
    let occupied = trail.stops.contains { stop in
      let mark = project(stop.point)
      return contains(mark) && mark.x < 75 + kilometer && mark.y > size.y - 105
    }
    return SIMD2(occupied ? (size.x - kilometer) * 0.5 : 30, size.y - 34)
  }

  func zoomBottomInset(for trail: Trail) -> Float {
    // Leave room for the 44 × 89 controls, the waypoint hit target and a small gap.
    let occupied = trail.stops.contains { stop in
      let mark = project(stop.point)
      return contains(mark) && mark.x > size.x - 100 && mark.y > size.y - 145
    }
    return occupied ? 184 : 28
  }

  func contains(_ point: SIMD2<Float>) -> Bool {
    point.x >= 18 && point.y >= 18 && point.x <= size.x - 18 && point.y <= size.y - 18
  }
}

@AppActor
struct TrailMap: View {
  let guide: TrailGuide

  var body: some View {
    GeometryReader { proxy in
      let camera = MapCamera(size: proxy.size, focus: guide.stop.point, zoom: guide.zoom)
      let map = MapPlate(camera: camera, trail: guide.trail, selected: guide.selected)
      return VStack(spacing: 0) {
        Canvas { context, _ in map.draw(&context) }
          .frame(width: proxy.size.x, height: proxy.size.y)
        ForEach(guide.trail.stops.indices, id: \.self) { index in
          let mark = camera.project(guide.trail.stops[index].point)
          if camera.contains(mark) {
            mapButton(index, at: mark)
          }
        }
        zoomButtons
          .position(
            .absolute, insets: .init(right: 28, bottom: camera.zoomBottomInset(for: guide.trail)))
      }
      .frame(width: proxy.size.x, height: proxy.size.y)
      .id("survey")
      .accessibilityLabel("Map at \(guide.stop.name)")
    }
  }

  private func mapButton(_ index: Int, at mark: SIMD2<Float>) -> some View {
    let active = index == guide.selected
    return Button(action: { guide.select(index) }) {
      Canvas { context, _ in
        let center = SIMD2<Float>(18, 18)
        context.fillCircle(center: [18, 19], radius: 16, color: Paper.ink.scaledOpacity(by: 0.25))
        context.fillCircle(center: center, radius: 15, color: Paper.cream)
        context.fillCircle(center: center, radius: 12, color: active ? Paper.flame : Paper.ink)
        let number = Text("\(index + 1)").font(.system(size: 13, weight: .bold))
        context.draw(number.foregroundStyle(Color.white), at: center)
      }
      .frame(width: 36, height: 36)
    }
    .buttonStyle(.plain)
    .frame(width: 36, height: 36)
    .id("map-stop-\(index + 1)")
    .accessibilityLabel("Map waypoint \(index + 1), \(guide.trail.stops[index].name)")
    .accessibilityValue(active ? "Selected" : "")
    .position(.absolute, insets: .init(top: mark.y - 18, left: mark.x - 18))
  }

  private var zoomButtons: some View {
    VStack(spacing: 0) {
      zoomButton(1)
      Box().frame(width: 29, height: 1).background(Paper.rule)
      zoomButton(-1)
    }
    .frame(width: 44, height: 89)
    .background(Paper.cream)
    .border(Paper.ink.scaledOpacity(by: 0.18), width: 1)
    .cornerRadius(10)
  }

  private func zoomButton(_ delta: Int) -> some View {
    let disabled = !(0...2).contains(guide.zoom + delta)
    let color = disabled ? Paper.muted.scaledOpacity(by: 0.45) : Paper.ink
    return Button(action: { guide.magnify(delta) }) {
      Canvas { context, _ in
        context.strokeLine(from: [14, 22], to: [30, 22], width: 2, color: color)
        if delta > 0 {
          context.strokeLine(from: [22, 14], to: [22, 30], width: 2, color: color)
        }
      }
      .frame(width: 44, height: 44)
    }
    .buttonStyle(.plain)
    .frame(width: 44, height: 44)
    .id(delta > 0 ? "zoom-in" : "zoom-out")
    .accessibilityLabel(delta > 0 ? "Zoom in" : "Zoom out")
    .disabled(disabled)
  }
}
