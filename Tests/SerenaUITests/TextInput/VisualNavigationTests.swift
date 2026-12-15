import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Suite("Physical arrow keys, selection and logical clipboard order")
struct VisualNavigationTests {
  init() { ensureTestGPUBackendRegistered() }

  private func key<R: View>(
    _ code: KeyCode, _ modifiers: KeyModifiers = [], in host: SerenaAppHost<R>
  ) async throws {
    try await host.dispatch(.key(KeyEvent(code: code, modifiers: modifiers, timestamp: 0.2)))
  }

  private func focused<R: View>(_ view: R) async throws -> SerenaAppHost<R> {
    let host = await SerenaAppHost.start(
      root: view, width: 320, height: 180, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0)
    try #require(await host.invokeSemanticAction(.focus, on: "input"))
    try await host.commitAndRender(at: 0.1)
    return host
  }

  @Test("RTL arrows traverse and collapse toward the physical edge, not the lower byte")
  func hebrew() async throws {
    let controller = TextFieldController(text: "אב")
    controller.edit.setCaret(0)
    let host = try await focused(
      TextField("Name", controller: controller).id("input").accessibilityLabel("Name")
    )
    let initial = try #require(host.activeTextInputAnchor)
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(2))
    try await host.commitAndRender(at: 0.3)
    let middle = try #require(host.activeTextInputAnchor)
    #expect(middle.cursorX < initial.cursorX)
    try await key(.arrowLeft, .shift, in: host)
    #expect(controller.edit.selectedText == "ב")
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(4))
    try await key(.arrowRight, .shift, in: host)
    #expect(controller.selection == TextSelection(anchor: 4, head: 2))
    try await key(.arrowRight, in: host)
    #expect(controller.selection == .caret(2))
    try await key(.arrowRight, in: host)
    #expect(controller.selection == .caret(0))
    #expect(!controller.canUndo)
  }

  @Test("A mixed selection spans two visual fragments but copies, cuts and pastes in source order")
  func mixedClipboard() async throws {
    let source = "A אב 12 B"
    let controller = TextFieldController(text: source)
    controller.edit.setCaret(2)
    let host = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    let clipboard = MemoryClipboard()
    host.clipboard = clipboard
    let textID = try #require(host.activeTextInputAnchor).textNodeID
    for offset in [4, 6, 7, 8] {
      try await key(.arrowLeft, .shift, in: host)
      #expect(controller.selection == TextSelection(anchor: 2, head: offset))
    }
    let range = controller.selection.range
    #expect(host.semanticTree.node(forKey: "input")?.textSelection == range)
    #expect(host.session.textSelectionRects(nodeID: textID, range: range).count == 2)
    try await key(.c, .primaryEditing, in: host)
    #expect(clipboard.readPlainText() == "אב 1")
    #expect(controller.text == source)
    try await key(.x, .primaryEditing, in: host)
    #expect(controller.text == "A 2 B")
    #expect(clipboard.readPlainText() == "אב 1")
    try await key(.v, .primaryEditing, in: host)
    #expect(controller.text == source)
    try await key(.z, .primaryEditing, in: host)
    #expect(controller.text == "A 2 B")
    try await key(.z, .primaryEditing, in: host)
    #expect(controller.text == source)
    #expect(controller.edit.selectedText == "אב 1")
  }

  @Test("A soft wrap has distinct upstream and downstream carets at the same byte")
  func softWrap() async throws {
    let controller = TextFieldController(text: String(repeating: "M", count: 78))
    controller.edit.setCaret(2)
    let host = try await focused(
      TextEditor(controller: controller).frame(width: 220, height: 160)
        .id("input").accessibilityLabel("Notes")
    )
    let first = try #require(host.activeTextInputAnchor)
    let layout = try #require(host.session.textLayout(for: first.textNodeID))
    try #require(layout.lines.count > 2)
    let split = layout.lines[1].byteRange.lowerBound
    try #require(layout.lines[0].byteRange.upperBound == split)
    try await key(.arrowDown, .shift, in: host)
    #expect(controller.selection == TextSelection(anchor: 2, head: split + 2))
    try await key(.arrowUp, in: host)
    #expect(controller.selection == .caret(2))
    try await key(.end, in: host)
    #expect(controller.selection == .caret(split))
    try await host.commitAndRender(at: 0.3)
    let trailing = try #require(host.activeTextInputAnchor)
    #expect(trailing.localRect.y == first.localRect.y && trailing.cursorX > first.cursorX)
    try await key(.arrowRight, in: host)
    #expect(controller.selection == .caret(split))
    try await host.commitAndRender(at: 0.4)
    let leading = try #require(host.activeTextInputAnchor)
    #expect(leading.localRect.y > trailing.localRect.y && leading.cursorX < first.cursorX)
    try await key(.arrowRight, in: host)
    #expect(controller.selection == .caret(split + 1))
    try await key(.home, in: host)
    #expect(controller.selection == .caret(split))
    try await key(.arrowLeft, in: host)
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(split - 1))
  }

  @Test("An upstream pointer hit keeps its visual side for the following arrow key")
  func pointerAffinity() async throws {
    let controller = TextFieldController(text: "AאבB")
    let host = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    let textID = try #require(host.activeTextInputAnchor).textNodeID
    let layout = try #require(host.session.textLayout(for: textID))
    let origin = try #require(host.session.textContentOrigin(for: textID))
    let a = layout.caretRect(for: TextCaret(byteOffset: 1, affinity: .upstream))
    try #require(a.x < layout.caretRect(forByteOffset: 1).x)
    let point = origin + SIMD2(a.x - 0.5, a.y + a.height / 2)
    try await host.dispatch(.pointer(PointerEvent(position: point, button: .primary, phase: .down)))
    try await host.dispatch(.pointer(PointerEvent(position: point, button: .primary, phase: .up)))
    #expect(controller.selection == .caret(1))
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(0))
  }

  @Test("Reversing Shift movement restores the exact anchor at a split boundary")
  func reverseShift() async throws {
    let controller = TextFieldController(text: "AאבB")
    controller.edit.setSelection(.caret(1), headAffinity: .upstream)
    let host = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    try await key(.arrowRight, .shift, in: host)
    #expect(controller.selection.head == 3 && controller.edit.selectedText == "ב")
    try await key(.arrowLeft, .shift, in: host)
    #expect(controller.selection == .caret(1))
    #expect(controller.edit.caretAffinity == .upstream)
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(0))
  }

  @Test("Collapsing disjoint visual fragments can land inside a logical selection")
  func collapseFragments() {
    var edit = TextEdit(text: "AאבB", selection: .range(0..<3))
    edit.apply(.moveRight(extend: false))
    #expect(edit.selection == .caret(1))
    #expect(edit.caretAffinity == .downstream)
    edit.setSelection(.range(3..<6))
    edit.apply(.moveLeft(extend: false))
    #expect(edit.selection == .caret(5))
    #expect(edit.caretAffinity == .upstream)
  }

  @Test("Cancelling preedit restores the upstream side of a soft wrap")
  func cancelAtSplit() async throws {
    let controller = TextFieldController(text: String(repeating: "M", count: 50))
    controller.edit.setCaret(0)
    let host = try await focused(
      TextEditor(controller: controller).frame(width: 220, height: 160)
        .id("input").accessibilityLabel("Notes")
    )
    try await key(.end, in: host)
    try await host.commitAndRender(at: 0.3)
    let before = try #require(host.activeTextInputAnchor)
    let split = controller.selection.head
    try #require(split < controller.text.utf8.count && controller.edit.caretAffinity == .upstream)
    try await host.dispatch(.ime(.preedit("かな", 0..<6)), at: 0.4)
    try await host.commitAndRender(at: 0.5)
    try await host.dispatch(.ime(.cancel), at: 0.6)
    try await host.commitAndRender(at: 0.7)
    let restored = try #require(host.activeTextInputAnchor)
    #expect(before.localRect == restored.localRect)
    #expect(controller.selection == .caret(split) && controller.edit.caretAffinity == .upstream)
  }

  @Test("Pending attributed edits preserve the style boundary inside a potential ligature")
  func pendingSpans() async throws {
    var value = AttributedString("->")
    let first = value.startIndex..<value.index(afterCharacter: value.startIndex)
    value[first][FontWeightAttribute.self] = .bold
    let binding = Binding(get: { value }, set: { value = $0 })
    let host = try await focused(
      TextEditor(text: binding).id("input").accessibilityLabel("Code")
    )
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "!", timestamp: 0.15)))
    try await key(.arrowLeft, in: host)
    try await key(.arrowLeft, in: host)
    #expect(host.semanticTree.node(forKey: "input")?.textSelection == 1..<1)
    #expect(String(value.characters) == "->!")
  }

  @Test("Preferred x survives a short line and resets after horizontal movement")
  func preferredColumn() async throws {
    let controller = TextFieldController(text: "MMMMM\ni\nMMMMM")
    controller.edit.setCaret(4)
    let host = try await focused(
      TextEditor(controller: controller).id("input").accessibilityLabel("Notes")
    )
    try await key(.arrowDown, in: host)
    #expect(controller.selection == .caret(7))
    try await key(.arrowDown, in: host)
    #expect(controller.selection == .caret(12))
    try await key(.arrowLeft, in: host)
    try await key(.arrowUp, in: host)
    try await key(.arrowUp, in: host)
    #expect(controller.selection == .caret(3))
  }

  @Test("Inter's arrow ligature moves as one cell even before a new commit")
  func currentDocument() async throws {
    let controller = TextFieldController(text: "A")
    let host = try await focused(
      TextField("Code", controller: controller).id("input").accessibilityLabel("Code")
    )
    let before = await host.pipeline.framebuffer()
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "->", timestamp: 0.15)))
    #expect(controller.text == "A->")
    try await key(.arrowLeft, in: host)
    #expect(controller.selection == .caret(1))
    try await key(.arrowRight, .shift, in: host)
    #expect(controller.edit.selectedText == "->")
    try await host.commitAndRender(at: 0.3)
    let after = await host.pipeline.framebuffer()
    #expect(PixelDiff.compare(before, after, channelTolerance: 1).maxChannelDelta > 1)
    _ = try PNGCodec.validate(await host.capturePNG())
  }

  @Test("Secure field arrows follow masked bullets without exposing the plaintext to the layout")
  func maskedGraphemes() async throws {
    let controller = TextFieldController(text: "א👩🏽‍💻->")
    controller.edit.setCaret(0)
    let host = try await focused(
      SecureField("Secret", controller: controller).id("input").accessibilityLabel("Secret")
    )
    let clipboard = MemoryClipboard(initial: .plainText("keep"))
    host.clipboard = clipboard
    for prefix in ["א", "א👩🏽‍💻", "א👩🏽‍💻-"] {
      try await key(.arrowRight, .shift, in: host)
      #expect(controller.edit.selectedText == prefix)
    }
    try await key(.c, .primaryEditing, in: host)
    #expect(clipboard.readPlainText() == "keep")
    #expect(host.semanticTree.node(forKey: "input")?.textSelection == nil)
    #expect(host.semanticTree.node(forKey: "input")?.value == "••••")
  }

  @Test("Each caret moves through a shaped cluster, with independent anchors and one primary")
  func multipleCarets() async throws {
    let controller = TextFieldController(text: "->A=>")
    controller.edit.setSelections(
      SelectionSet(selections: [.caret(0), .caret(3)], primaryIndex: 1))
    let host = try await focused(
      TextEditor(controller: controller).id("input").accessibilityLabel("Code")
    )
    try await key(.arrowRight, .shift, in: host)
    #expect(controller.edit.selectedTexts == ["->", "=>"])
    #expect(controller.selection == TextSelection(anchor: 3, head: 5))
    try await key(.arrowLeft, in: host)
    #expect(controller.selections == [.caret(0), .caret(3)])
  }

  @Test("Standalone edits use visual glyph stops while deletion stays logical")
  func standalone() {
    var edit = TextEdit(text: "אב", selection: .caret(0))
    edit.apply(.moveLeft(extend: false))
    #expect(edit.selection == .caret(2))
    edit.apply(.deleteBackward)
    #expect(edit.text == "ב")
    edit = TextEdit(text: "->", selection: .caret(0))
    edit.apply(.moveRight(extend: false))
    #expect(edit.selection == .caret(2))
    edit.apply(.deleteBackward)
    #expect(edit.text == "-")
  }

  @Test("A shaped lam-alef cell spans two graphemes but provides only two arrow stops")
  func lamAlef() {
    let glyph = PositionedGlyph(
      glyphID: 1, cluster: 0, byteLength: 4, x: 0, baselineY: 14, advance: 10, fontSize: 16,
      color: .white, weight: .regular, fontStyle: .normal, direction: .rtl
    )
    let line = TextLine(
      glyphs: [glyph], byteRange: 0..<4, width: 10, ascent: 14, descent: 2, lineHeight: 16,
      baselineY: 14, baseDirection: .rtl
    )
    let layout = TextLayout(
      lines: [line], width: 10, height: 16, baseDirection: .rtl, wasTruncated: false
    )
    var edit = TextEdit(text: "لا")
    edit.moveVisually(.horizontal(right: true), extend: false, layout: layout)
    #expect(edit.selection == .caret(0))
    edit.moveVisually(.horizontal(right: false), extend: true, layout: layout)
    #expect(edit.selectedText == "لا")
  }
}

