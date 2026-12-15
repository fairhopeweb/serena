internal import SerenaCore

extension MarkdownParser {
  // MARK: - Block Scanning Helpers

  internal static func splitLines(_ source: String) -> [String] {
    var lines: [String] = []
    let bytes = Array(source.utf8)
    var lineStart = 0
    var idx = 0
    while idx < bytes.count {
      if bytes[idx] == 0x0A {
        let lineEnd = (idx > lineStart && bytes[idx - 1] == 0x0D) ? (idx - 1) : idx
        lines.append(String(decoding: bytes[lineStart..<lineEnd], as: UTF8.self))
        lineStart = idx + 1
      } else if bytes[idx] == 0x0D {
        lines.append(String(decoding: bytes[lineStart..<idx], as: UTF8.self))
        if idx + 1 < bytes.count && bytes[idx + 1] == 0x0A {
          idx += 1
        }
        lineStart = idx + 1
      }
      idx += 1
    }
    if lineStart <= bytes.count {
      lines.append(String(decoding: bytes[lineStart..<bytes.count], as: UTF8.self))
    }
    return lines
  }

  internal static func parseOpeningFence(
    _ line: String
  ) -> (char: UInt8, count: Int, language: String?)? {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    guard idx < bytes.count && (bytes[idx] == 0x60 || bytes[idx] == 0x7E) else {
      return nil
    }
    let ch = bytes[idx]
    var end = idx
    while end < bytes.count && bytes[end] == ch { end += 1 }
    let count = end - idx
    guard count >= 3 else { return nil }
    let info = String(decoding: bytes[end..<bytes.count], as: UTF8.self).trimmingASCIIWhitespace()
    if ch == 0x60 && info.contains("`") {
      return nil
    }
    return (ch, count, info.isEmpty ? nil : info)
  }

  internal static func isClosingFence(_ line: String, char: UInt8, minCount: Int) -> Bool {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    var end = idx
    while end < bytes.count && bytes[end] == char { end += 1 }
    guard end - idx >= minCount else { return false }
    while end < bytes.count {
      if bytes[end] != 0x20 && bytes[end] != 0x09 { return false }
      end += 1
    }
    return true
  }

  internal static func parseHeading(_ trimmed: String) -> (Int, String)? {
    let bytes = Array(trimmed.utf8)
    var level = 0
    while level < bytes.count && level < 6 && bytes[level] == 0x23 { level += 1 }
    guard level > 0 else { return nil }
    if level < bytes.count && bytes[level] != 0x20 && bytes[level] != 0x09 {
      return nil
    }
    var contentEnd = bytes.count
    while contentEnd > level && (bytes[contentEnd - 1] == 0x20 || bytes[contentEnd - 1] == 0x09) {
      contentEnd -= 1
    }
    var trailHash = contentEnd
    while trailHash > level && bytes[trailHash - 1] == 0x23 { trailHash -= 1 }
    if trailHash < contentEnd && trailHash > level && bytes[trailHash - 1] == 0x20 {
      contentEnd = trailHash
    }
    let body = String(decoding: bytes[level..<contentEnd], as: UTF8.self).trimmingASCIIWhitespace()
    return (level, body)
  }

  internal static func isHorizontalRule(_ trimmed: String) -> Bool {
    let bytes = Array(trimmed.utf8)
    guard bytes.count >= 3 else { return false }
    let first = bytes[0]
    guard first == 0x2D || first == 0x2A || first == 0x5F else { return false }
    var count = 0
    for b in bytes {
      if b == first {
        count += 1
      } else if b != 0x20 && b != 0x09 {
        return false
      }
    }
    return count >= 3
  }

  internal static func parseBlockquoteLine(_ line: String) -> String? {
    let bytes = Array(line.utf8)
    var idx = 0
    while idx < bytes.count && idx < 3 && bytes[idx] == 0x20 { idx += 1 }
    guard idx < bytes.count && bytes[idx] == 0x3E else { return nil }
    idx += 1
    if idx < bytes.count && bytes[idx] == 0x20 { idx += 1 }
    return String(decoding: bytes[idx...], as: UTF8.self)
  }

