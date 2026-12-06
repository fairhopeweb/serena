/// Single inline formatting run inside a parsed Markdown block.
public enum MarkdownInline: Sendable, Equatable, Hashable {
  case text(String)
  case bold(String)
  case italic(String)
  case code(String)
  case link(label: String, url: String)
}

/// Top-level block node emitted by `MarkdownParser.parse(_:)`.
public enum MarkdownBlock: Sendable, Equatable, Hashable {
  case heading(level: Int, inlines: [MarkdownInline])
  case paragraph(inlines: [MarkdownInline])
  case codeBlock(language: String?, code: String)
  case blockquote(inlines: [MarkdownInline])
  case bulletItem(inlines: [MarkdownInline])
  case orderedItem(index: Int, inlines: [MarkdownInline])
  case divider
}

/// Pure-Swift, streaming-safe, linear-time (`O(n)`) Markdown block & inline parser.
///
/// Handles partial/unclosed fenced code blocks gracefully while LLM tokens stream in, sanitizes
/// link URLs against unsafe schemes, and avoids quadratic backtracking on unclosed delimiters.
public enum MarkdownParser {
  internal struct InlineScanState {
    var noBacktickFrom = Int.max
    var noDoubleStarFrom = Int.max
    var noDoubleUnderFrom = Int.max
    var noSingleStarFrom = Int.max
    var noSingleUnderFrom = Int.max
    var noLinkCloseFrom = Int.max
  }

  private struct BlockAccumulator {
    var blocks: [MarkdownBlock] = []
    var paragraphLines: [String] = []
    var quoteLines: [String] = []
    var inFence = false
    var fenceChar: UInt8 = 0
    var fenceLength = 0
    var fenceLanguage: String?
    var fenceLines: [String] = []

    mutating func flushParagraph() {
      guard !paragraphLines.isEmpty else { return }
      let joined = paragraphLines.joined(separator: " ")
      paragraphLines.removeAll(keepingCapacity: true)
      blocks.append(.paragraph(inlines: MarkdownParser.parseInlines(joined)))
    }

    mutating func flushQuote() {
      guard !quoteLines.isEmpty else { return }
      let joined = quoteLines.joined(separator: " ")
      quoteLines.removeAll(keepingCapacity: true)
      blocks.append(.blockquote(inlines: MarkdownParser.parseInlines(joined)))
    }

    mutating func finishFence() {
      blocks.append(
        .codeBlock(language: fenceLanguage, code: fenceLines.joined(separator: "\n"))
      )
      inFence = false
      fenceLanguage = nil
      fenceLines.removeAll(keepingCapacity: true)
    }
  }

  /// Parses `source` into structured `MarkdownBlock` values in strictly linear time.
  public static func parse(_ source: String) -> [MarkdownBlock] {
    guard !source.isEmpty else { return [] }
    let lines = Self.splitLines(source)
    var acc = BlockAccumulator()

    for line in lines {
      Self.consumeLine(line, into: &acc)
    }

    // Streaming safety: emit unclosed fenced code block cleanly instead of discarding or crashing.
    if acc.inFence {
      acc.finishFence()
    }
    acc.flushParagraph()
    acc.flushQuote()
    return acc.blocks
  }

  /// Parses inline emphasis, code spans, and sanitized links in linear `O(n)` time.
  public static func parseInlines(_ text: String) -> [MarkdownInline] {
    let bytes = Array(text.utf8)
    guard !bytes.isEmpty else { return [] }
    var state = InlineScanState()
    var result: [MarkdownInline] = []
    var plainBuffer: [UInt8] = []
    var idx = 0

    func flushPlain() {
      guard !plainBuffer.isEmpty else { return }
      let str = String(decoding: plainBuffer, as: UTF8.self)
      plainBuffer.removeAll(keepingCapacity: true)
      Self.appendText(str, to: &result)
    }

    while idx < bytes.count {
      let b = bytes[idx]
      if b == 0x5C && idx + 1 < bytes.count && Self.isEscapableASCII(bytes[idx + 1]) {
        plainBuffer.append(bytes[idx + 1])
        idx += 2
        continue
      }
      if let (inline, nextIdx) = Self.scanInlineToken(bytes: bytes, from: idx, state: &state) {
        flushPlain()
        if case .text(let fallback) = inline {
          Self.appendText(fallback, to: &result)
        } else {
          result.append(inline)
        }
        idx = nextIdx
        continue
      }
      plainBuffer.append(b)
      idx += 1
    }

    flushPlain()
    return result
  }

  /// Validates and trims a link URL, rejecting protocol-relative, control-char, and non-allowlisted
  /// schemes (`javascript:`, `vbscript:`, `data:`).
  public static func sanitizeURL(_ raw: String) -> String? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    for scalar in trimmed.unicodeScalars {
      let v = scalar.value
      if v <= 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
        return nil
      }
    }
    let lowered = trimmed.lowercased()
    if lowered.hasPrefix("//") || lowered.hasPrefix("/\\") || lowered.hasPrefix("\\") {
      return nil
    }
    if lowered.hasPrefix("https://") {
      return trimmed.utf8.count > 8 ? trimmed : nil
    }
    if lowered.hasPrefix("http://") {
      return trimmed.utf8.count > 7 ? trimmed : nil
    }
    if lowered.hasPrefix("mailto:") {
      return trimmed.utf8.count > 7 ? trimmed : nil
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

  private static func consumeLine(_ line: String, into acc: inout BlockAccumulator) {
    if acc.inFence {
      if Self.isClosingFence(line, char: acc.fenceChar, minCount: acc.fenceLength) {
        acc.finishFence()
      } else {
        acc.fenceLines.append(line)
      }
      return
    }

    if let fence = Self.parseOpeningFence(line) {
      acc.flushParagraph()
      acc.flushQuote()
      acc.inFence = true
      acc.fenceChar = fence.char
      acc.fenceLength = fence.count
      acc.fenceLanguage = fence.language
      acc.fenceLines.removeAll(keepingCapacity: true)
      return
    }

    let trimmed = line.trimmingASCIIWhitespace()
    if trimmed.isEmpty {
      acc.flushParagraph()
      acc.flushQuote()
      return
    }

    if let quoteText = Self.parseBlockquoteLine(line) {
      acc.flushParagraph()
      acc.quoteLines.append(quoteText)
      return
    }
    acc.flushQuote()

    if let (level, headingText) = Self.parseHeading(trimmed) {
      acc.flushParagraph()
      acc.blocks.append(.heading(level: level, inlines: Self.parseInlines(headingText)))
      return
    }
    if Self.isHorizontalRule(trimmed) {
      acc.flushParagraph()
      acc.blocks.append(.divider)
      return
    }
    if let bulletText = Self.parseBulletItem(trimmed) {
      acc.flushParagraph()
      acc.blocks.append(.bulletItem(inlines: Self.parseInlines(bulletText)))
      return
    }
    if let (index, orderedText) = Self.parseOrderedItem(trimmed) {
      acc.flushParagraph()
      acc.blocks.append(.orderedItem(index: index, inlines: Self.parseInlines(orderedText)))
      return
    }
    acc.paragraphLines.append(trimmed)
  }
}
