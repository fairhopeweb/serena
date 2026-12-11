import Serena

/// A visual envelope for each drum, not a recording. Hits begin at the centers of the pads,
/// decay over the following subdivision, and combine into a single silhouette.
struct RhythmScope: View {
  let pattern: Pattern
  let step: Int
  let layout: BeatLayout

  var body: some View {
    Canvas { ctx, size in
      let middle = size.y * 0.5
      let trace = Ink.rgb(0x28292C)
      for i in 0..<16 {
        let x = layout.center(i)
        let big = i.isMultiple(of: 4)
        ctx.fillRect([x, 0], size: [1, size.y], color: big ? Ink.line : trace)
        for y: Float in [0, size.y - 7] {
          ctx.fillRect([x, y], size: [1, 7], color: big ? Ink.muted : Ink.rgb(0x58595D))
        }
        if i < 15 {
          for j in 1..<4 {
            let tick = x + (layout.center(i + 1) - x) * Float(j) / 4
            ctx.fillRect([tick, 0], size: [1, 3], color: Ink.line)
            ctx.fillRect([tick, size.y - 3], size: [1, 3], color: Ink.line)
          }
        }
      }
      for row in -1...1 {
        ctx.fillRect(
          [8, middle + Float(row * 32)], size: [size.x - 26, 1], color: row == 0 ? Ink.line : trace)
      }
      drawEnvelopes(in: &ctx, middle: middle)
      let head = layout.center(step)
      ctx.fillRect([head - 1, 0], size: [2, size.y], color: Ink.paper)
      ctx.fillTriangle([head - 6, 0], [head + 6, 0], [head, 8], color: Ink.paper)
    }
    .frame(width: layout.field, height: 146)
    .id("rhythm-scope")
    .accessibilityLabel("Rhythm overview, \(pattern.hitCount) hits, step \(step + 1) of 16")
  }

  private func drawEnvelopes(in ctx: inout GraphicsContext, middle: Float) {
    for i in 0..<16 {
      let voices = Drum.allCases.filter { pattern.active($0, i) && !pattern.muted.contains($0) }
      guard let lead = voices.first else { continue }
      let start = layout.center(i) - 15
      let end = i < 15 ? layout.center(i + 1) - 15 : layout.field - 14
      let bars = max(1, Int((end - start) / 1.8))
      let strength = min(63, lead.height + Float(voices.count - 1) * 7)
      var seed = UInt32(i + 1) * 1009
      func noise() -> Float {
        seed = 1_664_525 &* seed &+ 1_013_904_223
        return Float(seed >> 24) / 255
      }
      for j in 0..<bars {
        let x = start + Float(j) * (end - start) / Float(bars)
        let t = Float(j) / Float(bars)
        let attack = min(1, 0.22 + t * 10)
        let fall = (1 - t) * (1 - t) + 0.045
        let shape = attack * fall * strength * (0.52 + 0.58 * noise())
        let above = shape * (0.74 + noise() * 0.45)
        let below = shape * (0.58 + noise() * 0.53)
        ctx.fillRect([x, middle - above], size: [1.35, above + below], color: lead.color)
      }
    }
  }
}

extension Drum {
  fileprivate var height: Float {
    switch self {
    case .kick: 59
    case .snare: 52
    case .clap: 37
    case .hat: 25
    case .open: 36
    case .tom: 40
    }
  }
}

struct DrumMark: View {
  let drum: Drum
  let tint: Color

  var body: some View {
    Canvas { ctx, _ in
      func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>) {
        ctx.strokeLine(from: a, to: b, width: 2, color: tint)
      }
      switch drum {
      case .kick:
        ctx.strokeCircle(center: [14, 14], radius: 11, color: tint, lineWidth: 2)
        ctx.fillCircle(center: [14, 14], radius: 5, color: tint)
      case .snare:
        ctx.strokeRect([3, 7], size: [22, 14], color: tint, lineWidth: 2, cornerRadius: 3)
        for x: Float in [8, 14, 20] { line([x, 9], [x, 19]) }
      case .clap:
        for n in 0..<4 {
          let x = Float(n * 6 + 4)
          let y: Float = n == 1 ? 3 : n == 2 ? 6 : 10
          line([x + 2, y], [x - 1, 22])
        }
      case .hat, .open:
        let gap: Float = drum == .open ? 5 : 2
        line([14, 3], [14, 14 - gap])
        line([14, 14 + gap], [14, 25])
        line([3, 14 - gap], [25, 14 - gap])
        line([3, 14 + gap], [25, 14 + gap])
        line([10, 25], [18, 25])
      case .tom:
        ctx.strokeCircle(center: [14, 14], radius: 11, color: tint, lineWidth: 2)
        ctx.strokeCircle(center: [14, 14], radius: 6, color: tint, lineWidth: 2)
      }
    }
    .frame(width: 28, height: 28)
  }
}
