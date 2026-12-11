import Serena

@AppActor
struct TransportBar: View {
  let model: BeatModel

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      brand
      Spacer()
      tempoButton(-1)
      HStack(alignment: .center, spacing: 8) {
        Spacer()
        mono(String(model.tempo), 23, Ink.paper)
        mono("BPM", 13)
        Spacer()
      }
      .frame(width: 114)
      tempoButton(1)
      Box().frame(width: 28)
      Box().frame(width: 1, height: 32).background(Ink.line)
      Box().frame(width: 28)
      Button {
        model.send(.stop)
      } label: {
        Box().frame(width: 13, height: 13).background(Ink.paper).cornerRadius(2)
      }
      .buttonStyle(.plain)
      .frame(width: 48, height: 44)
      .background(Ink.pad)
      .cornerRadius(9)
      .cursor(.pointer)
      .id("stop")
      .accessibilityLabel("Stop and rewind to step 1")
      Box().frame(width: 10)
      playButton
    }
  }

  private var brand: some View {
    HStack(alignment: .center, spacing: 0) {
      Canvas { ctx, _ in
        for n in 0..<3 {
          let x = Float(n * 11)
          ctx.fillTriangle([x, 32], [x + 8, 32], [x + 10, 2], color: Ink.orange)
          ctx.fillTriangle([x + 18, 2], [x + 8, 32], [x + 10, 2], color: Ink.orange)
        }
      }
      .frame(width: 40, height: 34)
      Box().frame(width: 12)
      Text("Beat").font(.system(size: 33, weight: .bold)).foregroundStyle(Ink.paper)
      Box().frame(width: 22)
      Box().frame(width: 1, height: 22).background(Ink.line)
      Box().frame(width: 22)
      mono("VISUAL SEQUENCER", 13)
    }
  }

  private func tempoButton(_ delta: Int) -> some View {
    let up = delta > 0
    return Button {
      model.send(.adjust(delta))
    } label: {
      Canvas { ctx, _ in
        ctx.fillRect([1, 7], size: [14, 2], color: Ink.paper)
        if up { ctx.fillRect([7, 1], size: [2, 14], color: Ink.paper) }
      }
      .frame(width: 16, height: 16)
    }
    .buttonStyle(.plain)
    .frame(width: 36, height: 36)
    .background(Ink.pad)
    .cornerRadius(8)
    .cursor(.pointer)
    .id(up ? "tempo-up" : "tempo-down")
    .accessibilityLabel("\(up ? "Increase" : "Decrease") tempo, \(model.tempo) BPM")
    .disabled(model.tempo == (up ? 240 : 40))
  }

  private var playButton: some View {
    let playing = model.playing
    let label = playing ? "Pause" : "Play"
    return Button {
      model.send(model.playing ? .pause : .play)
    } label: {
      HStack(alignment: .center, spacing: 10) {
        Canvas { ctx, _ in
          if playing {
            ctx.fillRect([1, 0], size: [5, 16], color: Ink.recess, cornerRadius: 1)
            ctx.fillRect([10, 0], size: [5, 16], color: Ink.recess, cornerRadius: 1)
          } else {
            ctx.fillTriangle([2, 0], [2, 16], [16, 8], color: Ink.recess)
          }
        }
        .frame(width: 16, height: 16)
        Text(label).font(.system(size: 16, weight: .bold)).foregroundStyle(Ink.recess)
      }
    }
    .buttonStyle(.plain)
    .frame(width: 116, height: 44)
    .background(Ink.orange)
    .cornerRadius(9)
    .cursor(.pointer)
    .id("play-pause")
    .accessibilityLabel("\(label) visual sequence")
    .keyboardShortcut(.space, modifiers: [])
    .help("\(label) visual sequence (Space)")
  }
}

@AppActor
struct EditBar: View {
  let model: BeatModel

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      Box().frame(width: 8, height: 8)
        .background(model.playing ? Ink.mint : Ink.orange).cornerRadius(4)
      Box().frame(width: 11)
      mono(model.playing ? "PLAYING" : "PAUSED", 13, Ink.paper)
        .frame(width: 75, alignment: .leading)
      mono("STEP \(indexText(model.position + 1)) / 16", 13)
      Box().frame(width: 30)
      Box().frame(width: 1, height: 18).background(Ink.line)
      Box().frame(width: 30)
      mono("4/4", 13)
      Box().frame(width: 26)
      mono("1/16", 13)
      Box().frame(width: 26)
      mono("\(indexText(model.pattern.hitCount)) HITS", 13)
      Spacer()
      tool(.undo, enabled: model.canUndo) { model.undo() }
      tool(.clear) { model.edit { $0.clear() } }
      tool(.reset) { model.edit { $0 = model.bank.preset } }
      tool(.vary) { model.edit { $0.vary() } }
    }
  }

  private func tool(
    _ tool: Tool, enabled: Bool = true, action: @escaping @AppActor () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(alignment: .center, spacing: 8) {
        tool
        Text(tool.rawValue).font(.system(size: 14, weight: .medium)).foregroundStyle(Ink.paper)
      }
    }
    .buttonStyle(.plain)
    .frame(width: 96, height: 36)
    .background(tool == .vary ? Ink.pad : Color.clear)
    .cornerRadius(7)
    .opacity(enabled ? 1 : 0.44)
    .cursor(.pointer)
    .id(tool.rawValue.lowercased())
    .accessibilityLabel("\(tool.rawValue) pattern")
    .disabled(!enabled)
    .help(tool.hint)
  }
}

private enum Tool: String, View {
  case undo = "Undo"
  case clear = "Clear"
  case reset = "Reset"
  case vary = "Vary"

  var hint: String {
    switch self {
    case .undo: "Undo the last edit in this bank"
    case .clear: "Clear all steps and mutes in this bank"
    case .reset: "Restore the original pattern in this bank"
    case .vary: "Move one hit on each unmuted track, keeping the kick downbeat"
    }
  }

  var body: some View {
    Canvas { ctx, _ in
      func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>) {
        ctx.strokeLine(from: a, to: b, width: 1.6, color: Ink.muted)
      }
      switch self {
      case .undo:
        line([2, 6], [6, 2])
        line([2, 6], [6, 10])
        line([2, 6], [10, 6])
        line([10, 6], [14, 9])
        line([14, 9], [14, 14])
      case .clear:
        line([1, 10], [9, 2])
        line([9, 2], [15, 8])
        line([15, 8], [9, 14])
        line([1, 10], [5, 14])
        line([5, 14], [15, 14])
        line([5, 6], [12, 13])
      case .reset:
        line([2, 2], [2, 7])
        line([2, 7], [7, 7])
        line([2, 7], [7, 2])
        line([7, 2], [11, 2])
        line([11, 2], [15, 6])
        line([15, 6], [15, 10])
        line([15, 10], [11, 14])
        line([11, 14], [7, 14])
        line([7, 14], [4, 12])
      case .vary:
        ctx.strokeRect([1, 1], size: [14, 14], color: Ink.paper, lineWidth: 1.4, cornerRadius: 3)
        for i: Float in [5, 8, 11] {
          ctx.fillCircle(center: [i, 16 - i], radius: 1, color: Ink.paper)
        }
      }
    }
    .frame(width: 16, height: 16)
  }
}
