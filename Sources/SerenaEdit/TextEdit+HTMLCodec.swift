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
    guard html.utf8.contains(0x26) else { return html }
    let bytes = Array(html.utf8)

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
  /// is a relative/fragment URL. Rejects `javascript:`, `vbscript:`, `data:`, `file:`,
  /// protocol-relative (`//`), and whitespace/control/entity-obfuscated vectors.
  public static func isSafeURL(_ url: String) -> Bool {
    SerenaURLSanitizer.sanitize(unescape(url), allowTel: true) != nil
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
    let trimmed = raw.trimmingASCIIWhitespace()
    if trimmed.hasPrefix("#") {
      return decodeHexColor(trimmed)
    }
    let parts = trimmed.split(separator: ",")
    guard parts.count == 4,
      let r = Float(String(parts[0]).trimmingASCIIWhitespace()),
      let g = Float(String(parts[1]).trimmingASCIIWhitespace()),
      let b = Float(String(parts[2]).trimmingASCIIWhitespace()),
      let a = Float(String(parts[3]).trimmingASCIIWhitespace()),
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
