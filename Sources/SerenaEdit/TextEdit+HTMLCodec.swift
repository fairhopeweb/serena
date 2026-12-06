import SerenaCore

extension TextEditHTML {
  /// Escapes HTML special characters (`&`, `<`, `>`, `"`, `'`) into named entities.
  public static func escape(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count)
    appendEscaped(text, to: &out)
    return out
  }

  /// Unescapes HTML named and numeric character entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`,
  /// `&apos;`, `&#39;`, `&nbsp;`, `&#123;`, `&#x1F600;`) in guaranteed linear time.
  public static func unescape(_ html: String) -> String {
    let bytes = Array(html.utf8)
    guard bytes.contains(0x26) else { return html }

    var out = ""
    out.reserveCapacity(bytes.count)
    var i = 0
    var chunkStart = 0

    while i < bytes.count {
      guard bytes[i] == 0x26 else {
        i += 1
        continue
      }
      if chunkStart < i {
        out.append(contentsOf: String(decoding: bytes[chunkStart..<i], as: UTF8.self))
      }
      if let (scalar, nextIndex) = decodeEntity(in: bytes, from: i) {
        out.unicodeScalars.append(scalar)
        i = nextIndex
        chunkStart = i
      } else {
        out.append("&")
        i += 1
        chunkStart = i
      }
    }
    if chunkStart < bytes.count {
      out.append(contentsOf: String(decoding: bytes[chunkStart..<bytes.count], as: UTF8.self))
    }
    return out
  }

  /// Returns whether `url` uses an allowlisted safe scheme (`http`, `https`, `mailto`, `tel`) or
  /// is a relative/fragment URL. Rejects `javascript:`, `vbscript:`, `data:`, `file:`, and
  /// whitespace/control/entity-obfuscated variants with no length-truncation bypass.
  public static func isSafeURL(_ url: String) -> Bool {
    let decoded = unescape(url)
    var hasVisibleScalar = false
    var scheme = ""
    var schemeOverflow = false
    var foundColon = false
    var foundDelimiter = false

    for scalar in decoded.unicodeScalars {
      if scalar.value <= 0x20 || scalar.value == 0x7F {
        continue
      }
      hasVisibleScalar = true
      if scalar == ":" {
        foundColon = true
        break
      }
      if scalar == "/" || scalar == "?" || scalar == "#" {
        foundDelimiter = true
        break
      }
      let lowerValue =
        (scalar.value >= 0x41 && scalar.value <= 0x5A) ? (scalar.value + 32) : scalar.value
      let isSchemeChar =
        (lowerValue >= 0x61 && lowerValue <= 0x7A)
        || (lowerValue >= 0x30 && lowerValue <= 0x39)
        || lowerValue == 0x2B || lowerValue == 0x2D || lowerValue == 0x2E
      if !isSchemeChar {
        return false
      }
      if scheme.utf8.count < 16, let lowerScalar = Unicode.Scalar(lowerValue) {
        scheme.unicodeScalars.append(lowerScalar)
      } else {
        schemeOverflow = true
      }
    }

    guard hasVisibleScalar else { return false }
    if foundDelimiter || !foundColon {
      return true
    }
    guard !schemeOverflow else { return false }
    return scheme == "http" || scheme == "https" || scheme == "mailto" || scheme == "tel"
  }

  internal static func appendEscaped(_ text: String, to out: inout String) {
    for scalar in text.unicodeScalars {
      switch scalar {
      case "&":
        out.append("&amp;")
      case "<":
        out.append("&lt;")
      case ">":
        out.append("&gt;")
      case "\"":
        out.append("&quot;")
      case "'":
        out.append("&apos;")
      default:
        out.unicodeScalars.append(scalar)
      }
    }
  }

  internal static func encodeHighlightColor(_ color: Color) -> String {
    "\(color.red),\(color.green),\(color.blue),\(color.alpha)"
  }

  internal static func decodeHighlightColor(_ raw: String) -> Color? {
    let trimmed = raw.trimmingASCIISpaces()
    if trimmed.hasPrefix("#") {
      return decodeHexColor(trimmed)
    }
    let parts = trimmed.split(separator: ",")
    guard parts.count == 4,
      let r = Float(parts[0].trimmingASCIISpaces()),
      let g = Float(parts[1].trimmingASCIISpaces()),
      let b = Float(parts[2].trimmingASCIISpaces()),
      let a = Float(parts[3].trimmingASCIISpaces()),
      r.isFinite && g.isFinite && b.isFinite && a.isFinite
    else {
      return nil
    }
    return Color(red: r, green: g, blue: b, alpha: a)
  }

  private static func decodeEntity(
    in bytes: [UInt8],
    from ampIndex: Int
  ) -> (Unicode.Scalar, Int)? {
    let maxEnd = min(ampIndex + 34, bytes.count)
    var semiIndex: Int?
    var cursor = ampIndex + 1
    while cursor < maxEnd {
      let byte = bytes[cursor]
      if byte == 0x3B {
        semiIndex = cursor
        break
      }
      if byte <= 0x20 || byte == 0x26 || byte == 0x3C {
        return nil
      }
      cursor += 1
    }
    guard let end = semiIndex, end > ampIndex + 1 else { return nil }
    let body = String(decoding: bytes[(ampIndex + 1)..<end], as: UTF8.self)
    guard let scalar = decodeEntityBody(body) else { return nil }
    return (scalar, end + 1)
  }

  private static func decodeEntityBody(_ body: String) -> Unicode.Scalar? {
    if body.hasPrefix("#x") || body.hasPrefix("#X") {
      let hex = body.dropFirst(2)
      guard !hex.isEmpty,
        hex.utf8.allSatisfy(Self.isASCIIHexDigit),
        let value = UInt32(hex, radix: 16),
        value != 0
      else {
        return nil
      }
      return Unicode.Scalar(value)
    }
    if body.hasPrefix("#") {
      let dec = body.dropFirst(1)
      guard !dec.isEmpty,
        dec.utf8.allSatisfy(Self.isASCIIDigit),
        let value = UInt32(dec, radix: 10),
        value != 0
      else {
        return nil
      }
      return Unicode.Scalar(value)
    }
    switch body {
    case "amp", "AMP":
      return "&"
    case "lt", "LT":
      return "<"
    case "gt", "GT":
      return ">"
    case "quot", "QUOT":
      return "\""
    case "apos":
      return "'"
    case "nbsp", "NBSP":
      return Unicode.Scalar(0x00A0)
    case "colon":
      return ":"
    case "Tab":
      return "\t"
    case "NewLine":
      return "\n"
    default:
      return nil
    }
  }

  private static func decodeHexColor(_ hexWithHash: String) -> Color? {
    let hex = hexWithHash.dropFirst()
    guard hex.count == 6 || hex.count == 8,
      hex.utf8.allSatisfy(Self.isASCIIHexDigit),
      let raw = UInt32(hex, radix: 16)
    else {
      return nil
    }
    if hex.count == 6 {
      let r = Float((raw >> 16) & 0xFF) / 255.0
      let g = Float((raw >> 8) & 0xFF) / 255.0
      let b = Float(raw & 0xFF) / 255.0
      return .srgb(red: r, green: g, blue: b)
    }
    let r = Float((raw >> 24) & 0xFF) / 255.0
    let g = Float((raw >> 16) & 0xFF) / 255.0
    let b = Float((raw >> 8) & 0xFF) / 255.0
    let a = Float(raw & 0xFF) / 255.0
    return .srgb(red: r, green: g, blue: b, alpha: a)
  }

  private static func isASCIIDigit(_ byte: UInt8) -> Bool {
    byte >= 0x30 && byte <= 0x39
  }

  private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39)
      || (byte >= 0x41 && byte <= 0x46)
      || (byte >= 0x61 && byte <= 0x66)
  }
}

extension StringProtocol {
  internal func trimmingASCIISpaces() -> String {
    let bytes = Array(utf8)
    var lo = 0
    var hi = bytes.count
    while lo < hi && bytes[lo] <= 0x20 {
      lo += 1
    }
    while hi > lo && bytes[hi - 1] <= 0x20 {
      hi -= 1
    }
    return String(decoding: bytes[lo..<hi], as: UTF8.self)
  }

  internal func lowercasedASCII() -> String {
    var out = ""
    out.reserveCapacity(utf8.count)
    for scalar in unicodeScalars {
      if scalar.value >= 0x41 && scalar.value <= 0x5A,
        let lowered = Unicode.Scalar(scalar.value + 32)
      {
        out.unicodeScalars.append(lowered)
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }
}
