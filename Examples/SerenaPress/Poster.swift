import Serena

/// All artwork, rules and typesetting share a 540 × 675 design grid.
struct Poster: View {
  let design: PrintDesign
  let width: Float
  private let black = rgb(0x131310)

  var body: some View {
    Canvas { context, size in
      let scale = size.x / 540
      context.fillRect(.zero, size: size, color: Bench.paper)
      lettering(in: &context, scale: scale)
      design.draw(
        in: &context, origin: SIMD2(0, 207) * scale, size: SIMD2(540, 365) * scale
      )
      if design.marks { registration(in: &context, scale: scale) }
      if design.grid { guides(in: &context, scale: scale) }
    }
    .frame(width: width, height: width * 1.25)
    .clipped()
    .shadow(color: Color.black.opacity(0.21), radius: 9, y: 5)
    .id("print-proof")
    .accessibilityRole(.image)
    .accessibilityLabel(design.description)
  }

  @AppActor
  private func lettering(in context: inout GraphicsContext, scale: Float) {
    func type(
      _ string: String, _ x: Float, _ y: Float, _ size: Float, _ weight: FontWeight = .semiBold,
      tracking: Float = 0, anchor: UnitPoint = .leading
    ) {
      let style = TextStyle(
        fontSize: size * scale, weight: weight, color: black,
        letterSpacing: tracking * scale, maxLines: 1
      )
      context.draw(
        Text(string).font(style).foregroundStyle(black), at: SIMD2(x, y) * scale, anchor: anchor
      )
    }
    type("FORM UND KLANG", 34, 26, 10, .bold, tracking: 0.8)
    type("PLAKATSERIE", 284, 26, 10, .bold, tracking: 0.8)
    type("NR.  \(design.motif.plate) / 03", 506, 26, 10, .bold, tracking: 0.8, anchor: .trailing)
    context.fillRect(SIMD2(34, 41) * scale, size: SIMD2(472, 1.5) * scale, color: black)
    let titleX: Float = design.motif == .wave ? 30 : 22
    type(design.motif.title, titleX, 124, 188, .black, tracking: -7.4)
    context.fillRect(SIMD2(34, 587) * scale, size: SIMD2(472, 2) * scale, color: black)
    type("Zürich", 31, 620, 40, .bold, tracking: -2)
    type("Museum für Gestaltung", 222, 612, 13, .bold, tracking: -0.4)
    type("Ausstellungsstrasse 60", 222, 629, 13, .medium, tracking: -0.4)
    type("18.06 —", 506, 612, 13, .bold, anchor: .trailing)
    type("24.09.26", 506, 629, 13, .bold, anchor: .trailing)
  }

  private func registration(in context: inout GraphicsContext, scale: Float) {
    for x: Float in [15, 525] {
      for y: Float in [25, 650] {
        let point = SIMD2(x, y) * scale
        context.strokeCircle(center: point, radius: 4.3 * scale, color: black, lineWidth: scale)
        for axis: SIMD2<Float> in [SIMD2(7, 0), SIMD2(0, 7)] {
          context.strokeLine(
            from: point - axis * scale, to: point + axis * scale, width: scale, color: black
          )
        }
      }
    }
    let inks = design.inks.colors
    for (index, color) in [inks.0, inks.1, black].enumerated() {
      context.fillRect(
        SIMD2(480 + 9 * Float(index), 647) * scale,
        size: SIMD2(8, 8) * scale, color: color
      )
    }
  }

  private func guides(in context: inout GraphicsContext, scale: Float) {
    let color = rgb(0x007F98).opacity(0.65)
    for i in 0...8 {
      let x = 34 + 59 * Float(i)
      context.fillRect(SIMD2(x, 0) * scale, size: SIMD2(1, 675 * scale), color: color)
    }
    for i in 0...10 {
      let y = 42 + 59 * Float(i)
      context.fillRect(SIMD2(0, y) * scale, size: SIMD2(540 * scale, 1), color: color)
    }
  }
}

extension PrintDesign {
  /// Stagger the two screens in both depth and time. Each fine line is a separate
  /// impression; shifting its phase within a plate produces the pinched folds.
  func draw(
    in context: inout GraphicsContext, origin: SIMD2<Float>, size: SIMD2<Float>,
    miniature: Bool = false
  ) {
    let count = miniature ? 6 : Int(lines)
    let segments = miniature ? 30 : 104
    let weight = size.y * (miniature ? 0.037 : 0.215 / Float(count))
    let (first, second) = inks.colors
    for screen in 0...1 {
      let color = screen == 0 ? first : second
      for row in 0..<count {
        let v = Float(row) / Float(count - 1) - 0.5
        func point(_ segment: Int) -> SIMD2<Float> {
          let u = Float(segment) / Float(segments)
          let y = ordinate(u, v, second: screen == 1)
          return origin + SIMD2(u, y) * size
        }
        var previous = point(-1)
        for i in 0...segments + 1 {
          let next = point(i)
          context.strokeLine(from: previous, to: next, width: weight, color: color)
          previous = next
        }
      }
    }
  }

  private func ordinate(_ x: Float, _ row: Float, second: Bool) -> Float {
    let shift = second ? Float(phase.truncatingRemainder(dividingBy: 360)) / 360 : 0
    let power = Float(amplitude) / 100
    let sign: Float = second ? 1 : -1
    let baseline = 0.5 + sign * 0.052 + row * 0.39
    let height: Float
    switch motif {
    case .wave:
      height = curve(x * 1.14 + shift - 0.36 + row * 0.145 * sign)
    case .pulse:
      height = curve(x * 2.25 + shift - row * 0.28) * (0.55 + 0.45 * curve(x - 0.5))
    case .fold:
      let cycle = x * 1.5 + shift + row * sign * 0.17
      height = 1 - 4 * abs(cycle - cycle.rounded())
    }
    return baseline + sign * height * power * 0.25
  }

  /// A repeating pair of cubic ramps with horizontal tangents at the extrema.
  private func curve(_ x: Float) -> Float {
    let u = 2 * abs(x - x.rounded())
    return 1 - 2 * u * u * (3 - 2 * u)
  }
}
