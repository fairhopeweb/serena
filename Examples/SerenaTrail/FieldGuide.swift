import Serena

@AppActor
struct FieldGuide: View {
  let guide: TrailGuide

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      masthead
      rule
      introduction
      metrics
      rule
      elevation
      rule
      itinerary
    }
    .padding(top: 0, leading: 28, bottom: 20, trailing: 28)
    .id("field-notes")
    .accessibilityLabel("Field notes for \(guide.trail.title)")
  }

  private var masthead: some View {
    HStack(alignment: .center, spacing: 10) {
      Canvas { context, _ in
        for row in 0..<3 {
          let y = Float(row * 7)
          context.strokeLine(from: [1, y + 15], to: [18, y + 3], width: 4, color: Paper.flame)
          context.strokeLine(from: [18, y + 3], to: [35, y + 15], width: 4, color: Paper.flame)
        }
      }
      .frame(width: 37, height: 32)
      Text("Trailbook")
        .font(.system(size: 24, weight: .bold))
        .foregroundStyle(Paper.ink)
      Spacer()
      caption("FIELD GUIDE   /   07")
    }
    .frame(width: .percent(1), height: .points(80))
  }

  private var introduction: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 6) {
        caption("ROUTE  0\(guide.route + 1)  /  03")
        Spacer()
        routeButton(forward: false)
        routeButton(forward: true)
      }
      .fillCrossAxis()
      Text(guide.trail.title)
        .font(.system(size: 43, weight: .bold))
        .foregroundStyle(Paper.ink)
        .accessibilityRole(.heading)
      HStack(alignment: .center, spacing: 8) {
        Canvas { context, _ in
          let rating = [3, 2, 4][guide.route]
          for index in 0..<4 {
            let h = Float(index + 1) * 3
            context.fillRect(
              [Float(index) * 5, 13 - h], size: [3.5, h],
              color: index < rating ? Paper.flame : Paper.rule, cornerRadius: 0.7)
          }
        }
        .frame(width: 19, height: 14)
        Text(guide.trail.grade)
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(Paper.ink)
        Text("/   Point to point")
          .font(.system(size: 14))
          .foregroundStyle(Paper.muted)
      }
    }
    .fillCrossAxis()
    .padding(.top, 17)
  }

  private func routeButton(forward: Bool) -> some View {
    Button(action: { guide.chooseRoute(forward ? 1 : -1) }) {
      Canvas { context, _ in
        let direction: Float = forward ? 1 : -1
        let tip = SIMD2<Float>(16 + direction * 2.5, 16)
        for y: Float in [11, 21] {
          context.strokeLine(
            from: [16 - direction * 2.5, y], to: tip, width: 1.8, color: Paper.ink)
        }
      }
      .frame(width: 32, height: 32)
    }
    .buttonStyle(.plain)
    .frame(width: 32, height: 32)
    .border(Paper.rule, width: 1)
    .cornerRadius(16)
    .id(forward ? "next-route" : "previous-route")
    .accessibilityLabel(forward ? "Next route" : "Previous route")
  }

  private var metrics: some View {
    HStack(alignment: .center, spacing: 0) {
      metric("DISTANCE", guide.trail.length + " km")
      Spacer()
      metric("ASCENT", "\(guide.trail.climb) m")
      Spacer()
      metric("EST. TIME", guide.trail.duration)
    }
    .fillCrossAxis()
    .padding(.vertical, 20)
  }

  private func metric(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      caption(name)
      Text(value)
        .font(.system(size: 21, weight: .semiBold))
        .foregroundStyle(Paper.ink)
    }
  }

  private var elevation: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 6) {
        heading("Elevation")
        Spacer()
        Text(guide.stop.elevation)
          .font(.system(size: 14, weight: .semiBold, design: .monospaced))
          .foregroundStyle(Paper.rust)
      }
      .fillCrossAxis()
      ElevationProfile(guide: guide).flexShrink(0)
      HStack(spacing: 0) {
        caption("0 km")
        Spacer()
        caption(guide.trail.length + " km")
      }
      .fillCrossAxis()
    }
    .padding(.vertical, 15)
    .fillCrossAxis()
  }

  private var itinerary: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 0) {
        heading("Waypoints")
        Spacer()
        caption("KM").frame(width: 52)
        caption("ELEV.").frame(width: 77)
      }
      .fillCrossAxis()
      .padding(.bottom, 12)
      ForEach(guide.trail.stops.indices, id: \.self) { index in
        waypoint(index)
      }
    }
    .fillCrossAxis()
    .padding(.top, 21)
    .id("itinerary")
    .accessibilityLabel("Itinerary at \(guide.stop.name)")
  }

  private func waypoint(_ index: Int) -> some View {
    let stop = guide.trail.stops[index]
    let active = index == guide.selected
    let color = active ? Paper.rust : Paper.ink
    return Button(action: { guide.select(index) }) {
      HStack(alignment: .center, spacing: 0) {
        Canvas { context, size in
          let mid = size.y / 2
          let a = index == 0 ? mid : 0
          let b = index == guide.trail.stops.count - 1 ? mid : size.y
          context.strokeLine(from: [20, a], to: [20, b], width: 1, color: Paper.muted)
          context.fillCircle(
            center: [20, mid], radius: 11, color: active ? Paper.flame : Paper.ink)
          context.draw(
            Text("\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white),
            at: [20, mid])
        }
        .frame(width: 42, height: 45)
        Text(stop.name)
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(color)
        Spacer()
        column(stop.distance, color: color, width: 52)
        column(stop.elevation, color: color, width: 77)
      }
      .frame(width: 328, height: 45)
    }
    .buttonStyle(.plain)
    .frame(width: 328, height: 45)
    .background(active ? Paper.peach : Color.clear)
    .cornerRadius(7)
    .id("leg-\(index + 1)")
    .accessibilityLabel("\(stop.name), \(stop.distance) km, \(stop.elevation)")
    .accessibilityValue(active ? "Selected" : "")
  }

  private func column(_ text: String, color: Color, width: Float) -> some View {
    Text(text)
      .font(.system(size: 12, weight: .medium, design: .monospaced))
      .foregroundStyle(color)
      .frame(width: width)
  }

  private var rule: some View {
    Box().frame(width: .percent(1), height: .points(1)).background(Paper.rule)
  }

  private func heading(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 17, weight: .semiBold))
      .foregroundStyle(Paper.ink)
  }

  private func caption(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 11, weight: .medium, design: .monospaced))
      .foregroundStyle(Paper.muted)
  }
}
