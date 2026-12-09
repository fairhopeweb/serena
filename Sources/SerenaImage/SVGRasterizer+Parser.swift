extension SVGRasterizer {
  internal static func scanTags(_ bytes: [UInt8]) throws(ImageError) -> [XMLTag] {
    var tags: [XMLTag] = []
    var i = 0
    if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
      i = 3
    }
    while i < bytes.count {
      while i < bytes.count && bytes[i] != 0x3C { i += 1 }
      guard i + 1 < bytes.count else { break }
      i += 1
      if skipCommentOrPI(bytes, index: &i) { continue }

      let tag = scanSingleTag(bytes, index: &i)
      if !tag.name.isEmpty {
        tags.append(tag)
        if tags.count > maxElements * 3 {
          throw .corruptData("SVG tag count exceeded safety limit")
        }
      }
    }
    return tags
  }

  private static func skipCommentOrPI(_ bytes: [UInt8], index i: inout Int) -> Bool {
    if i + 2 < bytes.count && bytes[i] == 0x21 && bytes[i + 1] == 0x2D && bytes[i + 2] == 0x2D {
      i += 3
      while i + 2 < bytes.count {
        if bytes[i] == 0x2D && bytes[i + 1] == 0x2D && bytes[i + 2] == 0x3E {
          i += 3
          return true
        }
        i += 1
      }
      i = bytes.count
      return true
    }
    if bytes[i] == 0x3F || bytes[i] == 0x21 {
      while i < bytes.count && bytes[i] != 0x3E { i += 1 }
      if i < bytes.count { i += 1 }
      return true
    }
    return false
  }

  private static func scanSingleTag(_ bytes: [UInt8], index i: inout Int) -> XMLTag {
    let isClosing = bytes[i] == 0x2F
    if isClosing { i += 1 }
    while i < bytes.count && isWhitespace(bytes[i]) { i += 1 }
    let nameStart = i
    while i < bytes.count && isNameChar(bytes[i]) { i += 1 }
    let rawName = String(decoding: bytes[nameStart..<i], as: UTF8.self).lowercased()
    let tagName: String
    if let colon = rawName.lastIndex(of: ":") {
      tagName = String(rawName[rawName.index(after: colon)...])
    } else {
      tagName = rawName
    }

    var attrs: [String: String] = [:]
    var isSelfClosing = false
    while i < bytes.count {
      while i < bytes.count && isWhitespace(bytes[i]) { i += 1 }
      guard i < bytes.count else { break }
      if bytes[i] == 0x3E {
        i += 1
        break
      }
      if bytes[i] == 0x2F {
        isSelfClosing = true
        i += 1
        if i < bytes.count && bytes[i] == 0x3E { i += 1 }
        break
      }
      let attrStart = i
      while i < bytes.count && isNameChar(bytes[i]) { i += 1 }
      if i == attrStart {
        i += 1
        continue
      }
      let attrName = String(decoding: bytes[attrStart..<i], as: UTF8.self).lowercased()
      while i < bytes.count && isWhitespace(bytes[i]) { i += 1 }
      var attrValue = ""
      if i < bytes.count && bytes[i] == 0x3D {
        i += 1
        while i < bytes.count && isWhitespace(bytes[i]) { i += 1 }
        attrValue = scanAttributeValue(bytes, index: &i)
      }
      attrs[attrName] = attrValue
    }
    return XMLTag(
      name: tagName,
      attributes: attrs,
      isClosing: isClosing,
      isSelfClosing: isSelfClosing
    )
  }

  private static func scanAttributeValue(_ bytes: [UInt8], index i: inout Int) -> String {
    guard i < bytes.count else { return "" }
    if bytes[i] == 0x22 || bytes[i] == 0x27 {
      let quote = bytes[i]
      i += 1
      let valStart = i
      while i < bytes.count && bytes[i] != quote { i += 1 }
      let value = String(decoding: bytes[valStart..<i], as: UTF8.self)
      if i < bytes.count { i += 1 }
      return value
    }
    let valStart = i
    while i < bytes.count && !isWhitespace(bytes[i]) && bytes[i] != 0x3E { i += 1 }
    return String(decoding: bytes[valStart..<i], as: UTF8.self)
  }

  internal static func parseViewBox(_ text: String) -> (Float, Float, Float, Float)? {
    let nums = parseNumberList(text)
    guard nums.count >= 4 else { return nil }
    return (nums[0], nums[1], nums[2], nums[3])
  }

  internal static func parseTransform(_ raw: String) -> Affine2D {
    var result = Affine2D.identity
    let bytes = Array(raw.utf8)
    var i = 0
    while i < bytes.count {
      while i < bytes.count && !(bytes[i] >= 0x41 && bytes[i] <= 0x7A) { i += 1 }
      let nameStart = i
      while i < bytes.count
        && ((bytes[i] >= 0x41 && bytes[i] <= 0x5A) || (bytes[i] >= 0x61 && bytes[i] <= 0x7A))
      {
        i += 1
      }
      let fn = String(decoding: bytes[nameStart..<i], as: UTF8.self).lowercased()
      while i < bytes.count && bytes[i] != 0x28 { i += 1 }
      guard i < bytes.count else { break }
      i += 1
      let argsStart = i
      while i < bytes.count && bytes[i] != 0x29 { i += 1 }
      let args = parseNumberList(String(decoding: bytes[argsStart..<i], as: UTF8.self))
      if i < bytes.count { i += 1 }
      result = result.concatenating(makeAffine(function: fn, args: args))
    }
    return result
  }

  private static func makeAffine(function fn: String, args: [Float]) -> Affine2D {
    switch fn {
    case "translate":
      guard !args.isEmpty else { return .identity }
      return Affine2D(a: 1, b: 0, c: 0, d: 1, tx: args[0], ty: args.count >= 2 ? args[1] : 0)
    case "scale":
      guard !args.isEmpty else { return .identity }
      return Affine2D(a: args[0], b: 0, c: 0, d: args.count >= 2 ? args[1] : args[0], tx: 0, ty: 0)
    case "rotate":
      guard !args.isEmpty else { return .identity }
      let (s, c) = sinCos(Double(args[0]) * Double.pi / 180.0)
      let rot = Affine2D(a: Float(c), b: Float(s), c: Float(-s), d: Float(c), tx: 0, ty: 0)
      if args.count >= 3 {
        let toOrigin = Affine2D(a: 1, b: 0, c: 0, d: 1, tx: args[1], ty: args[2])
        let back = Affine2D(a: 1, b: 0, c: 0, d: 1, tx: -args[1], ty: -args[2])
        return toOrigin.concatenating(rot).concatenating(back)
      }
      return rot
    case "skewx":
      guard let deg = args.first else { return .identity }
      let (s, c) = sinCos(Double(deg) * Double.pi / 180.0)
      return Affine2D(a: 1, b: 0, c: abs(c) > 1e-9 ? Float(s / c) : 0, d: 1, tx: 0, ty: 0)
    case "skewy":
      guard let deg = args.first else { return .identity }
      let (s, c) = sinCos(Double(deg) * Double.pi / 180.0)
      return Affine2D(a: 1, b: abs(c) > 1e-9 ? Float(s / c) : 0, c: 0, d: 1, tx: 0, ty: 0)
    case "matrix":
      guard args.count >= 6 else { return .identity }
      return Affine2D(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
    default:
      return .identity
    }
  }

  internal static func sinCos(_ radians: Double) -> (Double, Double) {
    guard radians.isFinite else { return (0.0, 1.0) }
    let twoPi = 2.0 * Double.pi
    var x = radians.truncatingRemainder(dividingBy: twoPi)
    if x > Double.pi { x -= twoPi }
    if x < -Double.pi { x += twoPi }

    let halfPi = Double.pi * 0.5
    let quadrant: Int
    var u: Double
    if x >= -halfPi * 0.5 && x <= halfPi * 0.5 {
      quadrant = 0
      u = x
    } else if x > halfPi * 0.5 && x <= 1.5 * halfPi {
      quadrant = 1
      u = x - halfPi
    } else if x < -halfPi * 0.5 && x >= -1.5 * halfPi {
      quadrant = 3
      u = x + halfPi
    } else {
      quadrant = 2
      u = x > 0 ? (x - Double.pi) : (x + Double.pi)
    }

    let u2 = u * u
    let s =
      u
      * (1.0
        + u2
        * (-1.0 / 6.0
          + u2
          * (1.0 / 120.0
            + u2 * (-1.0 / 5_040.0 + u2 * (1.0 / 362_880.0 - u2 / 39_916_800.0)))))
    let c =
      1.0
      + u2
      * (-0.5
        + u2
        * (1.0 / 24.0
          + u2
          * (-1.0 / 720.0
            + u2 * (1.0 / 40_320.0 + u2 * (-1.0 / 3_628_800.0 + u2 / 479_001_600.0)))))
    switch quadrant {
    case 0: return (s, c)
    case 1: return (c, -s)
    case 2: return (-s, -c)
    default: return (-c, s)
    }
  }

  internal static func parseNumberList(_ text: String) -> [Float] {
    var scanner = SVGNumberScanner(bytes: Array(text.utf8))
    var out: [Float] = []
    while let value = scanner.nextNumber() {
      out.append(value)
    }
    return out
  }

  private static func isWhitespace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
  }

  private static func isNameChar(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A)
      || (b >= 0x61 && b <= 0x7A)
      || (b >= 0x30 && b <= 0x39)
      || b == 0x2D || b == 0x5F || b == 0x3A || b == 0x2E
  }
}