extension VisualNavigationTests {
  @Test("Crossing one RTL cell selects that character even when opposite edges share a byte")
  func singleRTLClipboard() async throws {
    let controller = TextFieldController(text: "AאB")
    controller.edit.setSelection(.caret(1), headAffinity: .upstream)
    let host = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    let clipboard = MemoryClipboard()
    host.clipboard = clipboard
    try await key(.arrowRight, .shift, in: host)
    #expect(controller.edit.selectedText == "א")
    try await key(.c, .primaryEditing, in: host)
    #expect(clipboard.readPlainText() == "א")
    try await key(.arrowRight, .shift, in: host)
    try await key(.c, .primaryEditing, in: host)
    #expect(clipboard.readPlainText() == "אB")
    try await key(.arrowLeft, .shift, in: host)
    #expect(controller.edit.selectedText == "א")
    try await key(.arrowLeft, .shift, in: host)
    #expect(controller.selection == .caret(1) && controller.edit.caretAffinity == .upstream)
  }

  @Test("Collapsed preedit at the end of a Hebrew run follows the marked trailing edge")
  func markedTrailing() async throws {
    let controller = TextFieldController(text: "AB")
    controller.edit.setCaret(1)
    let host = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    try await host.dispatch(.ime(.preedit("א", 2..<2)), at: 0.2)
    try await host.commitAndRender(at: 0.3)
    let anchor = try #require(host.activeTextInputAnchor)
    let layout = try #require(host.session.textLayout(for: anchor.textNodeID))
    let edge = layout.caretRect(for: TextCaret(byteOffset: 3, affinity: .upstream))
    #expect(anchor.cursorX == edge.x && edge.x < layout.caretRect(forByteOffset: 3).x)
  }

