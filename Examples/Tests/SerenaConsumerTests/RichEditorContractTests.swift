import Serena
import Testing

@Suite("Public rich document editor contracts")
@AppActor
struct RichEditorContractTests {
  private final class Document: RichTextDocumentDelegate {
    let controller = TextFieldController(text: "A😀\ntext")
    var replacements: [Range<Int>] = []
    var intercepted: [String] = []

    func handleKeyDown(_ event: KeyEvent) -> KeyEventResult {
      guard event.code == .arrowLeft else { return .ignored }
      intercepted.append("left")
      return .handled
    }

    func handlePaste(_ payload: ClipboardPayload) -> Bool {
      guard let text = payload.plainText else { return false }
      intercepted.append(text)
      return true
    }

    func handleIME(_ update: IMECompositionEvent) -> Bool {
      guard case .setMarkedText(let text, _, _) = update.event else { return false }
      intercepted.append(text)
      return true
    }

    var editableBlocks: [EditableBlockPresentation] {
      let list = ListBlockStyle(.task(checked: false), level: 1)
      return [
        .init(range: 0..<5, style: BlockStyle(quoteDepth: 1, listStyle: list)),
        .init(range: 6..<controller.text.utf8.count, style: .init(codeBlockLanguage: "swift")),
      ]
    }

    func willInsertText(
      _ text: String, in range: Range<Int>, isIMECommit: Bool
    ) -> TextEditAction {
      let offsets = TextOffsetMapper(controller.text)
      replacements.append(offsets.utf16Range(forUTF8: range))
      return isIMECommit ? .insert : .replace(text.uppercased())
    }
  }

  @Test("An app maps UTF-16 edits and queries block geometry across a supplementary scalar")
  func document() async throws {
    let document = Document()
    let offsets = TextOffsetMapper(document.controller.text)
    #expect(offsets.utf8Range(forUTF16: 1..<3) == 1..<5)
    let surface = EditableTextSurface(delegate: document, maxHeight: 160, verticalBleed: 4)
      .placeholder { Text("Compose") }
    let host = await SerenaAppHost.start(root: surface.id("composer"), width: 320, height: 160)
    _ = try await host.commitAndRender(at: 0)
    #expect(surface.visualLineBoundary(at: 8) == 6..<10)
    #expect(surface.caretRect(at: 6) != nil)
    #expect(await host.invokeSemanticAction(.focus, on: "composer"))
    try await host.dispatch(.ime(.commit("a", isIMECommit: false)), at: 0.1)
    try await host.dispatch(.ime(.commit("界")), at: 0.2)
    #expect(document.controller.text == "A😀\ntextA界")
    #expect(document.replacements == [8..<8, 9..<9])
    host.setClipboardText("pasted")
    try await host.dispatch(.key(.init(code: .v, modifiers: .primaryEditing)), at: 0.21)
    try await host.dispatch(.key(.init(code: .arrowLeft)), at: 0.22)
    try await host.dispatch(.ime(.preedit("未", 0..<3)), at: 0.23)
    #expect(document.intercepted == ["pasted", "left", "未"])
    #expect(document.controller.selection == .caret(document.controller.text.utf8.count))
    #expect(document.controller.text == "A😀\ntextA界")
    surface.resetIMEComposition()
    try await host.dispatch(.key(.init(code: .a, modifiers: .primaryEditing)), at: 0.3)
    #expect(document.controller.edit.selectedText == document.controller.text)
  }
}
