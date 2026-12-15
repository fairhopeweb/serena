enum InlineToken {
  case atom(MarkdownInline)
  case marks(Delimiter)
}

/// CommonMark left/right flanking and intraword underscore rules.
struct Delimiter {
  let marker: Unicode.Scalar
  let count: Int
  let canOpen: Bool
  let canClose: Bool

  init(_ input: [Unicode.Scalar], start: Int, count: Int) {
    let marker = input[start]
    self.marker = marker
    self.count = count
    let before: Unicode.Scalar = start == 0 ? " " : input[start - 1]
    let after: Unicode.Scalar = start + count == input.count ? " " : input[start + count]
    let beforeSpace = before.properties.isWhitespace
    let afterSpace = after.properties.isWhitespace
    let beforePunctuation = Self.isPunctuation(before)
    let afterPunctuation = Self.isPunctuation(after)
    let left = !afterSpace && (!afterPunctuation || beforeSpace || beforePunctuation)
    let right = !beforeSpace && (!beforePunctuation || afterSpace || afterPunctuation)
    let valid = marker != "~" || count <= 2
    canOpen = valid && left && (marker != "_" || !right || beforePunctuation)
    canClose = valid && right && (marker != "_" || !left || afterPunctuation)
  }

  // An opener's compatibility depends only on these fourteen classes. An unmatched
  // underscore can never hide a matching asterisk, even after a long literal prefix.
  var group: Int {
    if marker == "~" { return count == 1 ? 12 : 13 }
    let base = marker == "*" ? 0 : 6
    return base + (canClose ? 3 : 0) + count % 3
  }

  func matches(_ closer: Self) -> Bool {
    guard marker == closer.marker else { return false }
    if marker == "~" { return count == closer.count }
    // A run which can both open and close obeys CommonMark's multiple-of-three rule.
    if (canClose || closer.canOpen) && (count + closer.count).isMultiple(of: 3) {
      return count.isMultiple(of: 3) && closer.count.isMultiple(of: 3)
    }
    return true
  }

  func literal(_ length: Int) -> MarkdownInline {
    .text(String(repeating: String(marker), count: length))
  }

  static func isASCIIPunctuation(_ c: Unicode.Scalar) -> Bool {
    switch c.value {
    case 33...47, 58...64, 91...96, 123...126: true
    default: false
    }
  }

  private static func isPunctuation(_ c: Unicode.Scalar) -> Bool {
    switch c.properties.generalCategory {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
      .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol,
      .modifierSymbol, .otherSymbol:
      true
    default: false
    }
  }
}

/// Delimiters point at literal runs until matched. A successful close consumes the suffix
/// exactly once. Limit both failed opener searches and the depth of the resulting value tree.
struct DelimiterStack {
  private struct Opener {
    var mark: Delimiter
    var remaining: Int
    var position: Int
  }

  private var output: [(inline: MarkdownInline, depth: Int)] = []
  private static let limit = 32
  private var openers = Array(repeating: [Opener](), count: 14)

  static func resolve(_ tokens: ArraySlice<InlineToken>) -> [MarkdownInline] {
    var stack = Self()
    for token in tokens {
      switch token {
      case .atom(let node): stack.output.append((node, 0))
      case .marks(let mark): stack.consume(mark)
      }
    }
    return stack.collect(from: 0)
  }

  private func nearest(_ mark: Delimiter) -> Opener? {
    var best: Opener?
    for group in openers {
      if let candidate = group.last, candidate.position > (best?.position ?? -1),
        candidate.mark.matches(mark)
      {
        best = candidate
      }
    }
    return best
  }

  private mutating func push(_ mark: Delimiter, remaining: Int) {
    let slot = mark.group
    // Matching an older opener of this class would require nesting beyond the depth limit.
    if openers[slot].count == Self.limit { openers[slot].removeFirst() }
    openers[slot].append(Opener(mark: mark, remaining: remaining, position: output.count))
  }

  private mutating func consume(_ mark: Delimiter) {
    var remaining = mark.count
    while mark.canClose, remaining > 0, let opener = nearest(mark) {
      let position = opener.position
      let depth = output[(position + 1)...].lazy.map(\.depth).max() ?? 0
      if depth >= Self.limit {
        // No earlier opener can enclose this subtree either.
        for i in openers.indices { openers[i].removeAll(keepingCapacity: true) }
        break
      }
      // Unmatched delimiters inside the captured suffix are now literal text.
      for i in openers.indices {
        while let last = openers[i].last, last.position >= position {
          openers[i].removeLast()
        }
      }
      let nodes = collect(from: position + 1)
      output.removeSubrange(position...)
      let used = min(2, opener.remaining, remaining)
      remaining -= used
      if opener.remaining > used {
        push(opener.mark, remaining: opener.remaining - used)
        output.append((mark.literal(opener.remaining - used), 0))
      }
      let node: MarkdownInline
      if mark.marker == "~" {
        node = .strikethrough(nodes)
      } else {
        node = used == 2 ? .bold(nodes) : .italic(nodes)
      }
      output.append((node, depth + 1))
    }
    if remaining > 0 {
      if mark.canOpen { push(mark, remaining: remaining) }
      output.append((mark.literal(remaining), 0))
    }
  }

  private func collect(from start: Int) -> [MarkdownInline] {
    var result: [MarkdownInline] = []
    var plain = ""
    for (node, _) in output[start...] {
      if case .text(let text) = node {
        plain.append(text)
      } else {
        if !plain.isEmpty {
          result.append(.text(plain))
          plain = ""
        }
        result.append(node)
      }
    }
    if !plain.isEmpty { result.append(.text(plain)) }
    return result
  }
}
