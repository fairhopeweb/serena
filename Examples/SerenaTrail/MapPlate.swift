import Serena

@AppActor
struct MapPlate {
  let camera: MapCamera
  let trail: Trail
  let selected: Int

  func draw(_ context: inout GraphicsContext) {
    context.fillRect(.zero, size: camera.size, color: Paper.cream)
    let origin = camera.origin
    context.draw(
      Survey.terrain,
      in: .init(x: origin.x, y: origin.y, width: camera.extent.x, height: camera.extent.y))
    streams(&context)
    grid(&context)
    route(&context)
    placeNames(&context)
    waypoints(&context)
    compass(&context)
    scale(&context)
  }

  private func grid(_ context: inout GraphicsContext) {
    let color = Paper.ink.scaledOpacity(by: 0.17)
    for column in 0...6 {
      let x = Float(column) * 140 + 32
      context.strokeLine(
        from: camera.project([x, -96]), to: camera.project([x, 896]), width: 0.8, color: color)
    }
    for row in 0...5 {
      let y = Float(row) * 140 + 54
      context.strokeLine(
        from: camera.project([-60, y]), to: camera.project([956, y]), width: 0.8, color: color)
    }
  }

  private func streams(_ context: inout GraphicsContext) {
    let creeks: [[SIMD2<Float>]] = [
      [
        [165, 436], [165, 442], [175, 450], [152, 478], [167, 492],
        [132, 513], [143, 549], [101, 578], [107, 602], [94, 612], [102, 638], [75, 647],
        [72, 676], [54, 684], [61, 695], [36, 721], [9, 726], [15, 748], [-4, 785],
      ],
      [
        [892, 311], [876, 345], [885, 365], [860, 389], [843, 380], [836, 421], [819, 444],
        [826, 462], [798, 491], [811, 512], [774, 541], [787, 572], [756, 596], [757, 618],
        [724, 656], [698, 651], [683, 678], [648, 704], [661, 722], [647, 751], [612, 774],
        [612, 809], [573, 843], [581, 863], [553, 874], [567, 901],
      ],
      [
        [507, 389], [510, 419], [536, 437], [528, 455], [549, 485], [568, 495], [565, 525],
        [607, 568], [598, 592], [629, 593], [650, 623], [684, 628], [699, 651],
      ],
    ]
    for creek in creeks {
      let path = trace(creek)
      context.stroke(path, with: .color(Paper.color(187, 219, 216)), lineWidth: 3.8)
      context.stroke(path, with: .color(Paper.color(90, 154, 166)), lineWidth: 1.7)
    }
  }

  private func route(_ context: inout GraphicsContext) {
    var points: [SIMD2<Float>] = [trail.stops[0].point]
    for (index, leg) in trail.bends.enumerated() {
      points.append(contentsOf: leg)
      points.append(trail.stops[index + 1].point)
    }
    let route = trace(points)
    context.stroke(route, with: .color(Paper.cream), lineWidth: 9)
    context.stroke(route, with: .color(Paper.flame), lineWidth: 5.5)
  }

  private func trace(_ points: [SIMD2<Float>]) -> Path {
    var path = Path()
    let screen = points.map(camera.project)
    path.move(to: screen[0])
    for i in 1..<(screen.count - 1) {
      let corner = screen[i]
      path.addLine(to: corner + (screen[i - 1] - corner) * 0.23)
      path.addQuadCurve(to: corner + (screen[i + 1] - corner) * 0.23, control: corner)
    }
    path.addLine(to: screen[screen.count - 1])
    return path
  }

  private func placeNames(_ context: inout GraphicsContext) {
    let lake = Text("Mirror Lake").font(.system(size: 14, weight: .semiBold)).italic()
    context.draw(lake.foregroundStyle(Paper.color(9, 56, 75)), at: camera.project([216, 321]))
    let basin = Text("A L D E R    B A S I N").font(.system(size: 17, weight: .semiBold))
    halo(&context, basin, at: camera.project([443, 457]))
    peak(&context, point: [390, 609], name: "Mt. Corwin", altitude: "2,330 m")
    peak(&context, point: [122, 114], name: "North Horn", altitude: "2,242 m")
    let wood = Text("P I N E   F O R E S T").font(.system(size: 11, weight: .bold))
    halo(&context, wood, at: camera.project([729, 725]))
    for (x, y, value): (Float, Float, String) in [
      (249, 93, "1900"), (373, 143, "2200"), (619, 72, "2000"), (777, 253, "1900"),
      (74, 304, "2000"), (466, 305, "2100"), (546, 537, "1800"), (272, 659, "2000"),
      (403, 732, "2100"), (836, 566, "1500"), (71, 505, "1600"),
    ] {
      let text = Text(value).font(.system(size: 11, weight: .semiBold, design: .monospaced))
      let point = camera.project([x, y])
      let delta = point - camera.project(trail.stops[selected].point)
      guard camera.contains(point), abs(delta.x) > 92 || abs(delta.y + 58) > 39 else { continue }
      halo(&context, text, at: point, color: Paper.pine)
    }
  }

