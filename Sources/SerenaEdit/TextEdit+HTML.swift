/// Safe, pure-Swift HTML and plain-text serialization/import for `TextEdit`.
///
/// Supports `<b>`, `<i>`, `<code>`, `<u>`, `<s>`, `<a href="...">`, `<p>`, `<br>`,
/// `<h1>`–`<h6>`, `<blockquote>`, `<ul>`/`<ol>`/`<li>`, `<pre>`, `<mark>`, and
/// `<span data-serena-pill="...">` with full HTML entity escaping/unescaping and strict XSS
/// protection (allowlisted URL schemes, escaped attributes, stripped `<script>`/`<style>`/`<head>`
/// elements).
public enum TextEditHTML {
  /// Extracts plain text from `edit` (optionally restricted to UTF-8 byte `range`).
  public static func plainText(_ edit: TextEdit, range: Range<Int>? = nil) -> String {
    guard let range else { return edit.text }
    return UTF8Boundary.slice(edit.text, range: range)
  }

  /// Serializes `edit` (or UTF-8 byte subrange `range`) to clean, XSS-safe HTML.
  public static func serialize(_ edit: TextEdit, range: Range<Int>? = nil) -> String {
    let total = edit.text.utf8.count
    let lo = UTF8Boundary.snapToScalar(in: edit.text, offset: range?.lowerBound ?? 0)
    let hi = UTF8Boundary.snapToScalar(in: edit.text, offset: max(range?.upperBound ?? total, lo))

    if lo == hi && edit.blocks.allSatisfy({ $0 == .paragraph }) {
      return ""
    }

    let paragraphs = collectParagraphs(in: edit, clipRange: lo..<hi)
    var out = ""
    out.reserveCapacity((hi - lo) * 2)

    var idx = 0
    while idx < paragraphs.count {
      let block = paragraphs[idx].block
      switch block {
      case .listItem(let ordered):
        idx = emitListBlock(
          edit: edit,
          paragraphs: paragraphs,
          startIndex: idx,
          ordered: ordered,
          into: &out
        )
      case .codeBlock(let language):
        idx = emitCodeBlock(
          edit: edit,
          paragraphs: paragraphs,
          startIndex: idx,
          language: language,
          into: &out
        )
      default:
        let tag = blockTagName(for: block)
        out.append("<\(tag)>")
        if paragraphs[idx].range.isEmpty && paragraphs.count > 1 {
          out.append("<br>")
        } else {
          emitInline(edit: edit, range: paragraphs[idx].range, into: &out)
        }
        out.append("</\(tag)>")
        idx += 1
      }
    }
    return out
  }

  /// Parses an HTML fragment into a `TextEdit` safely with no Foundation or regex dependencies.
  public static func parse(_ html: String) -> TextEdit {
    var parser = HTMLFragmentParser(html: html)
    return parser.parse()
  }

  private struct ParagraphSlice {
    var range: Range<Int>
    var block: BlockKind
  }

  private static func emitListBlock(
    edit: TextEdit,
    paragraphs: [ParagraphSlice],
    startIndex: Int,
    ordered: Bool,
    into out: inout String
  ) -> Int {
    let targetBlock: BlockKind = .listItem(ordered: ordered)
    let listTag = ordered ? "ol" : "ul"
    out.append("<\(listTag)>")
    var idx = startIndex
    while idx < paragraphs.count && paragraphs[idx].block == targetBlock {
      out.append("<li>")
      emitInline(edit: edit, range: paragraphs[idx].range, into: &out)
      out.append("</li>")
      idx += 1
    }
    out.append("</\(listTag)>")
    return idx
  }

  private static func emitCodeBlock(
    edit: TextEdit,
    paragraphs: [ParagraphSlice],
    startIndex: Int,
    language: String?,
    into out: inout String
  ) -> Int {
    let targetBlock: BlockKind = .codeBlock(language: language)
    out.append("<pre><code")
    if let language, !language.isEmpty {
      out.append(" class=\"language-")
      appendEscaped(language, to: &out)
      out.append("\"")
    }
    out.append(">")
    var idx = startIndex
    var first = true
    while idx < paragraphs.count && paragraphs[idx].block == targetBlock {
      if !first {
        out.append("\n")
      }
      first = false
      appendEscaped(UTF8Boundary.slice(edit.text, range: paragraphs[idx].range), to: &out)
      idx += 1
    }
    out.append("</code></pre>")
    return idx
  }

  private static func collectParagraphs(
    in edit: TextEdit,
    clipRange: Range<Int>
  ) -> [ParagraphSlice] {
    let bytes = Array(edit.text.utf8)
    var all: [(range: Range<Int>, nextStart: Int, index: Int)] = []
    var start = 0
    var lineIndex = 0
    var i = 0
    while i < bytes.count {
      if bytes[i] == 0x0D {
        let next = (i + 1 < bytes.count && bytes[i + 1] == 0x0A) ? i + 2 : i + 1
        all.append((range: start..<i, nextStart: next, index: lineIndex))
        start = next
        i = next
        lineIndex += 1
      } else if bytes[i] == 0x0A {
        all.append((range: start..<i, nextStart: i + 1, index: lineIndex))
        start = i + 1
        i += 1
        lineIndex += 1
      } else {
        i += 1
      }
    }
    all.append((range: start..<bytes.count, nextStart: bytes.count, index: lineIndex))

    var result: [ParagraphSlice] = []
    for item in all {
      let intersects =
        item.range.lowerBound <= clipRange.upperBound
        && item.nextStart >= clipRange.lowerBound
      guard intersects else { continue }
      let subLo = max(item.range.lowerBound, clipRange.lowerBound)
      let subHi = min(item.range.upperBound, clipRange.upperBound)
      let isExactRangeMatch =
        subLo < subHi
        || clipRange.isEmpty
        || (item.range.lowerBound >= clipRange.lowerBound
          && item.range.upperBound <= clipRange.upperBound)
      guard subLo <= subHi && isExactRangeMatch else { continue }
      let block = item.index < edit.blocks.count ? edit.blocks[item.index] : .paragraph
      result.append(ParagraphSlice(range: subLo..<subHi, block: block))
    }
    return result
  }

