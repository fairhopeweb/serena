import SerenaCore
import SerenaEdit
import Testing

@Suite("Rich document state")
struct RichEditorModelTests {
  @Test("UTF-16 round trips scalar boundaries without splitting surrogate pairs")
  func offsets() {
    let text = "a😀e\u{301}\u{FFFC}"
    let offsets = TextOffsetMapper(text)
    for (bytes, units) in [(0, 0), (1, 1), (5, 3), (6, 4), (8, 5), (11, 6)] {
      #expect(offsets.utf16Offset(forUTF8: bytes) == units)
      #expect(offsets.utf8Offset(forUTF16: units) == bytes)
    }
    #expect(offsets.utf16Range(forUTF8: 2..<4) == 1..<1)
    #expect(offsets.utf8Range(forUTF16: 2..<3) == 1..<5)
    #expect(offsets.utf8Range(forUTF16: Int.min..<Int.max) == 0..<11)
  }

  @Test("Quoted nested tasks and labelled code survive split, join and undo")
  func blocks() {
    let task = BlockStyle(quoteDepth: 2, listStyle: .init(.task(checked: false), level: 3))
    let code = BlockStyle(quoteDepth: 1, codeBlockLanguage: "swift")
    var edit = TextEdit(text: "todo\r\ncode", blocks: [task, code])
    edit.setCaret(4)
    edit.apply(.insertParagraph)
    #expect(edit.blocks == [task, .paragraph, code])
    edit.apply(.deleteBackward)
    #expect(edit.blocks == [task, code])
    edit.apply(.setBlockStyle(.init(headingLevel: 99, listStyle: .init(.ordered(2)))))
    #expect(edit.blocks[0].headingLevel == 6)
    edit.apply(.undo)
    #expect(edit.blocks == [task, code])
    edit.apply(.undo)
    #expect(edit.blocks == [task, .paragraph, code])
  }

  @Test("Task changes preserve active composition through cancellation, commit and undo")
  func liveTask() {
    let task = BlockStyle(quoteDepth: 1, listStyle: .init(.task(checked: false), level: 2))
    var edit = TextEdit(text: "a\ntask", blocks: [.paragraph, task], selection: .caret(1))
    edit.setMarkedText("a\nb")
    let state = edit.imeState
    edit.toggleTask(atParagraph: 2)
    #expect(edit.imeState == state)
    edit.cancelComposition()
    #expect(edit.blocks[1].listStyle?.kind == .task(checked: true))
    edit.apply(.undo)
    #expect(edit.blocks[1] == task)
    edit.setMarkedText("か")
    edit.toggleTask(atParagraph: 1)
    edit.commitComposition("か")
    edit.apply(.undo)
    #expect(edit.text == "a\ntask")
    #expect(edit.blocks[1].listStyle?.kind == .task(checked: true))
    edit.apply(.undo)
    #expect(edit.blocks[1] == task)
  }

  @Test("Explicit reset fences delayed events and restores pre-composition selections")
  func resetComposition() throws {
    var edit = TextEdit(text: "a😀z", selection: .range(1..<5))
    edit.setMarkedText("かな", selectedRange: 0..<3)
    let token = try #require(edit.imeState.activeAttempt)
    #expect(edit.insertionRange == 1..<5)
    let initial = edit.platformResetID
    edit.resetIMEComposition()
    #expect(edit.platformResetID != initial)
    #expect(edit.commitComposition("遅", attempt: token).isEmpty)
    #expect(edit.text == "a😀z")
    #expect(edit.selection == .range(1..<5))
    #expect(!edit.canUndo)
    let reset = edit.platformResetID
    edit.setMarkedText("x")
    edit.cancelComposition()
    #expect(edit.platformResetID == reset)
    edit.setMarkedText("x")
    edit.apply(.deleteBackward)
    #expect(edit.platformResetID != reset)
    #expect(edit.text == "az")
  }
}
