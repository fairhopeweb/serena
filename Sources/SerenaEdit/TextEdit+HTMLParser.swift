import SerenaCore

/// Streaming, zero-Foundation, XSS-safe HTML fragment parser producing a `TextEdit`.
internal struct HTMLFragmentParser {
  internal static let maxNestingDepth = 256

  internal struct ActiveMark {
    var kind: InlineMarkKind
    var start: Int
  }

  internal struct TagFrame {
    var tag: String
    var addedMarkCount: Int
    var pillID: String?
    var pillStart: Int?
    var isBlock: Bool
  }

  internal let bytes: [UInt8]
  internal var cursor = 0

  internal var text = ""
  internal var marks: [InlineMark] = []
  internal var blocks: [BlockKind] = [.paragraph]

  internal var stack: [TagFrame] = []
  internal var activeMarks: [ActiveMark] = []
  internal var listStack: [Bool] = []
  internal var inPreDepth = 0
  internal var inQuoteDepth = 0

  internal var lineHasBlock = false
  internal var lineOpenedByBlock = false
  internal var lineHasContent = false
  internal var sawBreakInBlock = false
  internal var pendingEmptyBlockBR = false

  internal init(html: String) {
    self.bytes = Array(html.utf8)
  }

  internal mutating func parse() -> TextEdit {
    while cursor < bytes.count {
      if bytes[cursor] == 0x3C {
        parseTagOrComment()
      } else {
        parseTextRun()
      }
    }
    flushAllRemainingMarks()
    return TextEdit(text: text, marks: marks, blocks: blocks)
  }

  internal mutating func handleOpeningTag(
    name: String,
    attrs: ArraySlice<UInt8>,
    selfClosing: Bool
  ) {
    if name == "br" {
      handleBreakTag()
      return
    }
    guard !selfClosing, stack.count < Self.maxNestingDepth else { return }

    if let blockKind = blockKindForOpeningTag(name: name) {
      if name == "blockquote" {
        inQuoteDepth += 1
      } else if name == "pre" {
        inPreDepth += 1
      }
      startParagraph(block: blockKind)
      pushFrame(name: name, isBlock: true)
      return
    }

    if name == "ul" || name == "ol" {
      listStack.append(name == "ol")
      pushFrame(name: name, isBlock: true)
      return
    }

    if name == "code", inPreDepth > 0 {
      applyCodeBlockLanguage(from: attrs)
      pushFrame(name: name, isBlock: false)
      return
    }

    if name == "span", let pillID = extractAttribute(attrs, named: "data-serena-pill") {
      stack.append(
        TagFrame(
          tag: name,
          addedMarkCount: 0,
          pillID: pillID,
          pillStart: text.utf8.count,
          isBlock: false
        )
      )
      return
    }

    let mark = inlineMarkForTag(name: name, attrs: attrs)
    var added = 0
    if let mark, inPreDepth == 0 {
      activeMarks.append(ActiveMark(kind: mark, start: text.utf8.count))
      added = 1
    }
    stack.append(
      TagFrame(tag: name, addedMarkCount: added, pillID: nil, pillStart: nil, isBlock: false)
    )
  }

  internal mutating func handleClosingTag(_ name: String) {
    guard let matchIdx = stack.lastIndex(where: { $0.tag == name }) else { return }
    while stack.count > matchIdx {
      let frame = stack.removeLast()
      closeFrame(frame)
    }
  }

  internal mutating func handleBreakTag() {
    if lineOpenedByBlock && !lineHasContent && !sawBreakInBlock && !pendingEmptyBlockBR {
      pendingEmptyBlockBR = true
      sawBreakInBlock = true
      return
    }
    if pendingEmptyBlockBR {
      pendingEmptyBlockBR = false
      appendNewline(block: blocks.last ?? currentDefaultBlock())
    }
    appendNewline(block: blocks.last ?? currentDefaultBlock())
    sawBreakInBlock = true
  }

  internal mutating func appendNewline(block: BlockKind) {
    let pos = text.utf8.count
    if inPreDepth == 0 {
      for idx in activeMarks.indices where activeMarks[idx].start < pos {
        marks.append(InlineMark(range: activeMarks[idx].start..<pos, kind: activeMarks[idx].kind))
      }
    }
    text.append("\n")
    blocks.append(block)
    let newPos = text.utf8.count
    for idx in activeMarks.indices {
      activeMarks[idx].start = newPos
    }
  }

