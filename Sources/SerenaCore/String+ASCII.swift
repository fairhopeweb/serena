/// Shared allocation-light ASCII string helpers and canonical URL sanitization across Serena.
extension String {
  /// Returns a copy with leading and trailing ASCII whitespace (` `, `\t`, `\r`, `\n`) removed.
  @inlinable
  public func trimmingASCIIWhitespace() -> String {
    let view = utf8
    var start = view.startIndex
    var end = view.endIndex
    while start < end && Self.isASCIIWhitespace(view[start]) {
      start = view.index(after: start)
    }
    while end > start {
      let prev = view.index(before: end)
      if Self.isASCIIWhitespace(view[prev]) {
        end = prev
      } else {
        break
      }
    }
    if start == view.startIndex && end == view.endIndex {
      return self
    }
    return String(self[start..<end])
  }

  /// Returns a copy with ASCII uppercase letters (`A`...`Z`) folded to lowercase (`a`...`z`),
  /// preserving non-ASCII UTF-8 scalars verbatim.
  public func lowercasedASCII() -> String {
    var needsChange = false
    for byte in utf8 where byte >= 0x41 && byte <= 0x5A {
      needsChange = true
      break
    }
    guard needsChange else { return self }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(utf8.count)
    for byte in utf8 {
      bytes.append((byte >= 0x41 && byte <= 0x5A) ? (byte + 32) : byte)
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  @inlinable
  internal static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
  }
}

/// Canonical URL allowlist validator shared across `SerenaUI`, `SerenaMarkdown`, and `SerenaEdit`.
package enum SerenaURLSanitizer {
  /// Validates and trims `raw`, permitting `https://`, `http://`, `mailto:`, optional `tel:`,
  /// relative paths, fragments and explicitly registered schemes. The file scheme only
  /// accepts absolute local paths. A link handler must still enforce its filesystem scope.
  package static func sanitize(
    _ raw: String, allowTel: Bool = false, allowedSchemes: Set<String> = []
  ) -> String? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    for scalar in trimmed.unicodeScalars {
      let value = scalar.value
      if value <= 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F) {
        return nil
      }
    }
    // Delimiters are ASCII bytes even when combined with a following Unicode mark.
    let bytes = trimmed.lowercasedASCII().utf8
    guard !bytes.starts(with: "//".utf8), !bytes.starts(with: "/\\".utf8),
      bytes.first != 0x5C
    else { return nil }
    guard
      let index = bytes.firstIndex(where: {
        $0 == 0x3A || $0 == 0x2F || $0 == 0x3F || $0 == 0x23
      }), bytes[index] == 0x3A
    else { return trimmed }
    let scheme = String(decoding: bytes[..<index], as: UTF8.self)
    let body = bytes[bytes.index(after: index)...]
    guard !body.isEmpty else { return nil }
    switch scheme {
    case "javascript", "vbscript", "data":
      return nil
    case "https", "http":
      return hasValidAuthority(body) ? trimmed : nil
    case "mailto":
      return trimmed
    case "tel" where allowTel:
      return trimmed
    default:
      guard allowedSchemes.contains(where: { $0.lowercasedASCII() == scheme }),
        isRegisteredLink(body, scheme: scheme)
      else { return nil }
      return trimmed
    }
  }

  private static func isRegisteredLink(
    _ body: Substring.UTF8View, scheme: String
  ) -> Bool {
    guard let first = scheme.utf8.first, (97...122).contains(first),
      scheme.utf8.allSatisfy({
        (97...122).contains($0) || (48...57).contains($0) || $0 == 43 || $0 == 45 || $0 == 46
      }),
      !body.contains(0x5C), !body.contains("%00".utf8)
    else { return false }
    if scheme == "file" {
      let path = body.prefix { $0 != 0x3F && $0 != 0x23 }
      guard path.starts(with: "///".utf8), path.count > 3, !path.starts(with: "////".utf8),
        !body.contains("%5c".utf8), !body.contains("%2f".utf8), !body.contains("%2e".utf8)
      else { return false }
      return !path.split(separator: 0x2F).contains { $0.elementsEqual("..".utf8) }
    }
    return !body.starts(with: "//".utf8) || hasValidAuthority(body)
  }

  private static func hasValidAuthority(_ body: Substring.UTF8View) -> Bool {
    guard body.starts(with: "//".utf8) else { return false }
    let authority = body.dropFirst(2).prefix { $0 != 0x2F && $0 != 0x3F && $0 != 0x23 }
    guard let first = authority.first else { return false }
    return first != 0x40 && first != 0x3A && !authority.contains(0x5C)
  }
}
