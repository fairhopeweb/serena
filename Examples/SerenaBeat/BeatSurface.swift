import Serena

enum Ink {
  static let panel = rgb(0x1B1C1F)
  static let recess = rgb(0x101113)
  static let pad = rgb(0x323337)
  static let pulse = rgb(0x3C3D42)
  static let line = rgb(0x3B3C40)
  static let paper = rgb(0xF6F4EF)
  static let muted = rgb(0xA5A6A9)
  static let orange = rgb(0xFF893E)
  static let mint = rgb(0x82DBBF)
  static let coral = rgb(0xFF7068)

  static func rgb(_ value: Int) -> Color {
    .srgb(
      red: Float(value >> 16) / 255,
      green: Float((value >> 8) & 255) / 255,
      blue: Float(value & 255) / 255)
  }
}

extension Drum {
  var color: Color {
    switch self {
    case .kick: Ink.orange
    case .snare: Ink.coral
    case .clap: Ink.rgb(0xFFAA88)
    case .hat: Ink.mint
    case .open: Ink.rgb(0x45BDAF)
    case .tom: Ink.rgb(0xF3C764)
    }
  }
}

struct BeatLayout {
  let width: Float
  let height: Float
  var content: Float { width - 84 }
  var field: Float { content - 204 }
  var pad: Float { (field - 144) / 16 }
  var row: Float { (height - 494) / 6 }
  var quarter: Float { pad * 4 + 24 }

  func center(_ step: Int) -> Float {
    Float(step) * (pad + 8) + Float(step / 4) * 8 + pad / 2
  }
}

func indexText(_ value: Int) -> String { value < 10 ? "0\(value)" : String(value) }

func mono(_ value: String, _ size: Float = 12, _ color: Color = Ink.muted) -> Text {
  Text(value).font(.system(size: size, weight: .medium, design: .monospaced))
    .foregroundStyle(color)
}

