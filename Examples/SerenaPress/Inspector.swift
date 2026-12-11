import Serena

struct Inspector: View {
  @Binding var design: PrintDesign
  let height: Float

  static let width: Float = 338
  private let contentWidth: Float = 286
  private var compact: Bool { height < 670 }
  private var gap: Float { compact ? 8 : 16 }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: gap) {
        heading("Composition")
        HStack(spacing: 11) {
          ForEach(Motif.allCases, id: \.self) { motif in preset(motif) }
        }
      }
      divider
      VStack(alignment: .leading, spacing: gap) {
        heading("Geometry")
        slider("Lines", value: $design.lines, range: 8...36)
        slider("Amplitude", value: $design.amplitude, range: 0...100, unit: "%")
        slider("Phase", value: $design.phase, range: 0...360, unit: "°")
      }
      divider
      VStack(alignment: .leading, spacing: gap) {
        heading("Ink pair")
        HStack(spacing: 9) {
          ForEach(InkPair.allCases, id: \.self) { inks in swatch(inks) }
        }
        legend
      }
      divider
      VStack(alignment: .leading, spacing: compact ? 6 : 13) {
        option("Registration marks", id: "print-marks", value: $design.marks)
        option("Layout grid", id: "layout-grid", value: $design.grid)
      }
    }
    .padding(horizontal: 26, vertical: compact ? 16 : 27)
    .frame(width: Self.width, height: height)
    .background(Bench.panel)
    .id("design-inspector")
    .accessibilityLabel("Poster settings")
  }

  @AppActor
  private var divider: some View {
    Group {
      Spacer()
      Box().frame(width: contentWidth, height: 1).background(Bench.rim)
      Spacer()
    }
  }

  @AppActor
  private func heading(_ label: String) -> some View {
    Text(label)
      .font(TextStyle(fontSize: 17, weight: .semiBold, letterSpacing: -0.5))
      .foregroundStyle(Bench.ink)
      .accessibilityRole(.heading)
  }

  @AppActor
  private func preset(_ motif: Motif) -> some View {
    let selected = design.motif == motif
    let ink = selected ? Bench.ink : Bench.secondary
    let height: Float = compact ? 54 : 72
    let preview = PrintDesign(motif: motif, inks: selected ? design.inks : .carbon)
    return Button {
      design.motif = motif
    } label: {
      VStack(spacing: 8) {
        Canvas { context, size in
          let inset = SIMD2<Float>(0, 10)
          preview.draw(in: &context, origin: inset, size: size - 2 * inset, miniature: true)
        }
        .frame(width: 88, height: height)
        .background(Bench.paper)
        .border(selected ? Bench.ink : Bench.rim, width: selected ? 2 : 1)
        .cornerRadius(6)
        .clipped()
        Text(motif.rawValue)
          .font(.system(size: 13, weight: selected ? .semiBold : .medium))
          .foregroundStyle(ink)
      }
    }
    .buttonStyle(.plain)
    .frame(width: 88, height: height + 26)
    .id("preset-\(motif.rawValue.lowercased())")
    .accessibilityLabel("\(motif.rawValue) composition")
    .accessibilityValue(selected ? "Selected" : "Not selected")
  }

  @AppActor
  private func slider(
    _ label: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String = ""
  ) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .center, spacing: 0) {
        Text(label).font(.system(size: 14, weight: .medium)).foregroundStyle(Bench.ink)
        Spacer()
        Text("\(Int(value.wrappedValue))\(unit)")
          .font(.system(size: 13, weight: .medium, design: .monospaced))
          .foregroundStyle(Bench.secondary)
      }
      .frame(width: contentWidth)
      Slider(value: value, in: range, step: 1)
        .frame(width: contentWidth, height: 24)
        .id("adjust-\(label.lowercased())")
        .accessibilityLabel(label)
        .environment(\.theme, Bench.controls)
    }
  }

  @AppActor
  private func swatch(_ inks: InkPair) -> some View {
    let selected = inks == design.inks
    let (first, second) = inks.colors
    return Button {
      design.inks = inks
    } label: {
      Canvas { context, size in
        context.fillRect(.zero, size: size, color: first)
        context.fillTriangle(SIMD2(0, size.y), size, SIMD2(size.x, 0), color: second)
      }
      .frame(width: 42, height: 42)
      .cornerRadius(4)
      .clipped()
    }
    .buttonStyle(.plain)
    .frame(width: 50, height: 50)
    .border(selected ? Bench.ink : Color.clear, width: 2)
    .cornerRadius(8)
    .id("inks-\(inks.rawValue)")
    .accessibilityLabel("\(inks.names.0) and \(inks.names.1)")
    .accessibilityValue(selected ? "Selected" : "Not selected")
  }

  @AppActor
  private var legend: some View {
    let pair = design.inks
    return HStack(spacing: 7) {
      Box().frame(width: 9, height: 9).background(pair.colors.0).cornerRadius(5)
      Text(pair.names.0)
      Box().frame(width: 4)
      Box().frame(width: 9, height: 9).background(pair.colors.1).cornerRadius(5)
      Text(pair.names.1)
    }
    .font(.system(size: 13, weight: .medium))
    .foregroundStyle(Bench.secondary)
  }

  @AppActor
  private func option(_ label: String, id: String, value: Binding<Bool>) -> some View {
    var theme = Theme.light
    theme.palette.controlTrack = rgb(0xCBCCC7)
    theme.palette.controlTrackActive = Bench.ink
    theme.palette.controlThumb = .white
    return HStack(alignment: .center, spacing: 0) {
      Text(label).font(.system(size: 14, weight: .medium)).foregroundStyle(Bench.ink)
      Spacer()
      Toggle(isOn: value)
        .controlSize(.small)
        .frame(width: 38, height: 28)
        .id(id)
        .accessibilityLabel(label)
        .environment(\.theme, theme)
    }
    .frame(width: contentWidth)
  }
}
