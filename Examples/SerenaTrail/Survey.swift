import Serena
import SerenaRender

/// A synthetic relief plate. A single immutable raster supplies the hillshade, vegetation,
/// shoreline and contour ink. Canvas overlays stay vector-sharp at every magnification.
enum Survey {
  // Extra terrain outside the survey frame accommodates different window aspect ratios.
  static let bleed = SIMD2<Float>(60, 96)
  private static let width = 1016
  private static let height = 992
  static let size = SIMD2<Float>(Float(width), Float(height))
  private static let step = 4
  private static let columns = width / step + 1
  static let terrain = drawPlate()

  private static func drawPlate() -> Image {
    var grid: [Float] = []
    for y in stride(from: 0, through: height, by: step) {
      for x in stride(from: 0, through: width, by: step) {
        grid.append(relief(Float(x) - bleed.x, Float(y) - bleed.y))
      }
    }
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      let v = Float(y % step) / Float(step)
      for x in 0..<width {
        let u = Float(x % step) / Float(step)
        let index = (y / step) * columns + x / step
        let a = grid[index]
        let b = grid[index + 1]
        let c = grid[index + columns]
        let d = grid[index + columns + 1]
        let altitude = mix(mix(a, b, u), mix(c, d, u), v)
        let dx = mix(b - a, d - c, v) / Float(step)
        let dy = mix(c - a, d - b, u) / Float(step)
        let grain = random(x, y) * 6
        let ry = Float(y - 320) - bleed.y
        let rx = Float(x - 198) - bleed.x + ry * 0.22
        let inBasin = distance(rx * 1.32, ry) < 144
        let ink = color(altitude, dx, dy, grain, inBasin)
        let offset = (y * width + x) * 4
        bytes[offset] = UInt8(clamping: Int(ink.x))
        bytes[offset + 1] = UInt8(clamping: Int(ink.y))
        bytes[offset + 2] = UInt8(clamping: Int(ink.z))
      }
    }
    return Image(
      framebuffer: .init(width: width, height: height, bytes: bytes), contentMode: .stretch
    )
  }

  /// Warped survey coordinates keep the larger spurs coherent across the drainage basins.
  private static func relief(_ x: Float, _ y: Float) -> Float {
    let u = x + 32 * noise(x, y, 104) + 9 * noise(y + 12, x, 40)
    let v = y + 39 * noise(y, x, 128) + 8 * noise(x, y + 47, 36)
    let crags = 28 * noise(u, v, 49) + 9 * noise(u, v, 20) + 3 * noise(u, v, 9)
    let ridge = 2_390 - distance((u - 484) * 0.77, v - 169) * 2.36
    let east = 2_485 - distance(u - 824, v - 67) * 2.8
    let spur = 2_210 - distance(u - 635, v - 302) * 2.3
    let south = 2_330 - distance((u - 392) * 0.9, v - 628) * 2.8
    let west = 2_242 - distance(u - 36, v - 70) * 2.9
    let hills = max(west, east, south, ridge, spur)
    let valley = 1_465 + 81 * noise(u, v, 154) + 62 * noise(v, u, 80)
    // Mirror Lake: glacial trough and terminal moraine.
    let bowl = distance((u - 198 + (v - 320) * 0.22) * 1.4, v - 320)
    let tarn = 1_810 + (bowl - 98) * 1.34
    let heights = max(hills, valley, 2_064 - distance(u - 95, v - 276) * 2.8)
    let bank = max(heights, 1_932 - (bowl - 141) * 1.55)
    return mix(tarn, bank, min(1, max(0, (bowl - 98) / 53))) + crags
  }

  private static func color(
    _ z: Float, _ dx: Float, _ dy: Float, _ grain: Float, _ inBasin: Bool
  ) -> SIMD3<Float> {
    let slope = (dx * dx + dy * dy + 0.1).squareRoot()
    if inBasin && z < 1_810 {
      if 1_810 - z < slope * 1.3 { return SIMD3(71, 126, 131) + grain }
      let depth = min(1, (1_810 - z) / 60)
      return SIMD3(150, 208, 208) - SIMD3<Float>(47, 23, 13) * depth + grain
    }
    let shade = 17 * (dx + dy * 0.85) / (1.2 + slope)
    let tint = min(1, max(0, (z - 1_510) / 495))
    let rock = min(18, (z - 1_975) * 0.05)
    // Normalize distance to a level set by local slope for even-width survey lines.
    let level = (z / 25).rounded()
    let delta = abs(z - level * 25) / slope
    let major = Int(level).isMultiple(of: 4)
    let width: Float = major ? 1.18 : 0.93
    let coverage = max(0, width - delta) * (major ? 0.50 : 0.31)
    let light = shade + grain
    if z < 1_950 {
      return SIMD3(
        mix(130 + 65 * tint + light, 41, coverage),
        mix(164 + 48 * tint + light, 82, coverage),
        mix(137 + 35 * tint + light, 66, coverage))
    }
    return SIMD3(
      mix(224 + rock + light, 113, coverage),
      mix(222 + rock + light, 96, coverage),
      mix(193 + rock + light, 61, coverage))
  }

  private static func distance(_ x: Float, _ y: Float) -> Float {
    (x * x + y * y).squareRoot()
  }

  private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
  }

  private static func noise(_ x: Float, _ y: Float, _ scale: Float) -> Float {
    let i = (x / scale).rounded(.down)
    let j = (y / scale).rounded(.down)
    let u = x / scale - i
    let v = y / scale - j
    let a = Int(i)
    let b = Int(j)
    let t = u * u * (3 - 2 * u)
    let top = mix(random(a, b), random(a + 1, b), t)
    let bottom = mix(random(a, b + 1), random(a + 1, b + 1), t)
    return mix(top, bottom, v * v * (3 - 2 * v))
  }

  private static func random(_ x: Int, _ y: Int) -> Float {
    var hash = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663)
    hash ^= hash >> 13
    hash &*= 0x85EB_CA6B
    hash ^= hash >> 16
    return Float(hash & 0xFFFF) / 32_768 - 1
  }
}
