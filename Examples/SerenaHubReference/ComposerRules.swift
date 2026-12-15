import Serena

extension TextEdit {
  var activeBlock: EditableBlockPresentation? {
    EditableBlockPresentation.paragraphs(for: self).first {
      $0.range.lowerBound <= selection.head && selection.head <= $0.range.upperBound
    }
  }

  private func slice(_ bytes: Range<Int>) -> Substring {
    let start = text.utf8.index(text.startIndex, offsetBy: bytes.lowerBound)
    let end = text.utf8.index(start, offsetBy: bytes.count)
    return text[start..<end]
  }

  var mentionQuery: Substring? {
    guard !isComposing, selections.count == 1, selection.isCollapsed, text.contains("@"),
      !marks.contains(where: { $0.kind.isPill && $0.range.upperBound == selection.head }),
      let block = activeBlock, block.style.codeBlockLanguage == nil
    else { return nil }
    let prefix = slice(block.range.lowerBound..<selection.head)
    return Self.handle(in: prefix)
  }

  private static func handle(in prefix: Substring) -> Substring? {
    guard let start = prefix.lastIndex(of: "@"),
      prefix[..<start].last?.isWhitespace != false,
      prefix[start...].dropFirst().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
    else { return nil }
    return prefix[start...]
  }

  func mention(_ handle: String, replacing count: Int) -> TextEdit {
    var next = self
    next.setSelection(.range((selection.head - count)..<selection.head))
    next.insertPill(id: handle, label: handle)
    next.apply(.insertText(" "))
    return next
  }

  func applyingRule(for inserted: String) -> TextEdit? {
    guard let block = activeBlock, block.style.codeBlockLanguage == nil else { return nil }
    let range = block.range.lowerBound..<selection.head
    let prefix = String(slice(range)) + inserted
    if let result = applyingBlockRule(
      prefix, range: range, style: block.style, insertedBytes: inserted.utf8.count
    ) {
      return result
    }
    if prefix.last == " ", let handle = Self.handle(in: prefix.dropLast()),
      handle.count > 1, handle.utf8.count + 1 >= inserted.utf8.count
    {
      return mention(String(handle), replacing: handle.utf8.count + 1 - inserted.utf8.count)
    }
    guard prefix.hasSuffix("**"), let end = prefix.dropLast(2).lastIndex(of: "*"),
      prefix[..<end].last == "*"
    else { return nil }
    let content = prefix[prefix.index(after: end)...].dropLast(2)
    guard !content.isEmpty, !content.contains(where: \.isNewline),
      content.utf8.count + 4 >= inserted.utf8.count
    else { return nil }
    let start = selection.head + inserted.utf8.count - content.utf8.count - 4
    guard !marks.contains(where: { $0.range.overlaps(start..<selection.head) }) else {
      return nil
    }
    var next = self
    next.setSelection(.range(start..<selection.head))
    next.apply(.insertText(String(content)))
    next.setSelection(.range(start..<(start + content.utf8.count)))
    next.apply(.toggleMark(.bold))
    next.setCaret(start + content.utf8.count)
    return next
  }

  private func applyingBlockRule(
    _ prefix: String, range: Range<Int>, style: BlockStyle, insertedBytes: Int
  ) -> TextEdit? {
    var rest = prefix[...]
    var result = style
    while rest.hasPrefix("> "), result.quoteDepth < 5 {
      result.quoteDepth += 1
      rest = rest.dropFirst(2)
    }
    if rest.hasPrefix("- ") {
      result.listStyle = .init(.bullet, level: style.listStyle?.level ?? 0)
      rest = rest.dropFirst(2)
    }
    if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") {
      result.listStyle = .init(
        .task(checked: rest.hasPrefix("[x] ")), level: result.listStyle?.level ?? 0)
      rest = rest.dropFirst(4)
    }
    if rest.hasPrefix("```"), let end = rest.firstIndex(where: \.isWhitespace) {
      let language = rest[..<end].dropFirst(3)
      if language.count <= 16,
        language.allSatisfy({ $0.isLetter || $0.isNumber || "+#-".contains($0) })
      {
        result.codeBlockLanguage = String(language)
        rest = rest[rest.index(after: end)...]
      }
    }
    // Only convert a delimiter completed by this edit. Leave pasted prefixes literal.
    guard rest.utf8.count < insertedBytes, !rest.contains(where: \.isNewline) else {
      return nil
    }
    var next = self
    next.setSelection(.range(range))
    next.apply(.insertText(String(rest)))
    next.apply(.setBlockStyle(result))
    return next
  }

  /// Preserve structure when the feed accepts a plain Markdown message.
  func markdownLines() -> [String] {
    EditableBlockPresentation.paragraphs(for: self).map { block in
      let style = block.style
      let quote = String(repeating: "> ", count: Int(style.quoteDepth))
      var prefix = quote
      if let list = style.listStyle {
        prefix += String(repeating: "  ", count: Int(list.level))
        switch list.kind {
        case .task(let checked): prefix += checked ? "- [x] " : "- [ ] "
        case .bullet: prefix += "- "
        case .ordered(let n): prefix += "\(n). "
        }
      }
      if let language = style.codeBlockLanguage {
        return "\(prefix)```\(language)\n\(quote)\(slice(block.range))\n\(quote)```"
      }
      var start = block.range.lowerBound
      for mark in marks where mark.kind == .bold && mark.range.overlaps(block.range) {
        let range = mark.range.clamped(to: block.range)
        prefix += "\(slice(start..<range.lowerBound))**\(slice(range))**"
        start = range.upperBound
      }
      return prefix + slice(start..<block.range.upperBound)
    }
  }
}
