import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class TextInputRegressionModel {
  let controller = TextFieldController(text: "Alpha Beta Gamma")
  var lastChange: String = ""
}

private struct TextInputRegressionView: View {
  let model: TextInputRegressionModel

  var body: some View {
    VStack(spacing: 12) {
      TextField("Editor", controller: model.controller) { updated in
        model.lastChange = updated
      }
      .id("editor-field")
    }
    .padding(16)
  }
}

@Suite("SerenaUI Window & TextInput Review Regressions")
struct SerenaUIWindowRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Active IME blocks Cut/Copy of preedit without deleting committed text; Paste commits")
  @AppActor
  func imeCompositionGuardsCutCopyAndAllowsPaste() async throws {
    let model = TextInputRegressionModel()
    model.controller.edit = TextEdit(text: "Hello")
    let clipboard = MemoryClipboard(initial: .plainText("original-clip"))
    let host = await SerenaAppHost.start(
      root: TextInputRegressionView(model: model),
      width: 360,
      height: 160
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor-field"))

    // Start IME preedit with an active selection inside marked text.
    try await host.dispatch(.ime(.preedit("ni", 0..<2)), at: 0.05)
    #expect(model.controller.edit.isComposing)

    // Cmd+C during IME must not overwrite clipboard with uncommitted preedit.
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, timestamp: 0.1)), at: 0.1
    )
    #expect(clipboard.readPlainText() == "original-clip")
    #expect(model.controller.edit.isComposing)

    // Cmd+X during IME must neither copy preedit nor delete committed character 'o'.
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, timestamp: 0.15)), at: 0.15
    )
    #expect(clipboard.readPlainText() == "original-clip")
    #expect(model.controller.edit.isComposing)

    // Cancel composition -> committed text remains intact ("Hello").
    try await host.dispatch(.ime(.cancel), at: 0.2)
    #expect(!model.controller.edit.isComposing)
    #expect(model.controller.text == "Hello")

    // Start new preedit, then Cmd+V interrupts IME and inserts clipboard text cleanly.
    try await host.dispatch(.ime(.preedit("ha", 0..<2)), at: 0.25)
    #expect(model.controller.edit.isComposing)
    clipboard.writePlainText(" World")
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.3)), at: 0.3
    )
    #expect(!model.controller.edit.isComposing)
    #expect(model.controller.text == "Hello World")
  }

  @Test("Multi-caret Copy & Cut preserve collapsed carets and join non-empty selections")
  @AppActor
  func multiCaretCopyAndCutPreserveCollapsedCaret() async throws {
    let model = TextInputRegressionModel()
    model.controller.edit = TextEdit(text: "Alpha Beta Gamma")
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: TextInputRegressionView(model: model),
      width: 360,
      height: 160
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor-field"))

    // Configure two non-empty selections ("Alpha", "Gamma") plus one collapsed caret inside "Beta".
    let selections = SelectionSet(
      selections: [
        TextSelection(anchor: 0, head: 5),
        TextSelection.caret(8),
        TextSelection(anchor: 11, head: 16),
      ],
      clampingTo: model.controller.text
    )
    model.controller.edit.setSelections(selections)

    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, timestamp: 0.1)), at: 0.1
    )
    #expect(clipboard.readPlainText() == "Alpha\nGamma")
    #expect(model.controller.text == "Alpha Beta Gamma")

    // Cut must delete only "Alpha" and "Gamma", leaving " Beta " intact around collapsed caret!
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, timestamp: 0.15)), at: 0.15
    )
    #expect(clipboard.readPlainText() == "Alpha\nGamma")
    #expect(model.controller.text == " Beta ")
    #expect(model.lastChange == " Beta ")

    // Undo restores the full original string atomically.
    try await host.dispatch(
      .key(KeyEvent(code: .z, modifiers: .primaryEditing, timestamp: 0.2)), at: 0.2
    )
    #expect(model.controller.text == "Alpha Beta Gamma")
  }

  @Test("AltGr, key.isRepeat, and Shift+C/X/A guards behave safely")
  @AppActor
  func altGrRepeatAndShiftGuards() async throws {
    let model = TextInputRegressionModel()
    model.controller.edit = TextEdit(text: "Serena")
    let clipboard = MemoryClipboard(initial: .plainText("keep"))
    let host = await SerenaAppHost.start(
      root: TextInputRegressionView(model: model),
      width: 360,
      height: 160
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor-field"))

    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .primaryEditing, timestamp: 0.05)), at: 0.05
    )

    // Repeat Cmd+C/X and Shift+Cmd+C/X must be ignored.
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, isRepeat: true, timestamp: 0.06)),
      at: 0.06
    )
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: [.primaryEditing, .shift], timestamp: 0.07)), at: 0.07
    )
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, isRepeat: true, timestamp: 0.08)),
      at: 0.08
    )
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: [.primaryEditing, .shift], timestamp: 0.09)), at: 0.09
    )
    #expect(model.controller.text == "Serena")
    #expect(clipboard.readPlainText() == "keep")

    // AltGr ([.control, .alt]) without text does not copy or type fallback 'c'; with text types.
    try await host.dispatch(
      .key(KeyEvent(code: .c, text: nil, modifiers: [.control, .alt], timestamp: 0.1)), at: 0.1
    )
    #expect(clipboard.readPlainText() == "keep")
    #expect(model.controller.text == "Serena")

    model.controller.edit.setCaret(model.controller.text.utf8.count)
    try await host.dispatch(
      .key(KeyEvent(code: .c, text: "@", modifiers: [.control, .alt], timestamp: 0.12)), at: 0.12
    )
    #expect(model.controller.text == "Serena@")
    #expect(clipboard.readPlainText() == "keep")
  }

  @Test(".readOnly TextField hides the input anchor, blocks edits, and still allows Copy")
  @AppActor
  func readOnlyTextFieldGuards() async throws {
    let model = TextInputRegressionModel()
    model.controller.edit = TextEdit(text: "ReadOnly")
    let clipboard = MemoryClipboard()
    let host = await SerenaAppHost.start(
      root: TextInputRegressionView(model: model),
      width: 360,
      height: 160
    )
    host.clipboard = clipboard
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor-field"))

    let nodeID = try #require(host.nodeID(forKey: "editor-field"))
    host.semanticTree.nodes[SemanticNodeID(nodeID.rawValue)]?.states.insert(.readOnly)

    #expect(host.activeTextInputAnchor == nil)
    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .primaryEditing, timestamp: 0.15)), at: 0.15
    )
    try await host.dispatch(
      .key(KeyEvent(code: .c, modifiers: .primaryEditing, timestamp: 0.16)), at: 0.16
    )
    #expect(clipboard.readPlainText() == "ReadOnly")

    clipboard.writePlainText("blocked-paste")
    try await host.dispatch(
      .key(KeyEvent(code: .x, modifiers: .primaryEditing, timestamp: 0.17)), at: 0.17
    )
    try await host.dispatch(
      .key(KeyEvent(code: .v, modifiers: .primaryEditing, timestamp: 0.18)), at: 0.18
    )
    try await host.dispatch(.key(KeyEvent(code: .backspace, timestamp: 0.19)), at: 0.19)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.2)), at: 0.2)
    try await host.dispatch(.ime(.commit("ime")), at: 0.21)
    let setVal = await host.invokeSemanticAction(.setValue, on: "editor-field", value: "nope")
    #expect(!setVal)
    #expect(model.controller.text == "ReadOnly")
  }
}
