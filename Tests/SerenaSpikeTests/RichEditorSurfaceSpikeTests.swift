import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaTesting
import SerenaText
import SerenaUI
import Testing

/// The external transaction store indexes edits in UTF-16, including emoji and atomic chips.
@AppActor
private final class ComposerDocument: RichTextDocumentDelegate {
  struct Step {
    let range: Range<Int>
    let inserted: String
  }

  let controller = TextFieldController(
    edit: TextEdit(
      text: "Task 😀 \u{FFFC} more text\nx\n012345678901234567890\n",
      blocks: [
        BlockStyle(quoteDepth: 2, listStyle: .init(.task(checked: false), level: 1)),
        BlockStyle(listStyle: .init(.bullet, level: 2)),
        BlockStyle(codeBlockLanguage: "swift"), .paragraph,
      ]))
  var steps: [Step] = []
  var beforeRule: TextEdit?
  var toggles = 0
  var attachmentID: UInt64 = 42
  var hovered: UInt64?
  var caret: LayoutRect?

  var editableBlocks: [EditableBlockPresentation] {
    var result = EditableBlockPresentation.paragraphs(for: controller.edit)
    result[0].leading = AnyView(
      Button("☐") { self.toggles += 1 }.id("task").nonFocusStealingInteractive())
    for i in result.indices where result[i].style.codeBlockLanguage != nil {
      result[i].trailing = AnyView(Text("swift").padding(2).id("badge-\(i)"))
    }
    if controller.text.hasPrefix("Task 😀 \u{FFFC}") {
      let start = "Task 😀 ".utf8.count
      result[0].spans = [
        TextSpan(
          range: start..<(start + 3), attachment: .init(id: attachmentID, width: 32, ascent: 16),
          background: .init(fill: .blue, cornerRadius: 6))
      ]
    }
    return result
  }

  func willInsertText(
    _ text: String, in range: Range<Int>, isIMECommit: Bool
  ) -> TextEditAction {
    let edit = controller.edit
    let step = Step(
      range: TextOffsetMapper(edit.committedText).utf16Range(forUTF8: range), inserted: text)
    steps.append(step)
    let prefix = "\u{60}\u{60}\u{60}swift"
    guard text == " ", edit.committedText.hasSuffix("\n" + prefix),
      step.range.lowerBound == edit.committedText.utf16.count
    else { return .insert }

    beforeRule = edit
    var next = edit
    let start = step.range.lowerBound - prefix.utf16.count
    let units = start..<step.range.lowerBound
    let replace = TextOffsetMapper(edit.committedText).utf8Range(forUTF16: units)
    next.setSelection(.range(replace))
    next.apply(.deleteBackward)
    next.apply(.setBlockStyle(.init(codeBlockLanguage: "swift")))
    controller.edit = next
    return .handled
  }

  func handleEditCommand(_ command: EditCommand) -> Bool {
    guard command == .deleteBackward, let saved = beforeRule else { return false }
    controller.edit = saved
    beforeRule = nil
    return true
  }

  func didHoverAttachment(id: UInt64, rect: LayoutRect?, wasTruncated: Bool) {
    hovered = rect == nil ? nil : id
  }

  func didChangeCaretRect(_ rect: LayoutRect) { caret = rect }
}

@Suite("Headless multi-block editor transactions")
@AppActor
struct RichEditorSurfaceSpikeTests {
  @Test("A UTF-16 fence transaction and single Backspace restore the exact document")
  func transaction() async throws {
    let doc = ComposerDocument()
    let session = try await HeadlessSession(width: 520, height: 230) {
      EditableTextSurface(delegate: doc).id("composer")
    }
    try #require(try await session.focus(id: "composer"))
    let before = doc.controller.text
    try await session.type("\u{60}\u{60}\u{60}swift ")
    #expect(doc.steps.first?.range == before.utf16.count..<before.utf16.count)
    #expect(doc.controller.text == before)
    #expect(doc.controller.edit.blocks.last?.codeBlockLanguage == "swift")
    #expect(session.host.layoutRect(forKey: "badge-3") != nil)
    try await session.key(.backspace)
    #expect(doc.controller.text == before + "\u{60}\u{60}\u{60}swift")
    #expect(doc.controller.edit.blocks.last == .paragraph)
    let atom = "Task 😀 ".utf8.count
    doc.controller.edit.setCaret(atom + 3)
    try await session.key(.backspace)
    #expect(!doc.controller.text.contains("\u{FFFC}"))
  }