  internal func currentDefaultBlock() -> BlockKind {
    if inPreDepth > 0 {
      return .codeBlock(language: nil)
    }
    if let ordered = listStack.last {
      return .listItem(ordered: ordered)
    }
    if inQuoteDepth > 0 {
      return .quote
    }
    return .paragraph
  }

  private mutating func closeFrame(_ frame: TagFrame) {
    if frame.addedMarkCount > 0 {
      for _ in 0..<frame.addedMarkCount {
        if let active = activeMarks.popLast(), active.start < text.utf8.count {
          marks.append(InlineMark(range: active.start..<text.utf8.count, kind: active.kind))
        }
      }
    }
    if let pillID = frame.pillID, let pillStart = frame.pillStart, pillStart < text.utf8.count {
      let label = UTF8Boundary.slice(text, range: pillStart..<text.utf8.count)
      marks.append(
        InlineMark(range: pillStart..<text.utf8.count, kind: .pill(id: pillID, label: label))
      )
    }
    if frame.tag == "blockquote" && inQuoteDepth > 0 {
      inQuoteDepth -= 1
    } else if frame.tag == "pre" && inPreDepth > 0 {
      inPreDepth -= 1
    } else if (frame.tag == "ul" || frame.tag == "ol") && !listStack.isEmpty {
      listStack.removeLast()
    }
    if frame.isBlock {
      if pendingEmptyBlockBR {
        pendingEmptyBlockBR = false
        lineHasContent = true
      }
      lineOpenedByBlock = false
      sawBreakInBlock = false
    }
  }

  private mutating func startParagraph(block: BlockKind) {
    if (!lineHasBlock || lineOpenedByBlock) && !lineHasContent && !pendingEmptyBlockBR {
      if !blocks.isEmpty {
        blocks[blocks.count - 1] = block.normalized
      }
      lineHasBlock = true
      lineOpenedByBlock = true
      sawBreakInBlock = false
      return
    }
    if pendingEmptyBlockBR {
      pendingEmptyBlockBR = false
    }
    appendNewline(block: block.normalized)
    lineHasBlock = true
    lineOpenedByBlock = true
    lineHasContent = false
    sawBreakInBlock = false
  }

  private mutating func flushAllRemainingMarks() {
    let endPos = text.utf8.count
    for active in activeMarks where active.start < endPos {
      marks.append(InlineMark(range: active.start..<endPos, kind: active.kind))
    }
    activeMarks.removeAll()
  }

  private mutating func pushFrame(name: String, isBlock: Bool) {
    stack.append(
      TagFrame(tag: name, addedMarkCount: 0, pillID: nil, pillStart: nil, isBlock: isBlock)
    )
  }

  private mutating func applyCodeBlockLanguage(from attrs: ArraySlice<UInt8>) {
    guard let cls = extractAttribute(attrs, named: "class"),
      cls.hasPrefix("language-"),
      !blocks.isEmpty
    else {
      return
    }
    let lang = String(cls.dropFirst("language-".count))
    blocks[blocks.count - 1] = .codeBlock(language: lang).normalized
  }

  private func blockKindForOpeningTag(name: String) -> BlockKind? {
    switch name {
    case "p", "div":
      return currentDefaultBlock()
    case "blockquote":
      return .quote
    case "pre":
      return .codeBlock(language: nil)
    case "li":
      return .listItem(ordered: listStack.last ?? false)
    case "h1":
      return .heading(level: 1)
    case "h2":
      return .heading(level: 2)
    case "h3":
      return .heading(level: 3)
    case "h4":
      return .heading(level: 4)
    case "h5":
      return .heading(level: 5)
    case "h6":
      return .heading(level: 6)
    default:
      return nil
    }
  }

  private func inlineMarkForTag(name: String, attrs: ArraySlice<UInt8>) -> InlineMarkKind? {
    switch name {
    case "b", "strong":
      return .bold
    case "i", "em":
      return .italic
    case "code":
      return .code
    case "u", "ins":
      return .underline
    case "s", "del", "strike":
      return .strikethrough
    case "a":
      guard let href = extractAttribute(attrs, named: "href"),
        TextEditHTML.isSafeURL(href)
      else {
        return nil
      }
      return .link(url: href)
    case "mark":
      if let encoded = extractAttribute(attrs, named: "data-serena-highlight"),
        let color = TextEditHTML.decodeHighlightColor(encoded)
      {
        return .highlight(color)
      }
      return .highlight(.srgb(red: 1.0, green: 0.92, blue: 0.35))
    default:
      return nil
    }
  }
}