  @Test("Only document or geometry changes invalidate the keyboard layout")
  func cacheInvalidation() async throws {
    let controller = TextFieldController(text: String(repeating: "M", count: 75))
    controller.edit.setCaret(0)
    let host = try await focused(
      TextEditor(controller: controller).id("input").accessibilityLabel("Notes")
    )
    try await key(.arrowRight, in: host)
    let initial = try #require(host.textSelection.navigationCache)
    _ = await host.commit(at: 0.3)
    try await key(.arrowRight, in: host)
    #expect(host.textSelection.navigationCache === initial)
    try await host.dispatch(.resize(width: 220, height: 160), at: 0.4)
    _ = await host.commit(at: 0.5)
    try await key(.arrowDown, in: host)
    let resized = try #require(host.textSelection.navigationCache)
    #expect(resized !== initial)
    #expect(resized.layout.lines.count > initial.layout.lines.count)
    controller.edit.apply(.insertText("->"))
    try await key(.arrowLeft, in: host)
    #expect(host.textSelection.navigationCache !== resized)
  }

  @Test("A canonically equivalent document with different UTF-8 bytes invalidates a drag")
  func stalePointer() async throws {
    let controller = TextFieldController(text: "éabc")
    let host = try await focused(
      TextField("Name", controller: controller).id("input").accessibilityLabel("Name")
    )
    let id = try #require(host.activeTextInputAnchor).textNodeID
    let origin = try #require(host.session.textContentOrigin(for: id))
    let updated = "e\u{301}abc"
    controller.edit = TextEdit(text: updated, selection: .caret(0))
    let width = try #require(host.session.textLayout(for: id)).width
    var pointer = PointerEvent(
      position: origin + SIMD2(width + 2, 2), button: .primary, phase: .down
    )
    try await host.dispatch(.pointer(pointer), at: 0.2)
    #expect(controller.selection == .caret(updated.utf8.count))
    guard case .idle = host.textSelection.editableDragState else {
      Issue.record("An unsynchronized text leaf must not start a selection drag")
      return
    }
    pointer.phase = .up
    try await host.dispatch(.pointer(pointer), at: 0.21)
    try await host.commitAndRender(at: 0.3)
    let committed = try #require(host.session.committedText(for: id))
    #expect(committed.utf8.elementsEqual(updated.utf8))

    let layout = try #require(host.session.textLayout(for: id))
    let start = try #require(host.session.textContentOrigin(for: id))
    pointer.position = start + SIMD2(layout.caretRect(forByteOffset: 3).x, 2)
    pointer.phase = .down
    try await host.dispatch(.pointer(pointer), at: 0.4)
    #expect(controller.selection == .caret(3))
    pointer.position = start + SIMD2(layout.width + 2, 2)
    pointer.phase = .moved
    try await host.dispatch(.pointer(pointer), at: 0.5)
    pointer.phase = .up
    try await host.dispatch(.pointer(pointer), at: 0.6)
    #expect(controller.selection == TextSelection(anchor: 3, head: updated.utf8.count))
    #expect(controller.edit.selectedText == "abc")
  }