  @Test("Drag through three decorated containers and preserve the preferred column")
  func multiBlockMovement() async throws {
    let doc = ComposerDocument()
    let editor = EditableTextSurface(delegate: doc, maxHeight: 210, verticalBleed: 4)
    let session = try await HeadlessSession(width: 580, height: 250) { editor.id("composer") }
    try #require(try await session.focus(id: "composer"))
    let frame = try #require(session.host.layoutRect(forKey: "composer"))
    let blocks = doc.editableBlocks
    let first = blocks[0].range.lowerBound
    let third = blocks[2].range.upperBound
    let start = try #require(editor.caretRect(at: first))
    let end = try #require(editor.caretRect(at: third))
    #expect(start.y < end.y && start.x < end.x)
    let a = frame.origin + start.origin + SIMD2<Float>(0, 5)
    let b = frame.origin + end.origin + SIMD2<Float>(0, 5)
    for (point, phase) in [(a, PointerPhase.down), (b, .moved), (b, .up)] {
      try await session.host.dispatch(
        .pointer(PointerEvent(position: point, button: .primary, phase: phase)))
    }
    #expect(doc.controller.selection == .range(first..<third))
    doc.controller.edit.setCaret(first)
    try await session.key(.arrowDown)
    #expect(doc.controller.selection == .caret(blocks[1].range.upperBound))
    try await session.key(.arrowDown)
    let moved = doc.controller.selection.head
    #expect(blocks[2].range.contains(moved))
    let caret = try #require(doc.controller.caretRect(at: moved))
    #expect(abs(caret.x - start.x) < 8)
    #expect(editor.visualLineBoundary(at: moved) == blocks[2].range)
    #expect(doc.caret == caret)
    try await session.key(.arrowUp)
    try await session.key(.arrowUp)
    #expect(doc.controller.selection == .caret(first))
  }

  @Test("Attachment hover and a task press preserve the editor, selection and active IME")
  func embeddedInteraction() async throws {
    let doc = ComposerDocument()
    let editor = EditableTextSurface(delegate: doc)
    let session = try await HeadlessSession(width: 580, height: 250) { editor.id("composer") }
    try #require(try await session.focus(id: "composer"))
    let host = session.host
    let frame = try #require(host.layoutRect(forKey: "composer"))
    let chip = try #require(editor.caretRect(at: "Task 😀 ".utf8.count))
    let point = frame.origin + chip.origin + SIMD2<Float>(12, 9)
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    #expect(doc.hovered == 42)
    doc.attachmentID = 43
    try await host.commitAndRender()
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    #expect(doc.hovered == 43)
    let original = doc.controller.text
    try await host.dispatch(.ime(.preedit("かな", 0..<3)))
    try await host.commitAndRender()
    let selection = doc.controller.selection
    let focus = host.focusedNodeID
    let task = try #require(host.layoutRect(forKey: "task"))
    try await session.click(at: task.origin + task.size * 0.5)
    #expect(doc.toggles == 1)
    #expect(doc.controller.selection == selection)
    #expect(doc.controller.edit.isComposing)
    #expect(host.focusedNodeID == focus)
    editor.resetIMEComposition()
    #expect(doc.controller.text == original)
    #expect(host.activeTextInputResetID != 0)
    #expect(host.focusedNodeID == focus)
  }

  @Test("The placeholder follows the indented caret and content grows to its height limit")
  func growth() async throws {
    let doc = ComposerDocument()
    doc.controller.edit = TextEdit(text: "", blocks: [.init(quoteDepth: 1)])
    let editor = EditableTextSurface(delegate: doc, minHeight: 40, maxHeight: 100, verticalBleed: 4)
      .placeholder { Text("Write").id("hint") }
    let session = try await HeadlessSession(width: 450, height: 400) {
      VStack {
        editor.id("composer")
        Text("Below")
      }
    }
    try #require(try await session.focus(id: "composer"))
    let host = session.host
    let frame = try #require(host.layoutRect(forKey: "composer"))
    let caret = try #require(editor.caretRect(at: 0))
    let hint = try #require(host.layoutRect(forKey: "hint"))
    #expect(abs(hint.x - frame.x - caret.x) <= 1)
    #expect(abs(hint.y - frame.y - caret.y) <= 1)
    #expect(frame.height >= 40 && frame.height < 100)
    try await session.type("Hello\nWorld")
    let expanded = try #require(host.layoutRect(forKey: "composer"))
    #expect(expanded.height > frame.height)
    #expect(host.layoutRect(forKey: "hint") == nil)
    try await session.type(String(repeating: "\nline", count: 10))
    let capped = try #require(host.layoutRect(forKey: "composer"))
    #expect(abs(capped.height - 100) < 1)
    let anchor = try #require(host.activeTextInputAnchor)
    let area = try #require(await anchor.presented(in: host.pipeline))
    #expect(area.rect.height > 8)
    #expect(area.rect.y >= capped.y && area.rect.y < capped.y + capped.height)
  }

  @Test("Paste receives every representation before plain insertion")
  func multiMIMEPaste() async throws {
    let controller = TextFieldController()
    let clipboard = MemoryClipboard()
    var seen: [ClipboardPayload] = []
    let session = try await HeadlessSession {
      TextEditor(controller: controller).onPastePayload {
        seen.append($0)
        return true
      }.id("body")
    }
    session.host.clipboard = clipboard
    try #require(try await session.focus(id: "body"))
    var image = ClipboardPayload()
    image.set([137, 80, 78, 71, 13, 10, 26, 10], for: .png)
    var url = ClipboardPayload()
    url.setString("file:///tmp/attachment.png", for: .uriList)
    let long = ClipboardPayload.plainText((1...50).map(String.init).joined(separator: "\n"))
    let offers = [image, url, long]
    for payload in offers {
      clipboard.write(payload)
      try await session.key(.v, modifiers: .primaryEditing)
    }
    #expect(seen == offers)
    #expect(controller.text.isEmpty)
  }
}
