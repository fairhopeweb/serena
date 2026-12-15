/// Index code and destination terminators once. A partial input with many unmatched openers
/// must never rescan the same suffix. Scalar indexing also makes flanking tests constant time.
struct InlineScanner {
  private let input: [Unicode.Scalar]
  private let schemes: Set<String>
  private let foldSoftBreaks: Bool
  private var closingParen: [Int: Int] = [:]
  private var closingTicks: [Int: Int] = [:]
  private var tokens: [InlineToken] = []
  private var brackets: [Int] = []
  private var plain = ""
  private var cursor = 0

  init(_ source: String, schemes: Set<String>, foldSoftBreaks: Bool = false) {
    input = Array(source.unicodeScalars)
    self.schemes = schemes
    self.foldSoftBreaks = foldSoftBreaks
    indexTerminators()
  }

  private mutating func indexTerminators() {
    var parens: [Int] = []
    var ticks: [Int: [Int]] = [:]
    var escaped = false
    for i in input.indices {
      let scalar = input[i]
      if scalar == "\n" || scalar == "\r" {
        parens.removeAll(keepingCapacity: true)
      } else if scalar == "`" {
        if i == 0 || input[i - 1] != "`" {
          let count = runLength(at: i)
          for opening in ticks[count] ?? [] { closingTicks[opening] = i }
          ticks[count] = [i]
          if escaped && count > 1 { ticks[count - 1, default: []].append(i + 1) }
        }
      } else if !escaped {
        if scalar == "(" { parens.append(i) }
        if scalar == ")", let start = parens.popLast() { closingParen[start] = i }
      }
      escaped = !escaped && scalar == "\\"
    }
  }

  mutating func parse() -> [MarkdownInline] {
    while cursor < input.count {
      let c = input[cursor]
      switch c {
      case "\\" where cursor + 1 < input.count:
        let next = input[cursor + 1]
        if next == "\n" || next == "\r" {
          cursor += 1
          consumeBreak(escaped: true)
        } else if Delimiter.isASCIIPunctuation(next) {
          plain.unicodeScalars.append(next)
          cursor += 2
        } else {
          plain.append("\\")
          cursor += 1
        }
      case "\n", "\r":
        consumeBreak(escaped: false)
      case "`":
        consumeCode()
      case "*", "_", "~":
        let count = runLength(at: cursor)
        flush()
        tokens.append(.marks(Delimiter(input, start: cursor, count: count)))
        cursor += count
      case "[":
        flush()
        brackets.append(tokens.count)
        tokens.append(.atom(.text("[")))
        cursor += 1
      case "]":
        consumeLink()
      default:
        plain.unicodeScalars.append(c)
        cursor += 1
      }
    }
    flush()
    return DelimiterStack.resolve(tokens[...])
  }

  private mutating func flush() {
    guard !plain.isEmpty else { return }
    tokens.append(.atom(.text(plain)))
    plain = ""
  }

  private mutating func consumeBreak(escaped: Bool) {
    if input[cursor] == "\r", cursor + 1 < input.count, input[cursor + 1] == "\n" { cursor += 1 }
    cursor += 1
    var spaces = 0
    if !escaped {
      while plain.utf8.last == 32 {
        plain.unicodeScalars.removeLast()
        spaces += 1
      }
    }
    if escaped || spaces >= 2 {
      flush()
      tokens.append(.atom(.hardBreak))
    } else {
      plain.append(foldSoftBreaks ? " " : "\n")
    }
  }

  private mutating func consumeCode() {
    let count = runLength(at: cursor)
    guard let end = closingTicks[cursor] else {
      plain.append(String(repeating: "`", count: count))
      cursor += count
      return
    }
    flush()
    var code = ""
    for i in (cursor + count)..<end {
      if input[i] == "\r" || input[i] == "\n" {
        if input[i] != "\n" || input[i - 1] != "\r" { code.append(" ") }
      } else {
        code.unicodeScalars.append(input[i])
      }
    }
    if code.utf8.first == 32, code.utf8.last == 32, code.utf8.contains(where: { $0 != 32 }) {
      code.unicodeScalars.removeFirst()
      code.unicodeScalars.removeLast()
    }
    tokens.append(.atom(.code(code)))
    cursor = end + count
  }

  private mutating func consumeLink() {
    cursor += 1
    guard let opening = brackets.popLast(), let end = closingParen[cursor] else {
      plain.append("]")
      return
    }
    flush()
    // A label can contain balanced brackets and emphasis, but cannot contain another link.
    brackets.removeAll(keepingCapacity: true)
    let label = DelimiterStack.resolve(tokens[(opening + 1)...])
    tokens.removeSubrange(opening...)
    var destination = ""
    cursor += 1
    while cursor < end {
      if input[cursor] == "\\", cursor + 1 < end, Delimiter.isASCIIPunctuation(input[cursor + 1]) {
        cursor += 1
      }
      destination.unicodeScalars.append(input[cursor])
      cursor += 1
    }
    cursor += 1
    if let url = MarkdownParser.sanitizeURL(destination, allowedSchemes: schemes) {
      tokens.append(.atom(.link(label: label.isEmpty ? [.text(url)] : label, url: url)))
    } else {
      for node in label { tokens.append(.atom(node)) }
    }
  }

  private func runLength(at start: Int) -> Int {
    var end = start + 1
    while end < input.count && input[end] == input[start] { end += 1 }
    return end - start
  }
}