@AppActor
struct BeatSurface: View {
  let model: BeatModel
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    let layout = BeatLayout(width: viewport.x, height: viewport.y)
    let pattern = model.pattern
    VStack(alignment: .leading, spacing: 0) {
      TransportBar(model: model)
        .frame(width: layout.content, height: 99)
      overview(layout, pattern)
      Box().frame(height: 16)
      HStack(alignment: .center, spacing: 0) {
        mono("TRACKS").frame(width: 204, alignment: .leading)
        columns(layout) { step in ruler(step, layout) }
      }
      .frame(width: layout.content, height: 46)
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Drum.allCases, id: \.self) { drum in
          HStack(alignment: .center, spacing: 0) {
            trackLabel(drum, muted: pattern.muted.contains(drum))
            columns(layout) { step in pad(drum, step, layout, pattern) }
          }
          .frame(width: layout.content, height: layout.row)
        }
      }
      Box().frame(height: 22)
      Box().frame(width: layout.content, height: 1).background(Ink.line)
      EditBar(model: model)
        .frame(width: layout.content, height: 80)
      Box().frame(height: 6)
    }
    .padding(horizontal: 42, vertical: 0)
    .frame(width: layout.width, height: layout.height)
    .background(Ink.panel)
    .id("beat-sequencer")
    .accessibilityLabel("Beat, visual drum sequencer")
    .onDisappear { model.send(.pause) }
  }

  private func overview(_ layout: BeatLayout, _ pattern: Pattern) -> some View {
    HStack(alignment: .center, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        mono("PATTERN")
        Box().frame(height: 6)
        Text(model.bank.title)
          .font(.system(size: 23, weight: .semiBold)).foregroundStyle(Ink.paper)
        Box().frame(height: 24)
        HStack(spacing: 6) {
          ForEach(Bank.allCases, id: \.self) { bank in
            let selected = bank == model.bank
            Button {
              model.select(bank)
            } label: {
              mono(bank.rawValue, 15, selected ? Ink.recess : Ink.muted)
            }
            .buttonStyle(.plain)
            .frame(width: 35, height: 34)
            .background(selected ? Ink.paper : Ink.pad)
            .cornerRadius(6)
            .cursor(.pointer)
            .id("bank-\(bank.rawValue.lowercased())")
            .accessibilityLabel(
              "Pattern \(bank.rawValue), \(bank.title)\(selected ? ", selected" : "")")
          }
        }
      }
      .padding(top: 0, leading: 23, bottom: 0, trailing: 0)
      .frame(width: 204)
      RhythmScope(pattern: pattern, step: model.position, layout: layout)
    }
    .frame(width: layout.content, height: 174)
    .background(Ink.recess)
    .cornerRadius(14)
  }

  private func columns<Cell: View>(
    _ layout: BeatLayout, cell: @escaping @AppActor (Int) -> Cell
  ) -> some View {
    HStack(spacing: 16) {
      ForEach(0..<4, id: \.self) { group in
        HStack(spacing: 8) {
          ForEach(0..<4, id: \.self) { i in cell(group * 4 + i) }
        }
        .frame(width: layout.quarter)
      }
    }
  }

  private func ruler(_ step: Int, _ layout: BeatLayout) -> some View {
    let selected = step == model.position
    let color = step.isMultiple(of: 4) ? Ink.paper : Ink.muted
    return Button {
      model.send(.seek(step))
    } label: {
      mono(indexText(step + 1), 13, selected ? Ink.recess : color)
    }
    .buttonStyle(.plain)
    .frame(width: layout.pad, height: 26)
    .background(selected ? Ink.paper : Color.clear)
    .cornerRadius(5)
    .cursor(.pointer)
    .id("seek-\(step + 1)")
    .accessibilityLabel("Go to step \(step + 1)\(selected ? ", current" : "")")
  }

  private func trackLabel(_ drum: Drum, muted: Bool) -> some View {
    HStack(alignment: .center, spacing: 0) {
      DrumMark(drum: drum, tint: muted ? Ink.muted : drum.color)
      Box().frame(width: 13)
      Text(drum.title)
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(muted ? Ink.muted : Ink.paper)
      Spacer()
      Button {
        model.edit { $0.mute(drum) }
      } label: {
        mono("M", 13, muted ? Ink.recess : Ink.muted)
      }
      .buttonStyle(.plain)
      .frame(width: 32, height: 30)
      .background(muted ? drum.color : Ink.rgb(0x26272A))
      .border(muted ? drum.color : Ink.line, width: 1)
      .cornerRadius(6)
      .cursor(.pointer)
      .id("mute-\(drum.rawValue)")
      .accessibilityLabel("\(muted ? "Unmute" : "Mute") \(drum.title)")
      .help("\(muted ? "Unmute" : "Mute") \(drum.title)")
      Box().frame(width: 25)
    }
    .frame(width: 204)
  }

  private func pad(_ drum: Drum, _ step: Int, _ layout: BeatLayout, _ pattern: Pattern) -> some View
  {
    let on = pattern.active(drum, step)
    let muted = pattern.muted.contains(drum)
    let highlight = step == model.position
    let base = step.isMultiple(of: 4) ? Ink.pulse : Ink.pad
    let tint = on ? drum.color : base
    let border = highlight ? Ink.paper : Color.white.scaledOpacity(by: on ? 0.21 : 0.045)
    return Button {
      model.edit { $0.toggle(drum, step) }
    } label: {
      Box().frame(width: 13, height: 3)
        .background(on ? Ink.recess.scaledOpacity(by: 0.45) : Color.clear)
        .cornerRadius(2)
    }
    .buttonStyle(.plain)
    .frame(width: layout.pad, height: layout.row)
    .background(muted ? tint.scaledOpacity(by: 0.26) : tint)
    .border(border, width: highlight ? 2 : 1)
    .cornerRadius(8)
    .cursor(.pointer)
    .id("pad-\(drum.rawValue)-\(step + 1)")
    .accessibilityLabel(
      "\(drum.title) step \(step + 1), \(on ? "on" : "off")\(muted ? ", muted" : "")")
  }
}
