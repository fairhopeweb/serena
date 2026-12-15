import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaText
import Testing

@testable import SerenaRuntime
@testable import SerenaUI

@Suite("Editable surface contracts")
@AppActor
struct EditableSurfaceTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("The editing command modifier is distinct from the alternate platform modifier")
  func shortcuts() async throws {
    let controller = TextFieldController(text: "hello")
    let view = TextEditor(controller: controller).id("editor")
    let host = await SerenaAppHost.start(root: view, width: 320, height: 150)
    _ = await host.commit()
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    #if os(macOS)
      let alternate = KeyModifiers.control
      let primary = KeyModifiers.meta
    #else
      let alternate = KeyModifiers.meta
      let primary = KeyModifiers.control
    #endif
    try await host.dispatch(.key(.init(code: .a, modifiers: alternate)))
    #expect(controller.selection == .caret(5))
    try await host.dispatch(.key(.init(code: .a, modifiers: primary)))
    #expect(controller.selection == .range(0..<5))
  }

  @Test("Typing coalesces while an IME replacement forms an independent undo step")
  func insertionHooks() async throws {
    let controller = TextFieldController()
    var commits: [Bool] = []
    var replacements: [Range<Int>] = []
    var carets: [LayoutRect] = []
    let view = TextEditor(controller: controller)
      .onWillInsertText { value, range, ime in
        commits.append(ime)
        replacements.append(range)
        return value == "b" ? .replace("B") : .insert
      }
      .onCaretRectChange { carets.append($0) }
      .id("editor")
    let host = await SerenaAppHost.start(root: view, width: 320, height: 150)
    _ = await host.commit()
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    try await host.dispatch(.ime(.commit("a", isIMECommit: false)), at: 0.1)
    try await host.dispatch(.ime(.commit("b", isIMECommit: false)), at: 0.2)
    #expect(controller.edit.undoCount == 1)
    controller.edit.setSelection(.range(1..<2))
    try await host.dispatch(.ime(.preedit("´", 2..<2)), at: 0.3)
    try await host.dispatch(.ime(.commit("é", isIMECommit: true)), at: 0.4)
    try await host.commitAndRender(at: 0.5)
    #expect(controller.text == "aé")
    #expect(commits == [false, false, true])
    #expect(replacements == [0..<0, 1..<1, 1..<2])
    #expect(carets.count >= 2)
    #expect(controller.edit.undoCount == 2)
    controller.apply(.undo)
    #expect(controller.text == "aB")
    controller.apply(.undo)
    #expect(controller.text.isEmpty)
  }

  @Test("Rich inline marks use block-local spans and visual boundaries follow wrapping")
  func markedBlocks() async throws {
    let text = "title\r\n" + String(repeating: "word ", count: 50)
    let edit = TextEdit(
      text: text, marks: [InlineMark(range: 7..<11, kind: .bold)],
      blocks: [.init(headingLevel: 1), .init(quoteDepth: 2)])
    let controller = TextFieldController(edit: edit)
    let field = TextEditor(controller: controller).id("editor")
    let host = await SerenaAppHost.start(root: field, width: 320, height: 150)
    _ = await host.commit()
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    try await host.commitAndRender()
    let id = try #require(host.nodeID(forKey: "editor"))
    let leaves = try #require(host.tables.actionsByNodeID[id]?.editableTextLeaves)
    try #require(leaves.count == 2)
    #expect(leaves[0].separatorLength == 2)
    let constraints = try #require(host.session.navigationConstraints(for: leaves[1].nodeID))
    #expect(constraints.spans.first?.range == 0..<4)
    #expect(constraints.spans.first?.weight == .bold)
    let line = try #require(controller.visualLineBoundary(at: 7))
    #expect(line.lowerBound == 7 && line.upperBound < text.utf8.count)
    #expect(host.activeTextInputAnchor?.textNodeID == leaves[1].nodeID)
    let anchor = try #require(host.activeTextInputAnchor)
    let area = try #require(await anchor.presented(in: host.pipeline))
    #expect(area.rect.y < 150 && area.rect.y > 0)
  }
}

@AppActor
private final class TestDocument: RichTextDocumentDelegate {
  let controller: TextFieldController
  var transform: ((inout [EditableBlockPresentation]) -> Void)?

  init(_ text: String, blocks: [BlockStyle] = []) {
    controller = TextFieldController(edit: TextEdit(text: text, blocks: blocks))
  }

  var editableBlocks: [EditableBlockPresentation] {
    var result = EditableBlockPresentation.paragraphs(for: controller.edit)
    transform?(&result)
    return result
  }
}

@AppActor
@Observable
private final class CallbackModel {
  var inserted = ""
  var caret: LayoutRect?
}

private struct ScopedEditor: View {
  @Environment(CallbackModel.self) private var model
  let controller: TextFieldController

  var body: some View {
    TextEditor(controller: controller, placeholder: "Prompt")
      .onWillInsertText { text, _, _ in
        model.inserted = text
        return .insert
      }
      .onCaretRectChange { model.caret = $0 }
      .id("editor")
  }
}

extension EditableSurfaceTests {
  private func focused<R: View>(_ root: R) async throws -> SerenaAppHost<R> {
    let host = await SerenaAppHost.start(root: root, width: 320, height: 180)
    _ = await host.commit()
    try #require(await host.invokeSemanticAction(.focus, on: "editor"))
    try await host.commitAndRender()
    return host
  }

