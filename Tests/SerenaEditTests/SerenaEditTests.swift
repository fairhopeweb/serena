import SerenaCore
import SerenaEdit
import SerenaText
import Testing

@Suite("SerenaEdit Core, Multi-Caret, Navigation, & Marks")
struct SerenaEditTests {
  @Test("TextSelection is BitwiseCopyable and clamps UTF-8 scalar/grapheme boundaries")
  func textSelectionPropertiesAndClamping() {
    func assertBitwiseCopyable<T: BitwiseCopyable>(_: T.Type) {}
    assertBitwiseCopyable(TextSelection.self)

    let forward = TextSelection(anchor: 2, head: 7)
    #expect(forward.lowerBound == 2)
    #expect(forward.upperBound == 7)
    #expect(forward.range == 2..<7)
    #expect(!forward.isCollapsed)
    #expect(!forward.isBackward)
    #expect(forward.utf8Count == 5)

    let backward = TextSelection(anchor: 7, head: 2)
    #expect(backward.lowerBound == 2)
    #expect(backward.upperBound == 7)
    #expect(backward.range == 2..<7)
    #expect(backward.isBackward)

    let collapsed = TextSelection.caret(4)
    #expect(collapsed.isCollapsed)
    #expect(collapsed.range == 4..<4)

    // "a" (1) + "é" (2: 1..<3) + "😀" (4: 3..<7) + "b" (1: 7..<8)
    let sample = "aé😀b"
    let midEmoji = TextSelection(anchor: 2, head: 5).clamped(to: sample)
    #expect(midEmoji.anchor == 1)
    #expect(midEmoji.head == 3)

    // Combining acute accent ("e\u{0301}") and flag ("🇺🇸") snap to grapheme boundaries.
    let combined = "e\u{0301}🇺🇸x"
    let snapped = TextSelection(anchor: 1, head: 7).snappedToGrapheme(in: combined)
    #expect(snapped.anchor == 0)
    #expect(snapped.head == "e\u{0301}".utf8.count)

    let outOfBounds = TextSelection(anchor: -10, head: 999).clamped(to: sample)
    #expect(outOfBounds == TextSelection(anchor: 0, head: 8))
  }

  @Test("SelectionSet normalizes order, merges overlaps, preserves primary, keeps abutting ranges")
  func selectionSetNormalizationAndMerging() {
    // Unsorted selections where backward primary (8->4) merges with (2->6) -> (8->2) as primary.
    let set = SelectionSet(
      selections: [
        TextSelection(anchor: 8, head: 4),
        TextSelection(anchor: 2, head: 6),
        TextSelection.caret(12),
        TextSelection.caret(12),
      ],
      primaryIndex: 0
    )
    #expect(set.count == 2)
    #expect(set.selections[0] == TextSelection(anchor: 8, head: 2))
    #expect(set.selections[1] == TextSelection.caret(12))
    #expect(set.primaryIndex == 0)
    #expect(set.primary == TextSelection(anchor: 8, head: 2))

    // Abutting non-empty selections stay distinct; collapsed caret touching edge merges.
    var abutting = SelectionSet(
      selections: [
        TextSelection(anchor: 0, head: 3),
        TextSelection(anchor: 3, head: 6),
      ],
      primaryIndex: 1
    )
    #expect(abutting.count == 2)
    #expect(abutting.primary == TextSelection(anchor: 3, head: 6))

    abutting.add(.caret(3), makePrimary: false)
    #expect(abutting.count == 2)
    #expect(
      abutting.selections == [TextSelection(anchor: 0, head: 3), TextSelection(anchor: 3, head: 6)])

