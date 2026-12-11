import Serena
import SerenaRender

/// The landscape belongs to the previews, never the desktop panel.
struct VoiceHUDShowcaseBackdropView: View {
  let model: VoiceHUDModel

  @AppActor private static let printImage = Image(
    framebuffer: LakeAtDusk.render(), contentMode: .stretch
  )

  var body: some View {
    ZStack(alignment: .center) {
      Canvas { context, size in
        context.draw(Self.printImage, in: LayoutRect(x: 0, y: 0, width: size.x, height: size.y))
        let scale = size / SIMD2<Float>(960, 540)
        let color = Color.srgb(red: 0.29, green: 0.29, blue: 0.32, alpha: 0.76)
        for (x, y, span): (Float, Float, Float) in [(196, 145, 9), (220, 133, 6), (170, 138, 5)] {
          let center = SIMD2(x, y) * scale
          for side: Float in [-1, 1] {
            let tip = SIMD2(side * span, -span * (side < 0 ? 0.23 : 0.48)) * scale
            let elbow = SIMD2(tip.x * 0.4, tip.y - 0.5)
            context.strokeLine(from: center, to: center + elbow, width: 1.4, color: color)
            context.strokeLine(from: center + elbow, to: center + tip, width: 1, color: color)
          }
        }
      }
      .frame(width: .percent(1), height: .percent(1))
      VoiceHUDView(model: model)
    }
    .frame(width: .percent(1), height: .percent(1))
    .id("voice-hud-showcase-root")
    .accessibilityLabel("Hex Voice at sunset")
  }
}

/// A small procedural print in sRGB. The seeded paper grain, ridges and reflected light
/// are baked once so sampling the waveform never redraws the landscape.
private struct LakeAtDusk {
  private typealias Pigment = SIMD3<Float>
  private var pixels = RGBA8Framebuffer(width: 960, height: 540)
  private var seed: UInt32 = 714

  static func render() -> RGBA8Framebuffer {
    var print = Self()
    print.sky()
    print.mountains()
    print.lake()
    print.shorelines()
    return print.pixels
  }

  private mutating func random() -> Float {
    seed = seed &* 1_664_525 &+ 1_013_904_223
    return Float(seed >> 16) / 65_536
  }

  private mutating func dab(_ x: Int, _ y: Int, _ pigment: Pigment) {
    let grain = ((random() + random() - 1) * 3).rounded(.toNearestOrAwayFromZero) * 2
    let c = pigment.rounded(.toNearestOrEven) + grain
    pixels.setPixel(
      x: x, y: y,
      .init(
        r: UInt8(clamping: Int(c.x)), g: UInt8(clamping: Int(c.y)),
        b: UInt8(clamping: Int(c.z)), a: 255)
    )
  }

  private static func wash(_ from: Pigment, _ to: Pigment, _ t: Float) -> Pigment {
    from + (to - from) * min(1, max(0, t))
  }

  private mutating func sky() {
    for y in 0..<370 {
      let h = Float(y)
      let mist = Self.wash(Pigment(155, 179, 199), Pigment(246, 215, 195), h / 206)
      let sky = Self.wash(mist, Pigment(251, 167, 134), (h - 206) / 160)
      for x in 0..<960 {
        let dx = Float(x - 762)
        let dy = h - 148
        let distance = (dx * dx + dy * dy).squareRoot()
        let light = Self.wash(sky, Pigment(255, 188, 140), 1 - distance / 376)
        let sun = Self.wash(light, Pigment(255, 249, 214), 51 - distance)
        dab(x, y, sun)
      }
    }
  }

  private mutating func mountains() {
    ridge(
      [
        196, 209, 232, 221, 207, 223, 234, 251, 257, 262, 249, 261, 268,
        279, 292, 302, 284, 275, 270, 281, 263, 235, 213, 219, 209,
      ],
      ink: Pigment(215, 155, 148), haze: Pigment(255, 200, 161), base: 370, roughness: 4
    )
    ridge(
      [
        251, 255, 265, 259, 267, 290, 281, 263, 253, 271, 305, 310, 319,
        307, 315, 338, 327, 313, 308, 296, 301, 273, 282, 264, 241,
      ],
      ink: Pigment(163, 125, 136), haze: Pigment(242, 182, 157), base: 370, roughness: 4
    )
    ridge(
      [
        232, 247, 242, 265, 289, 296, 318, 312, 332, 345, 351, 350, 357,
        367, 374, 377, 382, 372, 364, 339, 320, 308, 317, 284, 276,
      ],
      ink: Pigment(107, 105, 131), haze: Pigment(198, 155, 150), base: 370, roughness: 4
    )
  }