  @Test("Editor callbacks keep the declaring environment and ignore placeholder bytes")
  func scopedHandlers() async throws {
    let model = CallbackModel()
    let controller = TextFieldController()
    let host = try await focused(ScopedEditor(controller: controller).environment(model))
    #expect(controller.visualLineBoundary(at: 0) == 0..<0)
    #expect(model.caret != nil)
    try await host.dispatch(.key(.init(code: .unknown, text: "A")))
    #expect(model.inserted == "A")
    #expect(controller.text == "A")
  }

  @Test("Pending equal-length replacement merges leaves for movement and pointer hit testing")
  func pendingBlocks() async throws {
    let doc = TestDocument("a\nb")
    let controller = doc.controller
    controller.edit.setSelection(.range(1..<2))
    let host = try await focused(EditableTextSurface(delegate: doc).id("editor"))
    let id = try #require(host.activeTextInputAnchor?.textNodeID)
    let origin = try #require(host.session.textContentOrigin(for: id))
    try await host.dispatch(.key(.init(code: .unknown, text: "x")))
    #expect(controller.text == "axb")
    try await host.dispatch(.key(.init(code: .home)))
    #expect(controller.selection == .caret(0))
    let point = origin + SIMD2<Float>(60, 4)
    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .down)))
    #expect(controller.selection == .caret(3))
    guard case .idle = host.textSelection.editableDragState else {
      Issue.record("No drag should begin against obsolete geometry")
      return
    }
  }

  @Test("Pending multi-leaf edits retain delegate spans across a possible ligature")
  func pendingProjectionSpans() async throws {
    let doc = TestDocument("->\nx")
    doc.transform = { $0[0].spans = [TextSpan(range: 0..<1, weight: .bold)] }
    doc.controller.edit.setCaret(2)
    let host = try await focused(EditableTextSurface(delegate: doc).id("editor"))
    try await host.dispatch(.key(.init(code: .unknown, text: "!")))
    try await host.dispatch(.key(.init(code: .arrowLeft)))
    try await host.dispatch(.key(.init(code: .arrowLeft)))
    #expect(doc.controller.selection == .caret(1))
  }

  @Test("Multiple blocks preserve physical selection edges and split boundary anchors")
  func bidiBlocks() async throws {
    let doc = TestDocument("אב\nAאבB")
    let controller = doc.controller
    controller.edit.setSelection(.range(0..<4))
    let host = try await focused(EditableTextSurface(delegate: doc).id("editor"))
    try await host.dispatch(.key(.init(code: .arrowRight)))
    #expect(controller.selection == .caret(0))
    controller.edit.setSelection(.range(0..<4))
    try await host.dispatch(.key(.init(code: .arrowLeft)))
    #expect(controller.selection == .caret(4))
    controller.edit.setSelection(.caret(6), headAffinity: .upstream)
    try await host.dispatch(.key(.init(code: .arrowRight, modifiers: .shift)))
    #expect(controller.selection.head == 8 && controller.edit.selectedText == "ב")
    try await host.dispatch(.key(.init(code: .arrowLeft, modifiers: .shift)))
    #expect(controller.selection == .caret(6))
    #expect(controller.edit.caretAffinity == .upstream)
  }

  @Test(
    "Task controls address document paragraphs or an external delegate", arguments: [false, true])
  func taskButtons(custom: Bool) async throws {
    let task = BlockStyle(listStyle: .init(.task(checked: false)))
    let doc = TestDocument("a\nb\ntask", blocks: custom ? [] : [.paragraph, .paragraph, task])
    var proposed: Bool?
    doc.transform = { blocks in
      var marker = EditableBlockPresentation(range: 4..<8, style: task)
      if custom { marker.onToggleTask = { proposed = $0 } }
      blocks = [.init(range: 0..<3, style: .init(codeBlockLanguage: "swift")), marker]
    }
    let host = try await focused(EditableTextSurface(delegate: doc).id("editor"))
    let button = try #require(host.semanticTree.nodes.values.first { $0.role == .button })
    try #require(await host.invokeSemanticAction(.press, on: button.id))
    if custom {
      #expect(proposed == true)
    } else {
      #expect(doc.controller.edit.blocks[2].listStyle?.kind == .task(checked: true))
      #expect(doc.controller.edit.blocks[1] == .paragraph)
    }
  }

  @Test("A capped editor propagates a visible text baseline past tall decorations")
  func cappedBaseline() async throws {
    let doc = TestDocument(String(repeating: "line\n", count: 11) + "last")
    doc.transform = { blocks in
      blocks[11].trailing = AnyView(
        VStack {
          Spacer()
          Text("badge")
        }.frame(width: 55, height: 64))
    }
    let row = HStack(alignment: .lastTextBaseline) {
      EditableTextSurface(delegate: doc, maxHeight: 100).frame(width: 225).id("editor")
      Text("Send").id("send")
    }
    let host = try await focused(row)
    let editor = try #require(host.layoutRect(forKey: "editor"))
    let send = try #require(host.layoutRect(forKey: "send"))
    #expect(abs(editor.height - 100) < 1)
    #expect(send.y >= editor.y)
    #expect(send.y + send.height <= editor.y + editor.height + 1)
    let id = try #require(host.nodeID(forKey: "editor"))
    let leaves = try #require(host.tables.actionsByNodeID[id]?.editableTextLeaves)
    let first = try #require(host.session.textContentOrigin(for: leaves[0].nodeID))
    let textBaseline = try #require(host.session.lastBaseline(for: leaves[11].nodeID))
    let sendID = try #require(host.nodeID(forKey: "send"))
    let sendBaseline = try #require(host.session.lastBaseline(for: sendID))
    // The editor uses symmetric vertical insets. The last row starts 64pt above its bottom.
    let inset = first.y - editor.y
    let expected = editor.y + editor.height - inset - 64 + textBaseline
    #expect(abs(send.y + sendBaseline - expected) < 1)
  }
}