    // Empty input defaults safely to caret(0).
    let empty = SelectionSet(selections: [])
    #expect(empty.selections == [.caret(0)])
    #expect(empty.primaryIndex == 0)
  }

  @Test("Multi-caret insert, backspace, deleteForward, and overlapping deleteWordBackward")
  func multiCaretEditing() {
    var edit = TextEdit(text: "one two three", selection: .caret(0))
    edit.apply(.addCaret(offset: 4))
    edit.apply(.addCaret(offset: 8))
    #expect(edit.selections == [.caret(0), .caret(4), .caret(8)])

    edit.apply(.insertText("*"))
    #expect(edit.text == "*one *two *three")
    #expect(edit.selections == [.caret(1), .caret(6), .caret(11)])

    edit.apply(.deleteBackward)
    #expect(edit.text == "one two three")
    #expect(edit.selections == [.caret(0), .caret(4), .caret(8)])

    edit.apply(.deleteForward)
    #expect(edit.text == "ne wo hree")
    #expect(edit.selections == [.caret(0), .caret(3), .caret(6)])

    // Overlapping word deletions merge cleanly without crashing or corrupting offsets.
    var overlap = TextEdit(text: "hello world", selection: .caret(2))
    overlap.apply(.addCaret(offset: 4))
    overlap.apply(.deleteWordBackward)
    #expect(overlap.text == "o world")
    #expect(overlap.selections == [.caret(0)])
  }

  @Test("Multi-byte UTF-8, ZWJ emoji, combining marks, and CRLF never corrupt UTF-8")
  func utf8MultiByteEmojiAndCRLFSafety() {
    let emojiText = "Hi 👨‍👩‍👧‍👦 café\r\n日本語!"
    var edit = TextEdit(text: emojiText)

    // Deliberately set carets on every possible mid-byte offset — none may corrupt UTF-8.
    for byteOffset in 0...emojiText.utf8.count {
      edit.setCaret(byteOffset)
      let pos = edit.selection.head
      #expect(pos >= 0 && pos <= edit.utf8Count)
      if pos < edit.utf8Count {
        let idx = edit.text.utf8.index(edit.text.utf8.startIndex, offsetBy: pos)
        #expect((edit.text.utf8[idx] & 0xC0) != 0x80)
      }
    }

    // Backspace over ZWJ family emoji deletes the entire grapheme cluster in one step.
    var emojiEdit = TextEdit(text: "A👨‍👩‍👧‍👦B")
    emojiEdit.apply(.moveLeft(extend: false))
    #expect(emojiEdit.selection == .caret("A👨‍👩‍👧‍👦".utf8.count))
    emojiEdit.apply(.deleteBackward)
    #expect(emojiEdit.text == "AB")
    #expect(emojiEdit.selection == .caret(1))

    // DeleteForward over CRLF removes both CR and LF as one grapheme cluster.
    var crlfEdit = TextEdit(text: "foo\r\nbar", selection: .caret(3))
    crlfEdit.apply(.deleteForward)
    #expect(crlfEdit.text == "foobar")
    #expect(crlfEdit.selection == .caret(3))
    #expect(crlfEdit.blocks.count == 1)

    // Insert inside multi-byte text preserves UTF-8 validity.
    var jp = TextEdit(text: "日本語", selection: .caret(3))
    jp.apply(.insertText("★"))
    #expect(jp.text == "日★本語")
    #expect(jp.selection == .caret(6))
  }

  @Test("Word, line, and document navigation with selection extension")
  func wordLineAndDocumentNavigation() {
    var edit = TextEdit(text: "alpha beta.gamma\r\nsecond line", selection: .caret(0))

    edit.apply(.moveWordRight(extend: false))
    #expect(edit.selection == .caret(5))
    edit.apply(.moveWordRight(extend: true))
    #expect(edit.selectedText == " beta")
    edit.apply(.moveWordRight(extend: true))
    #expect(edit.selectedText == " beta.")
    edit.apply(.moveWordRight(extend: true))
    #expect(edit.selectedText == " beta.gamma")

    // Move line end / line start respect CRLF cleanly.
    edit.apply(.moveLineStart(extend: false))
    #expect(edit.selection == .caret(0))
    edit.apply(.moveLineEnd(extend: true))
    #expect(edit.selectedText == "alpha beta.gamma")

    // Jump to document end, navigate to second line start, extend word left.
    edit.apply(.moveDocumentEnd(extend: false))
    #expect(edit.selection == .caret(edit.utf8Count))
    edit.apply(.moveLineStart(extend: false))
    #expect(edit.selection == .caret("alpha beta.gamma\r\n".utf8.count))
    edit.apply(.moveLineEnd(extend: true))
    #expect(edit.selectedText == "second line")

    edit.apply(.moveDocumentEnd(extend: false))
    edit.apply(.moveWordLeft(extend: true))
    #expect(edit.selectedText == "line")
    edit.apply(.moveDocumentStart(extend: true))
    #expect(edit.selection.isBackward)
    #expect(edit.selection.head == 0)

    edit.apply(.selectAll)
    #expect(edit.selectedText == "alpha beta.gamma\r\nsecond line")
  }

  @Test("InlineMark adjustment across inserts/deletes and conversion to SerenaText.TextSpan")
  func inlineMarkAdjustmentAndTextSpanConversion() {
    let bold = InlineMark(range: 2..<8, kind: .bold)

    // Insert before shifts mark right.
    #expect(bold.adjust(forEditAt: 0, removedLength: 0, insertedLength: 3)?.range == 5..<11)
    #expect(bold.adjust(forEditAt: 2, removedLength: 0, insertedLength: 3)?.range == 5..<11)
    // Insert strictly inside expands mark.
    #expect(bold.adjust(forEditAt: 5, removedLength: 0, insertedLength: 2)?.range == 2..<10)
    // Insert at/after end leaves mark unchanged.
    #expect(bold.adjust(forEditAt: 8, removedLength: 0, insertedLength: 4)?.range == 2..<8)
    // Partial left and right overlap trims cleanly.
    #expect(bold.adjust(forEditAt: 0, removedLength: 5, insertedLength: 0)?.range == 0..<3)
    #expect(bold.adjust(forEditAt: 5, removedLength: 5, insertedLength: 0)?.range == 2..<5)
    // Full deletion drops the mark.
    #expect(bold.adjust(forEditAt: 2, removedLength: 6, insertedLength: 0) == nil)
    #expect(bold.adjust(forEditAt: 0, removedLength: 10, insertedLength: 0) == nil)

    // Toggle marks and convert overlapping marks to sorted, non-overlapping SerenaText.TextSpan.
    var edit = TextEdit(text: "Hello Serena World")
    edit.setSelection(TextSelection(anchor: 0, head: 12))
    edit.apply(.toggleMark(.bold))
    edit.setSelection(TextSelection(anchor: 6, head: 18))
    edit.apply(.toggleMark(.italic))
    let highlightColor = Color.srgb(red: 1.0, green: 0.9, blue: 0.2)
    edit.setSelection(TextSelection(anchor: 6, head: 12))
    edit.apply(.toggleMark(.highlight(highlightColor)))

    let spans = edit.textSpans()
    #expect(spans.count == 3)
    #expect(spans[0].range == 0..<6)
    #expect(spans[0].weight == .bold)
    #expect(spans[0].style == nil)

    #expect(spans[1].range == 6..<12)
    #expect(spans[1].weight == .bold)
    #expect(spans[1].style == .italic)
    #expect(spans[1].color == highlightColor)

    #expect(spans[2].range == 12..<18)
    #expect(spans[2].weight == nil)
    #expect(spans[2].style == .italic)

    // Toggle off bold on middle slice splits bold into left remainder only.
    edit.setSelection(TextSelection(anchor: 6, head: 12))
    edit.apply(.toggleMark(.bold))
    let boldRanges = edit.marks.filter { $0.kind == .bold }.map(\.range)
    #expect(boldRanges == [0..<6])
  }

  @Test("Atomic .pill navigates and deletes as a single indivisible unit")
  func atomicPillBehavior() {
    var edit = TextEdit(text: "Ping ")
    edit.insertPill(id: "user-42", label: "@alice")
    edit.apply(.insertText(" now"))
    #expect(edit.text == "Ping @alice now")
    #expect(edit.marks == [InlineMark(range: 5..<11, kind: .pill(id: "user-42", label: "@alice"))])

    // Caret set strictly inside pill snaps to nearer edge.
    edit.setCaret(6)
    #expect(edit.selection == .caret(5))
    edit.setCaret(10)
    #expect(edit.selection == .caret(11))

    // Single moveRight from 5 jumps across the whole pill to 11; moveLeft jumps back to 5.
    edit.setCaret(5)
    edit.apply(.moveRight(extend: false))
    #expect(edit.selection == .caret(11))
    edit.apply(.moveLeft(extend: false))
    #expect(edit.selection == .caret(5))

    // Single deleteForward at 5 deletes entire pill in one step.
    edit.apply(.deleteForward)
    #expect(edit.text == "Ping  now")
    #expect(edit.marks.isEmpty)

    // Undo restores the pill, then deleteBackward at 11 deletes entire pill in one step.
    edit.apply(.undo)
    #expect(edit.text == "Ping @alice now")
    #expect(edit.marks.count == 1)
    edit.setCaret(11)
    edit.apply(.deleteBackward)
    #expect(edit.text == "Ping  now")
    #expect(edit.marks.isEmpty)

    // Direct mark adjustment on destructive interior edit removes atomic pill.
    let pill = InlineMark(range: 5..<11, kind: .pill(id: "user-42", label: "@alice"))
    #expect(pill.adjust(forEditAt: 7, removedLength: 0, insertedLength: 1) == nil)
    #expect(pill.adjust(forEditAt: 0, removedLength: 0, insertedLength: 2)?.range == 7..<13)
    #expect(pill.adjust(forEditAt: 11, removedLength: 0, insertedLength: 2)?.range == 5..<11)
  }

  @Test("Multi-caret edits preserve pills and project cleanly into SerenaText.TextShaper")
  func multiCaretWithPillsAndSerenaTextIntegration() {
    var edit = TextEdit(text: "hi ")
    edit.insertPill(id: "u1", label: "@alice")
    edit.apply(.insertText(" bye"))
    #expect(edit.text == "hi @alice bye")

    edit.setCaret(0)
    edit.apply(.addCaret(offset: edit.utf8Count))
    edit.apply(.insertText("!"))
    #expect(edit.text == "!hi @alice bye!")
    #expect(edit.selections == [.caret(1), .caret(15)])
    #expect(edit.marks == [InlineMark(range: 4..<10, kind: .pill(id: "u1", label: "@alice"))])

    // Verify projected TextSpans shape cleanly through SerenaText.TextShaper.
    let face = BundledFonts.interRegular
    let shaped = TextShaper.shape(
      text: edit.text,
      spans: edit.textSpans(),
      style: TextStyle(),
      face: face
    )
    #expect(!shaped.runs.isEmpty)
    #expect(shaped.runs.contains { $0.weight == .medium })
  }
}