  private mutating func lake() {
    for y in 370..<540 {
      let depth = Float(y - 370) / 170
      let water = Self.wash(Pigment(254, 208, 173), Pigment(126, 141, 164), depth)
      let reflection = 762 + (random() - 0.5) * 86 * (0.2 + depth)
      let width = random() * (20 + depth * 24)
      var ripple: Float = 0
      for x in 0..<960 {
        if random() < 0.08 { ripple = (random() - 0.5) * 14 }
        let dx = abs(Float(x) - reflection)
        let light = Self.wash(water, Pigment(255, 191, 146), 0.85 - dx / 310)
        let glint = Self.wash(light, Pigment(255, 247, 197), (width - dx) * 0.28)
        dab(x, y, glint + ripple)
      }
    }
  }

  private mutating func shorelines() {
    ridge(
      [
        302, 300, 317, 328, 335, 353, 356, 361, 372, 376, 379, 384, 388,
        404, 410, 415, 418, 419, 409, 402, 380, 364, 356, 338, 326,
      ],
      ink: Pigment(79, 89, 112), haze: Pigment(150, 130, 141), base: 391, roughness: 3
    )
    ridge(
      [
        323, 344, 367, 377, 389, 400, 412, 413, 426, 440, 446, 451, 453,
        457, 459, 462, 468, 469, 467, 446, 418, 388, 371, 357, 350,
      ],
      ink: Pigment(54, 69, 93), haze: Pigment(106, 109, 133), base: 425, roughness: 3, trees: true
    )
    ridge(
      [
        395, 403, 427, 438, 447, 464, 475, 487, 502, 510, 514, 523, 540,
        554, 566, 570, 574, 562, 550, 535, 512, 490, 457, 449, 427,
      ],
      ink: Pigment(36, 49, 69), haze: Pigment(56, 71, 90), base: 540, roughness: 4, trees: true
    )
  }

  /// Interpolate the silhouette, then break the edge up at successively finer scales.
  private mutating func ridge(
    _ elevations: [Float], ink: Pigment, haze: Pigment, base: Int, roughness: Float,
    trees: Bool = false
  ) {
    var height = [Float](repeating: 0, count: 960)
    for x in 0..<960 {
      let i = x / 40
      let t = Float(x % 40) / 40
      height[x] = elevations[i] + t * (elevations[i + 1] - elevations[i])
    }
    for step in [20, 9, 4, 2, 1] {
      var a: Float = 0
      var b: Float = 0
      for x in 0..<960 {
        if x.isMultiple(of: step) {
          a = b
          b = (random() - 0.5) * Float(step).squareRoot() * roughness * 0.6
        }
        height[x] += a + Float(x % step) / Float(step) * (b - a)
      }
    }
    if trees {
      var x = 0
      while x < 960 {
        let foot = Int(height[x])
        let tree = min(Float(base - foot), base == 540 ? 70 : 27)
        let size = Int(tree * (0.15 + random() * random() * 0.85))
        if size > 3 { pine(x: x, foot: foot, height: size, ink: ink) }
        x += 1 + Int(random() * 5)
      }
    }
    for x in 0..<960 {
      let top = Int(height[x])
      guard top < base else { continue }
      for y in top..<base {
        let t = Float(y - top) / 114
        dab(x, y, Self.wash(ink, haze, t))
      }
    }
  }

  private mutating func pine(x: Int, foot: Int, height: Int, ink: Pigment) {
    let width = 0.13 + random() * 0.11
    for row in 0..<height {
      let span = Float(row) * width
      let left = max(0, x - Int(span * (0.3 + random())))
      let right = min(959, x + Int(span * (0.3 + random())))
      for column in left...right {
        dab(column, foot - height + row, ink)
      }
    }
  }
}
