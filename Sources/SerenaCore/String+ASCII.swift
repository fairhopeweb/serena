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
  /// and safe single-slash, relative, or fragment paths while rejecting dangerous schemes
  /// (`javascript:`, `vbscript:`, `data:`, `file:`), protocol-relative (`//`), backslash,
  /// empty-authority, and control-character vectors.
  package static func sanitize(_ raw: String, allowTel: Bool = false) -> String? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    for scalar in trimmed.unicodeScalars {
      let value = scalar.value
      if value <= 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F) {
        return nil
      }
    }
    let lowered = trimmed.lowercasedASCII()
    if lowered.hasPrefix("//") || lowered.hasPrefix("/\\") || lowered.hasPrefix("\\") {
      return nil
    }
    if lowered.hasPrefix("https://") {
      return hasValidAuthority(trimmed, after: 8) ? trimmed : nil
    }
    if lowered.hasPrefix("http://") {
      return hasValidAuthority(trimmed, after: 7) ? trimmed : nil
    }
    if lowered.hasPrefix("mailto:") {
      return trimmed.utf8.count > 7 ? trimmed : nil
    }
    if allowTel && lowered.hasPrefix("tel:") {
      return trimmed.utf8.count > 4 ? trimmed : nil
    }
    if lowered.hasPrefix("/") || lowered.hasPrefix("./") || lowered.hasPrefix("../")
      || lowered.hasPrefix("#")
    {
      return trimmed
    }
    if let colon = lowered.firstIndex(of: ":") {
      let scheme = lowered[..<colon]
      if !scheme.contains("/") && !scheme.contains("?") && !scheme.contains("#") {
        return nil
      }
    }
    return trimmed
  }

  private static func hasValidAuthority(_ url: String, after prefixCount: Int) -> Bool {
    guard url.utf8.count > prefixCount else { return false }
    let start = url.utf8.index(url.utf8.startIndex, offsetBy: prefixCount)
    let rest = url[start...]
    let end = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
    let auth = rest[..<end]
    return auth.first.map { $0 != "@" && $0 != ":" && !auth.contains("\\") } ?? false
  }
}
