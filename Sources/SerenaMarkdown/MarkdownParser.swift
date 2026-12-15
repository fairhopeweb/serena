internal import SerenaCore

/// Inline content preserves formatting inside emphasis and link labels. Code is always literal.
public enum MarkdownInline: Sendable, Hashable {
  case text(String)
  case bold([MarkdownInline])
  case italic([MarkdownInline])
  case strikethrough([MarkdownInline])
  case code(String)
  case link(label: [MarkdownInline], url: String)
  case hardBreak
}

public enum MarkdownTableAlignment: Sendable, Hashable {
  case leading
  case center
  case trailing
}

/// Quotes and list items contain ordinary blocks, including other quotes and list items.
public enum MarkdownBlock: Sendable, Hashable {
  case heading(level: Int, inlines: [MarkdownInline])
  case paragraph(inlines: [MarkdownInline])
  case codeBlock(language: String?, code: String)
  case blockquote(blocks: [MarkdownBlock])
  /// An absent index denotes a bullet. An absent checked state denotes a non-task item.
  case listItem(index: Int? = nil, checked: Bool? = nil, blocks: [MarkdownBlock])
  case table(
    header: [[MarkdownInline]], alignments: [MarkdownTableAlignment], rows: [[[MarkdownInline]]]
  )
  case divider
}

/// Streaming-safe, linear-time Markdown parser. An unfinished fence previews its contents.
/// The parser limits block nesting and each emphasis stack (including a link label's) to
/// 32 levels. Pipe tables accept up to 128 columns, 16,384 cells and 1,024 inferred empty
/// cells. Further rows resume ordinary block parsing.
public enum MarkdownParser {
  /// Registered schemes extend the default URL policy. File access requires app-side scoping.
  public static func parse(_ source: String, allowedSchemes: Set<String> = []) -> [MarkdownBlock] {
    parseBlocks(splitLines(source), depth: 0, schemes: allowedSchemes)
  }

  /// Parses an inline fragment, keeping literal newlines. Block parsing folds soft breaks.
  public static func parseInlines(
    _ text: String, allowedSchemes: Set<String> = []
  ) -> [MarkdownInline] {
    var scanner = InlineScanner(text, schemes: allowedSchemes)
    return scanner.parse()
  }

  package static func sanitizeURL(
    _ raw: String, allowedSchemes: Set<String> = []
  ) -> String? {
    SerenaURLSanitizer.sanitize(raw, allowedSchemes: allowedSchemes)
  }

  private static func parseBlocks(
    _ lines: [String], depth: Int, schemes: Set<String>
  ) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    func flush() {
      guard !paragraph.isEmpty else { return }
      let joined = paragraph.joined(separator: "\n").trimmingASCIIWhitespace()
      var scanner = InlineScanner(joined, schemes: schemes, foldSoftBreaks: true)
      blocks.append(.paragraph(inlines: scanner.parse()))
      paragraph.removeAll(keepingCapacity: true)
    }

    var i = 0
    while i < lines.count {
      let line = lines[i]
      let trimmed = line.trimmingASCIIWhitespace()
      i += 1
      if trimmed.isEmpty {
        flush()
      } else if let fence = parseOpeningFence(line) {
        flush()
        let start = i
        while i < lines.count && !isClosingFence(lines[i], char: fence.char, minCount: fence.count)
        {
          i += 1
        }
        let code = lines[start..<i].joined(separator: "\n")
        blocks.append(.codeBlock(language: fence.language, code: code))
        if i < lines.count { i += 1 }
      } else if depth < 32, let first = parseBlockquoteLine(line) {
        flush()
        var body = ContainerLines()
        body.append(first)
        while i < lines.count {
          if let next = parseBlockquoteLine(lines[i]) {
            body.append(next)
          } else if !body.continueParagraph(lines[i]) {
            break
          }
          i += 1
        }
        let children = parseBlocks(body.lines, depth: depth + 1, schemes: schemes)
        blocks.append(.blockquote(blocks: children))
      } else if let (level, title) = parseHeading(trimmed) {
        flush()
        blocks.append(.heading(level: level, inlines: parseInlines(title, allowedSchemes: schemes)))
      } else if isHorizontalRule(trimmed) {
        flush()
        blocks.append(.divider)
      } else if depth < 32, let item = ListMarker(line) {
        flush()
        let body = item.consume(lines, cursor: &i)
        let children = parseBlocks(body, depth: depth + 1, schemes: schemes)
        blocks.append(.listItem(index: item.index, checked: item.checked, blocks: children))
      } else if let table = parseTable(trimmed, lines: lines, cursor: &i, schemes: schemes) {
        flush()
        blocks.append(table)
      } else {
        paragraph.append(
          String(decoding: line.utf8.drop(while: { $0 == 32 || $0 == 9 }), as: UTF8.self)
        )
      }
    }
    flush()
    return blocks
  }

  private static func parseTable(
    _ header: String, lines: [String], cursor: inout Int, schemes: Set<String>
  ) -> MarkdownBlock? {
    guard cursor < lines.count, let labels = splitCells(header), labels.count <= 128,
      let separators = splitCells(lines[cursor]), labels.count == separators.count
    else { return nil }
    let alignments = separators.compactMap(columnAlignment)
    guard labels.count == alignments.count else { return nil }
    cursor += 1
    func parseCell(_ text: String) -> [MarkdownInline] {
      parseInlines(text, allowedSchemes: schemes)
    }
    var rows: [[[MarkdownInline]]] = []
    var remainingCells = 16_384 - labels.count
    var remainingPadding = 1_024
    while cursor < lines.count, remainingCells >= labels.count {
      let line = lines[cursor]
      let trimmed = line.trimmingASCIIWhitespace()
      guard !trimmed.isEmpty, !isHorizontalRule(trimmed), parseBlockquoteLine(line) == nil,
        ListMarker(line) == nil, parseHeading(trimmed) == nil, parseOpeningFence(line) == nil
      else { break }
      let cells = splitCells(trimmed) ?? [trimmed]
      // A short input line can imply many empty views. Stop before consuming that line.
      let missing = max(0, labels.count - cells.count)
      guard missing <= remainingPadding else { break }
      remainingPadding -= missing
      remainingCells -= labels.count
      var row = cells.prefix(labels.count).map(parseCell)
      while row.count < labels.count { row.append([]) }
      rows.append(row)
      cursor += 1
    }
    return .table(header: labels.map(parseCell), alignments: alignments, rows: rows)
  }
}