  @Test("Binding sync and text change callbacks preserve exact UTF-8 document bytes")
  func bindingIdentity() async throws {
    let composed = "éabc"
    let decomposed = "e\u{301}abc"
    var text = composed
    var changes: [[UInt8]] = []
    let binding = Binding(get: { text }, set: { text = $0 })
    let host = try await focused(
      TextField("Name", text: binding).id("input").accessibilityLabel("Name")
        .onTextChange { changes.append(Array($0.utf8)) }
    )
    let id = try #require(host.activeTextInputAnchor).textNodeID
    text = decomposed
    try await host.commitAndRender(at: 0.3)
    let committed = try #require(host.session.committedText(for: id))
    #expect(committed.utf8.elementsEqual(decomposed.utf8))
    #expect(changes.isEmpty)
    try await key(.a, .primaryEditing, in: host)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: composed, timestamp: 0.4)))
    #expect(text.utf8.elementsEqual(composed.utf8))
    #expect(changes == [Array(composed.utf8)])
  }

  @Test("An unchanged caret and byte count cannot hide a document replacement")
  func sameLengthReplacement() {
    let initial = "ée\u{301}"
    let controller = TextFieldController(text: initial)
    let before = controller.edit.snapshot()
    let updated = "e\u{301}é"
    controller.edit = TextEdit(text: updated)
    #expect(controller.text.utf8.elementsEqual(updated.utf8))
    var history = EditHistory()
    history.record(
      before: before, after: controller.edit.snapshot(), kind: .none, caretBefore: nil,
      caretAfter: nil, timestamp: nil
    )
    #expect(history.undo()?.text.utf8.elementsEqual(initial.utf8) == true)
    #expect(history.redo()?.text.utf8.elementsEqual(updated.utf8) == true)
  }

  @Test("Attributed bindings move unaffected spans to the exact replacement byte offsets")
  func attributedIdentity() async throws {
    var text = AttributedString("éabc")
    let suffix = text.index(afterCharacter: text.startIndex)..<text.endIndex
    text[suffix][FontWeightAttribute.self] = .bold
    let binding = Binding(get: { text }, set: { text = $0 })
    let host = try await focused(
      TextEditor(text: binding).id("input").accessibilityLabel("Notes")
    )
    try await key(.home, in: host)
    try await key(.arrowRight, .shift, in: host)
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "e\u{301}", timestamp: 0.3)))
    let extracted = SerenaAttributedTextCodec.extractPlainTextAndSpans(from: text)
    #expect(extracted.text.utf8.elementsEqual("e\u{301}abc".utf8))
    #expect(extracted.spans.map(\.range) == [3..<6])
  }
}