  private static func emitInline(edit: TextEdit, range: Range<Int>, into out: inout String) {
    guard !range.isEmpty else { return }
    let clipped = edit.marks.compactMap { mark -> InlineMark? in
      let lo = max(mark.range.lowerBound, range.lowerBound)
      let hi = min(mark.range.upperBound, range.upperBound)
      guard lo < hi else { return nil }
      if case .link(let url) = mark.kind, !isSafeURL(url) {
        return nil
      }
      return InlineMark(range: lo..<hi, kind: mark.kind)
    }

    let boundaries = uniqueSortedBoundaries(in: range, marks: clipped)
    var openStack: [InlineMarkKind] = []
    for idx in 0..<(boundaries.count - 1) {
      let lo = boundaries[idx]
      let hi = boundaries[idx + 1]
      guard lo < hi else { continue }

      let desired =
        clipped
        .filter { $0.range.lowerBound <= lo && $0.range.upperBound >= hi }
        .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
        .map(\.kind)

      var shared = 0
      while shared < openStack.count
        && shared < desired.count
        && openStack[shared] == desired[shared]
      {
        if openStack[shared].isAtomic {
          break
        }
        shared += 1
      }
      while openStack.count > shared {
        if let popped = openStack.popLast() {
          appendClosingTag(for: popped, to: &out)
        }
      }
      for nextIdx in shared..<desired.count {
        let kind = desired[nextIdx]
        appendOpeningTag(for: kind, to: &out)
        openStack.append(kind)
      }
      appendEscaped(UTF8Boundary.slice(edit.text, range: lo..<hi), to: &out)
    }
    while let popped = openStack.popLast() {
      appendClosingTag(for: popped, to: &out)
    }
  }

  private static func uniqueSortedBoundaries(
    in range: Range<Int>,
    marks: [InlineMark]
  ) -> [Int] {
    var points: [Int] = [range.lowerBound, range.upperBound]
    points.reserveCapacity(marks.count * 2 + 2)
    for mark in marks {
      points.append(mark.range.lowerBound)
      points.append(mark.range.upperBound)
    }
    points.sort()
    var unique: [Int] = []
    unique.reserveCapacity(points.count)
    for pos in points where unique.last != pos {
      unique.append(pos)
    }
    return unique
  }

  private static func blockTagName(for block: BlockKind) -> String {
    switch block {
    case .paragraph:
      return "p"
    case .heading(let level):
      return "h\(min(max(level, 1), 6))"
    case .quote:
      return "blockquote"
    case .listItem:
      return "li"
    case .codeBlock:
      return "pre"
    }
  }

  private static func appendOpeningTag(for kind: InlineMarkKind, to out: inout String) {
    switch kind {
    case .bold:
      out.append("<b>")
    case .italic:
      out.append("<i>")
    case .code:
      out.append("<code>")
    case .underline:
      out.append("<u>")
    case .strikethrough:
      out.append("<s>")
    case .link(let url):
      out.append("<a href=\"")
      appendEscaped(url, to: &out)
      out.append("\">")
    case .highlight(let color):
      out.append("<mark data-serena-highlight=\"")
      appendEscaped(encodeHighlightColor(color), to: &out)
      out.append("\">")
    case .pill(let id, _):
      out.append("<span data-serena-pill=\"")
      appendEscaped(id, to: &out)
      out.append("\">")
    }
  }

  private static func appendClosingTag(for kind: InlineMarkKind, to out: inout String) {
    switch kind {
    case .bold:
      out.append("</b>")
    case .italic:
      out.append("</i>")
    case .code:
      out.append("</code>")
    case .underline:
      out.append("</u>")
    case .strikethrough:
      out.append("</s>")
    case .link:
      out.append("</a>")
    case .highlight:
      out.append("</mark>")
    case .pill:
      out.append("</span>")
    }
  }
}

extension TextEdit {
  /// Serializes this document (or optional UTF-8 byte subrange) to clean, XSS-safe HTML.
  public func toHTML(range: Range<Int>? = nil) -> String {
    TextEditHTML.serialize(self, range: range)
  }

  /// Extracts plain text from this document (or optional UTF-8 byte subrange).
  public func toPlainText(range: Range<Int>? = nil) -> String {
    TextEditHTML.plainText(self, range: range)
  }

  /// Imports an HTML fragment safely into a new `TextEdit`.
  public static func fromHTML(_ html: String) -> TextEdit {
    TextEditHTML.parse(html)
  }
}
