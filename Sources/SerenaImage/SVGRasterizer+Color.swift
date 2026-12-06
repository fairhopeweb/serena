extension SVGRasterizer {
  private static let namedColors: [String: UInt32] = [
    "black": 0x0000_00FF,
    "white": 0xFFFF_FFFF,
    "red": 0xFF00_00FF,
    "green": 0x0080_00FF,
    "lime": 0x00FF_00FF,
    "blue": 0x0000_FFFF,
    "yellow": 0xFFFF_00FF,
    "cyan": 0x00FF_FFFF,
    "aqua": 0x00FF_FFFF,
    "magenta": 0xFF00_FFFF,
    "fuchsia": 0xFF00_FFFF,
    "gray": 0x8080_80FF,
    "grey": 0x8080_80FF,
    "silver": 0xC0C0_C0FF,
    "maroon": 0x8000_00FF,
    "olive": 0x8080_00FF,
    "teal": 0x0080_80FF,
    "navy": 0x0000_80FF,
    "purple": 0x8000_80FF,
    "orange": 0xFFA5_00FF,
    "pink": 0xFFC0_CBFF,
    "brown": 0xA52A_2AFF,
    "gold": 0xFFD7_00FF,
    "indigo": 0x4B00_82FF,
    "violet": 0xEE82_EEFF,
    "coral": 0xFF7F_50FF,
    "crimson": 0xDC14_3CFF,
    "tomato": 0xFF63_47FF,
    "salmon": 0xFA80_72FF,
    "turquoise": 0x40E0_D0FF,
    "skyblue": 0x87CE_EBFF,
    "steelblue": 0x4682_B4FF,
    "slategray": 0x7080_90FF,
    "darkgray": 0xA9A9_A9FF,
    "lightgray": 0xD3D3_D3FF,
    "rebeccapurple": 0x6633_99FF,
  ]

  internal static func parseColor(_ raw: String) -> SVGColor? {
    let text = raw.trimmingASCIIWhitespace().lowercased()
    if text.isEmpty || text == "none" { return nil }
    if text == "transparent" { return SVGColor(r: 0, g: 0, b: 0, a: 0) }
    if text == "currentcolor" { return .black }
    if let packed = namedColors[text] {
      return SVGColor(
        r: Float((packed >> 24) & 0xFF) / 255.0,
        g: Float((packed >> 16) & 0xFF) / 255.0,
        b: Float((packed >> 8) & 0xFF) / 255.0,
        a: Float(packed & 0xFF) / 255.0
      )
    }
    if text.hasPrefix("#") {
      return parseHexColor(String(text.dropFirst()))
    }
    if text.hasPrefix("rgb(") || text.hasPrefix("rgba(") {
      return parseRGBFunction(text)
    }
    return nil
  }

  private static func parseHexColor(_ hex: String) -> SVGColor? {
    let bytes = Array(hex.utf8)
    func nibble(_ b: UInt8) -> UInt32? {
      if b >= 0x30 && b <= 0x39 { return UInt32(b - 0x30) }
      if b >= 0x61 && b <= 0x66 { return UInt32(b - 0x61 + 10) }
      return nil
    }
    switch bytes.count {
    case 3, 4:
      guard let r = nibble(bytes[0]), let g = nibble(bytes[1]), let b = nibble(bytes[2]) else {
        return nil
      }
      let a: UInt32
      if bytes.count == 4 {
        guard let parsedA = nibble(bytes[3]) else { return nil }
        a = parsedA * 17
      } else {
        a = 255
      }
      return SVGColor(
        r: Float(r * 17) / 255.0,
        g: Float(g * 17) / 255.0,
        b: Float(b * 17) / 255.0,
        a: Float(a) / 255.0
      )
    case 6, 8:
      var vals: [UInt32] = []
      vals.reserveCapacity(4)
      for pair in stride(from: 0, to: bytes.count, by: 2) {
        guard let hi = nibble(bytes[pair]), let lo = nibble(bytes[pair + 1]) else { return nil }
        vals.append((hi << 4) | lo)
      }
      let a = bytes.count == 8 ? vals[3] : 255
      return SVGColor(
        r: Float(vals[0]) / 255.0,
        g: Float(vals[1]) / 255.0,
        b: Float(vals[2]) / 255.0,
        a: Float(a) / 255.0
      )
    default:
      return nil
    }
  }

  private static func parseRGBFunction(_ text: String) -> SVGColor? {
    guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"),
      open < close
    else { return nil }
    let inner = text[text.index(after: open)..<close]
    let tokens = inner.split { $0 == "," || $0 == " " || $0 == "\t" || $0 == "/" }
    guard tokens.count >= 3 else { return nil }

    func parseChannel(_ tok: Substring) -> Float? {
      if tok.hasSuffix("%") {
        guard let v = Float(tok.dropLast()) else { return nil }
        return clamp01(v / 100.0)
      }
      guard let v = Float(tok) else { return nil }
      return clamp01(v / 255.0)
    }

    guard let r = parseChannel(tokens[0]),
      let g = parseChannel(tokens[1]),
      let b = parseChannel(tokens[2])
    else { return nil }

    var a: Float = 1.0
    if tokens.count >= 4 {
      let tok = tokens[3]
      if tok.hasSuffix("%") {
        if let v = Float(tok.dropLast()) { a = clamp01(v / 100.0) }
      } else if let v = Float(tok) {
        a = clamp01(v)
      }
    }
    return SVGColor(r: r, g: g, b: b, a: a)
  }
}