  private func peak(
    _ context: inout GraphicsContext, point: SIMD2<Float>, name: String, altitude: String
  ) {
    let p = camera.project(point)
    guard p.x > 55, p.x < camera.size.x - 55, p.y > 12, p.y < camera.size.y - 54 else { return }
    context.fillTriangle(p + [0, -8], p + [-8, 6], p + [8, 6], color: Paper.ink)
    context.fillTriangle(p + [0, -3], p + [-3, 3], p + [3, 3], color: Paper.cream)
    halo(&context, Text(name).font(.system(size: 13, weight: .bold)), at: p + [0, 19])
    let number = Text(altitude).font(.system(size: 11, weight: .medium, design: .monospaced))
    halo(&context, number, at: p + [0, 36])
  }

  private func halo(
    _ context: inout GraphicsContext, _ text: Text, at point: SIMD2<Float>, color: Color = Paper.ink
  ) {
    for step: SIMD2<Float> in [[-1, 0], [1, 0], [0, 1], [0, -1]] {
      context.draw(text.foregroundStyle(Paper.cream.scaledOpacity(by: 0.8)), at: point + step)
    }
    context.draw(text.foregroundStyle(color), at: point)
  }

  private func waypoints(_ context: inout GraphicsContext) {
    for (index, stop) in trail.stops.enumerated() {
      let p = camera.project(stop.point)
      guard camera.contains(p) else { continue }
      if index == selected {
        let anchor = SIMD2<Float>(min(camera.size.x - 80, max(80, p.x)), p.y)
        let card = anchor - SIMD2<Float>(73, 88)
        context.fillRect(card + [0, 2], size: [146, 59], color: Paper.muted, cornerRadius: 9)
        context.fillRect(card, size: [146, 59], color: Paper.ink, cornerRadius: 9)
        context.fillTriangle(p + [-8, -30], p + [8, -30], p + [0, -22], color: Paper.ink)
        let title = Text(stop.name).font(.system(size: 15, weight: .bold))
        context.draw(title.foregroundStyle(Paper.cream), at: anchor + [0, -69])
        let data = Text("\(stop.distance) km / \(stop.elevation)")
          .font(.system(size: 11, weight: .medium, design: .monospaced))
        context.draw(data.foregroundStyle(Paper.cream), at: anchor + [0, -48])
      } else if stop.name != "Mirror Lake" {
        let beside = index == 3 || p.y > camera.size.y - 45 || p.x > camera.size.x - 54
        let side: Float = p.x > camera.size.x - 120 ? -66 : 66
        let offset: SIMD2<Float> = beside ? [side, -8] : [0, 31]
        halo(&context, Text(stop.name).font(.system(size: 14, weight: .bold)), at: p + offset)
      }
    }
  }

  private func compass(_ context: inout GraphicsContext) {
    let p = camera.compassAnchor(for: trail)
    context.fillCircle(center: p, radius: 29, color: Paper.cream)
    context.strokeCircle(center: p, radius: 26, color: Paper.ink)
    context.fillTriangle(p + [0, -20], p + [-7, 5], p + [0, 1], color: Paper.flame)
    context.fillTriangle(p + [0, -20], p + [7, 5], p + [0, 1], color: Paper.rust)
    context.fillTriangle(p + [0, 20], p + [-7, 5], p + [0, 1], color: Paper.ink)
    context.fillTriangle(p + [0, 20], p + [7, 5], p + [0, 1], color: Paper.muted)
    halo(&context, Text("N").font(.system(size: 13, weight: .bold)), at: p + [0, -39])
  }

  private func scale(_ context: inout GraphicsContext) {
    let p = camera.rulerAnchor(for: trail)
    let length = camera.kilometer
    context.fillRect(p, size: [length, 6], color: Paper.ink)
    context.fillRect(p + [length / 2, 1], size: [length / 2 - 1, 4], color: Paper.cream)
    for (name, x) in [("0", Float(2)), ("1 km", length - 11)] {
      let label = Text(name).font(.system(size: 12, weight: .bold, design: .monospaced))
      halo(&context, label, at: p + [x, -11])
    }
  }
}
