import Serena

struct PressStudio: View {
  @State private var design = PrintDesign()
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    let width = viewport.x - Inspector.width - 1
    let height = viewport.y - 65
    let paperWidth = min(width - 66, (height - 60) * 0.8).rounded(.down)
    VStack(alignment: .leading, spacing: 0) {
      toolbar
      Box().frame(width: viewport.x, height: 1).background(Bench.rim)
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          Spacer()
          Poster(design: design, width: paperWidth)
          Spacer()
        }
        .frame(width: width, height: height)
        .background(Bench.table)
        Box().frame(width: 1, height: height).background(Bench.rim)
        Inspector(design: $design, height: height)
      }
    }
    .frame(width: viewport.x, height: viewport.y)
    .background(Bench.panel)
    .id("press-studio")
    .accessibilityLabel("Poster workshop")
  }

  @AppActor
  private var toolbar: some View {
    HStack(alignment: .center, spacing: 20) {
      HStack(alignment: .center, spacing: 10) {
        logo
        Text("Press")
          .font(TextStyle(fontSize: 23, weight: .bold, letterSpacing: -1))
          .foregroundStyle(Bench.ink)
      }
      Box().frame(width: 1, height: 23).background(Bench.rim)
      Text("Poster studio")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Bench.secondary)
      Spacer()
      Button {
        design = PrintDesign()
      } label: {
        HStack(spacing: 8) {
          resetIcon
          Text("Reset").font(.system(size: 14, weight: .medium)).foregroundStyle(Bench.ink)
        }
      }
      .buttonStyle(.plain)
      .frame(width: 74, height: 36)
      .id("reset-design")
      .accessibilityLabel("Reset poster")
      Button {
        design.vary()
      } label: {
        HStack(spacing: 9) {
          diceIcon
          Text("New variation").font(.system(size: 14, weight: .semiBold)).foregroundStyle(.white)
        }
      }
      .buttonStyle(.plain)
      .frame(width: 154, height: 37)
      .background(Bench.ink)
      .cornerRadius(7)
      .id("new-variation")
      .accessibilityLabel("Generate a new variation")
    }
    .padding(horizontal: 26)
    .frame(width: viewport.x, height: 64)
  }

  @AppActor
  private var logo: some View {
    Canvas { context, _ in
      for i in 0...2 {
        let offset = SIMD2<Float>(0, 8 * Float(i))
        let color = i == 2 ? Bench.ink : InkPair.zurich.colors.0
        let a = offset + SIMD2(7, 1)
        let b = offset + SIMD2(29, 1)
        let c = offset + SIMD2(22, 7)
        let d = offset + SIMD2(0, 7)
        context.fillTriangle(a, b, c, color: color)
        context.fillTriangle(a, d, c, color: color)
        context.strokeLine(from: a, to: c, width: 1, color: color)
      }
    }
    .frame(width: 29, height: 24)
  }

  @AppActor
  private var diceIcon: some View {
    Canvas { context, _ in
      context.strokeRect(
        SIMD2(1, 1), size: SIMD2(15, 15), color: .white, lineWidth: 1.6,
        cornerRadius: 3.5)
      for dot: Float in [5, 8.5, 12] {
        context.fillCircle(center: SIMD2(dot, 17 - dot), radius: 1.3, color: .white)
      }
    }
    .frame(width: 17, height: 17)
  }

  @AppActor
  private var resetIcon: some View {
    Canvas { context, _ in
      context.strokeCircle(center: SIMD2(9, 9), radius: 6.5, color: Bench.ink, lineWidth: 1.6)
      context.fillRect(SIMD2(0, 7), size: SIMD2(5, 5), color: Bench.panel)
      context.strokeLine(from: SIMD2(2, 2), to: SIMD2(2, 7), width: 1.6, color: Bench.ink)
      context.strokeLine(from: SIMD2(2, 7), to: SIMD2(7, 7), width: 1.6, color: Bench.ink)
    }
    .frame(width: 18, height: 18)
  }
}