internal struct SVGNumberScanner {
  let bytes: [UInt8]
  var index = 0

  mutating func skipSeparators() {
    while index < bytes.count {
      let b = bytes[index]
      if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x2C {
        index += 1
      } else {
        break
      }
    }
  }

  func peekByte() -> UInt8? {
    index < bytes.count ? bytes[index] : nil
  }

  /// Parses a single W3C SVG arc flag (`'0'` or `'1'`) without requiring a trailing separator,
  /// matching compact path encodings like `a2 2 0 012 2` and `a4 4 0 100-8`.
  mutating func nextArcFlag() -> Bool? {
    skipSeparators()
    guard index < bytes.count else { return nil }
    let b = bytes[index]
    if b == 0x30 {
      index += 1
      return false
    }
    if b == 0x31 {
      index += 1
      return true
    }
    return nil
  }

  mutating func nextNumber() -> Float? {
    skipSeparators()
    guard index < bytes.count else { return nil }
    let start = index
    if bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
    var hasDigits = false
    while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
      hasDigits = true
      index += 1
    }
    if index < bytes.count && bytes[index] == 0x2E {
      index += 1
      while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        hasDigits = true
        index += 1
      }
    }
    guard hasDigits else {
      index = start
      return nil
    }
    if index < bytes.count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
      let expStart = index
      index += 1
      if index < bytes.count && (bytes[index] == 0x2B || bytes[index] == 0x2D) { index += 1 }
      var hasExpDigits = false
      while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        hasExpDigits = true
        index += 1
      }
      if !hasExpDigits { index = expStart }
    }
    let slice = String(decoding: bytes[start..<index], as: UTF8.self)
    guard let value = Float(slice), value.isFinite else {
      index = start
      return nil
    }
    return value
  }
}

extension Substring {
  internal func trimmingASCIIWhitespace() -> String {
    var s = self
    while let first = s.first, first == " " || first == "\t" || first == "\n" || first == "\r" {
      s = s.dropFirst()
    }
    while let last = s.last, last == " " || last == "\t" || last == "\n" || last == "\r" {
      s = s.dropLast()
    }
    return String(s)
  }
}

extension String {
  internal func trimmingASCIIWhitespace() -> String {
    self[...].trimmingASCIIWhitespace()
  }
}