  static func splitCells(_ source: String) -> [String]? {
    guard source.utf8.contains(124) else { return nil }
    let bytes = Array(source.trimmingASCIIWhitespace().utf8)
    var cells: [String] = []
    var cell: [UInt8] = []
    var i = 0
    while i < bytes.count {
      let byte = bytes[i]
      if byte == 92, i + 1 < bytes.count, bytes[i + 1] == 124 || bytes[i + 1] == 92 {
        // GFM unescapes a pipe even inside an inline code span.
        i += 1
        if bytes[i] == 92 { cell.append(92) }
        cell.append(bytes[i])
      } else if byte == 124 {
        if i > 0 { cells.append(String(decoding: cell, as: UTF8.self).trimmingASCIIWhitespace()) }
        cell.removeAll(keepingCapacity: true)
      } else {
        cell.append(byte)
      }
      i += 1
    }
    guard !cells.isEmpty || bytes.first == 124 else { return nil }
    if !cell.isEmpty {
      cells.append(String(decoding: cell, as: UTF8.self).trimmingASCIIWhitespace())
    }
    return cells.isEmpty ? nil : cells
  }

  static func columnAlignment(_ text: String) -> MarkdownTableAlignment? {
    let leading = text.hasPrefix(":")
    let trailing = text.hasSuffix(":")
    let middle = text.utf8.dropFirst(leading ? 1 : 0).dropLast(trailing ? 1 : 0)
    guard !middle.isEmpty, middle.allSatisfy({ $0 == 45 }) else { return nil }
    return trailing ? (leading ? .center : .trailing) : .leading
  }

  /// Unmarked lines may continue an open paragraph, including after a hard break.
  /// A fence, heading or blank line ends that permission.
  struct ContainerLines {
    var lines: [String] = []
    private var fence: (char: UInt8, count: Int)?
    private var acceptsContinuation = false

    mutating func append(_ line: String) {
      lines.append(line)
      let trimmed = line.trimmingASCIIWhitespace()
      if let fence {
        if isClosingFence(line, char: fence.char, minCount: fence.count) { self.fence = nil }
      } else if let opening = parseOpeningFence(line) {
        fence = (opening.char, opening.count)
        acceptsContinuation = false
      } else {
        acceptsContinuation =
          !trimmed.isEmpty && parseHeading(trimmed) == nil && !isHorizontalRule(trimmed)
      }
    }

    mutating func continueParagraph(_ line: String) -> Bool {
      guard acceptsContinuation else { return false }
      let trimmed = line.trimmingASCIIWhitespace()
      guard !trimmed.isEmpty, !isHorizontalRule(trimmed), parseHeading(trimmed) == nil,
        parseBlockquoteLine(line) == nil, parseOpeningFence(line) == nil, ListMarker(line) == nil
      else { return false }
      lines.append(line)
      return true
    }
  }

  struct ListMarker {
    let index: Int?
    let checked: Bool?
    let indent: Int
    let body: String

    init?(_ line: String) {
      let bytes = Array(line.utf8)
      let start = bytes.prefix(while: { $0 == 32 }).count
      guard start < 4, start < bytes.count else { return nil }
      var i = start
      if bytes[i] == 45 || bytes[i] == 43 || bytes[i] == 42 {
        index = nil
      } else {
        while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
        guard (1...9).contains(i - start), i < bytes.count, bytes[i] == 46 || bytes[i] == 41
        else { return nil }
        index = Int(String(decoding: bytes[start..<i], as: UTF8.self))
      }
      i += 1
      guard i == bytes.count || bytes[i] == 32 || bytes[i] == 9 else { return nil }
      let markerEnd = i
      while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
      let column = bytes[markerEnd..<i].reduce(markerEnd, Self.advance)
      indent = max(markerEnd + 1, column)
      if i + 2 < bytes.count, bytes[i] == 91, bytes[i + 2] == 93,
        bytes[i + 1] == 32 || bytes[i + 1] == 88 || bytes[i + 1] == 120,
        i + 3 == bytes.count || bytes[i + 3] == 32 || bytes[i + 3] == 9
      {
        checked = bytes[i + 1] != 32
        i = min(i + 4, bytes.count)
      } else {
        checked = nil
      }
      body = String(decoding: bytes[i...], as: UTF8.self)
    }

    private static func advance(_ column: Int, _ byte: UInt8) -> Int {
      byte == 9 ? column + (4 - column % 4) : column + 1
    }

    func consume(_ lines: [String], cursor: inout Int) -> [String] {
      var result = ContainerLines()
      result.append(body)
      while cursor < lines.count {
        let line = lines[cursor]
        let prefix = line.utf8.prefix(while: { $0 == 32 || $0 == 9 })
        let spaces = prefix.reduce(0, Self.advance)
        if spaces >= indent {
          // Removing only part of a tab leaves its remaining columns to nested containers.
          let rest = String(decoding: line.utf8.dropFirst(prefix.count), as: UTF8.self)
          result.append(String(repeating: " ", count: spaces - indent) + rest)
        } else if prefix.count == line.utf8.count {
          result.append("")
        } else if !result.continueParagraph(line) {
          break
        }
        cursor += 1
      }
      return result.lines
    }
  }
}
