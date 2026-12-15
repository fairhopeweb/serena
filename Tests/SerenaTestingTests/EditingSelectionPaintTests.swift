import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaText
import Testing

@testable import SerenaUI

@AppActor
@Suite("Editable selection and caret pixels")
struct EditingSelectionPaintTests {
  private func focused<Root: View>(_ field: Root) async throws -> HeadlessSession<Root> {
    let session = try await HeadlessSession(width: 320, height: 180, reducedMotion: true) {
      field
    }
    try #require(try await session.focus(id: "input"))
    try await session.settle()
    _ = try PNGCodec.validate(await session.snapPNG())
    #expect(try await session.treeJSON().contains("input"))
    return session
  }

  private func area<Root: View>(_ session: HeadlessSession<Root>) async throws -> LayoutRect {
    let anchor = try #require(session.host.activeTextInputAnchor)
    return try #require(await anchor.presented(in: session.host.pipeline)).rect
  }

  private func changes(
    _ before: RGBA8Framebuffer, _ after: RGBA8Framebuffer, inside rect: LayoutRect
  ) -> Int {
    var count = 0
    for y in 0..<before.height
    where Float(y) + 0.5 >= rect.y && Float(y) + 0.5 < rect.y + rect.height {
      for x in 0..<before.width
      where Float(x) + 0.5 >= rect.x && Float(x) + 0.5 < rect.x + rect.width {
        if before.pixel(x: x, y: y) != after.pixel(x: x, y: y) { count += 1 }
      }
    }
    return count
  }

  @Test("A soft wrap repaints both carets at the same byte and highlights both lines")
  func softWrap() async throws {
    let text = String(repeating: "M", count: 78)
    let controller = TextFieldController(text: text)
    controller.edit.setCaret(2)
    let session = try await focused(
      TextEditor(controller: controller).frame(width: 220, height: 160)
        .id("input").accessibilityLabel("Notes")
    )
    try await session.key(.end)
    let offset = controller.selection.head
    let trailing = try await area(session)
    let before = try await session.framebuffer()
    try await session.key(.arrowRight)
    let leading = try await area(session)
    let after = try await session.framebuffer()
    #expect(controller.selection.head == offset)
    #expect(leading.y > trailing.y && leading.x < trailing.x)
    #expect(changes(before, after, inside: trailing) > 8)
    #expect(changes(before, after, inside: leading) > 8)
    controller.edit.setSelection(.init(anchor: offset - 3, head: offset + 3))
    let selected = try await session.framebuffer()
    let lineOne = LayoutRect(x: trailing.x - 20, y: trailing.y, width: 16, height: trailing.height)
    let lineTwo = LayoutRect(x: leading.x + 4, y: leading.y, width: 16, height: leading.height)
    #expect(changes(after, selected, inside: lineOne) > 50)
    #expect(changes(after, selected, inside: lineTwo) > 50)
    #expect(controller.text == text)
  }

  @Test("A mixed-direction selection paints disjoint runs without shading the gap")
  func mixedDirection() async throws {
    let controller = TextFieldController(text: "A אב 12 B")
    controller.edit.setCaret(0)
    let session = try await focused(
      TextField("Mixed", controller: controller).id("input").accessibilityLabel("Mixed")
    )
    let before = try await session.framebuffer()
    controller.edit.setSelection(.init(anchor: 2, head: 8))
    let after = try await session.framebuffer()
    let leaf = try #require(session.host.activeTextInputAnchor).textNodeID
    let origin = try #require(session.host.session.textContentOrigin(for: leaf))
    let spans = session.host.session.textSelectionRects(nodeID: leaf, range: 2..<8)
    try #require(spans.count == 2)
    for var rect in spans {
      rect.x += origin.x
      rect.y += origin.y
      #expect(changes(before, after, inside: rect) > 30)
    }
    let gapStart = spans[0].x + spans[0].width + 1
    let gap = LayoutRect(
      x: origin.x + gapStart, y: origin.y, width: spans[1].x - gapStart - 1, height: spans[0].height
    )
    #expect(gap.width > 1)
    #expect(changes(before, after, inside: gap) == 0)
    #expect(controller.text == "A אב 12 B")
  }

  @Test("Moving just the IME clause repaints the active span without editing the preedit")
  func clause() async throws {
    let controller = TextFieldController(text: "start")
    let session = try await focused(
      TextField("Name", controller: controller).id("input").accessibilityLabel("Name")
    )
    try await session.host.dispatch(.ime(.preedit("にほん", 0..<3)))
    let before = try await session.framebuffer()
    let first = try await area(session)
    try await session.host.dispatch(.ime(.preedit("にほん", 3..<9)))
    let after = try await session.framebuffer()
    let second = try await area(session)
    #expect(controller.text == "startにほん")
    #expect(second.x > first.x)
    // The clause indicator occupies the baseline strip. Glyphs above it stay untouched.
    for rect in [first, second] {
      var body = rect
      body.height = max(0, rect.height - 3)
      #expect(changes(before, after, inside: body) == 0)
      #expect(changes(before, after, inside: rect) >= Int(rect.width * 0.8))
    }
  }

  @Test("Masked graphemes of different lengths paint identical caret and selection geometry")
  func secure() async throws {
    let controller = TextFieldController(text: "👩🏽‍💻ב")
    controller.edit.setCaret(0)
    let session = try await focused(
      SecureField("Secret", controller: controller).id("input").accessibilityLabel("Secret")
    )
    let before = try await session.framebuffer()
    try await session.key(.arrowRight, modifiers: .shift)
    let selected = try await session.framebuffer()
    #expect(PixelDiff.compare(before, selected).mismatchedPixels > 50)
    #expect(controller.edit.selectedText == "👩🏽‍💻")
    #expect(session.host.semanticTree.node(forKey: "input")?.textSelection == nil)
    #expect(!(try await session.treeJSON()).contains("👩🏽‍💻"))
    controller.setText("xy")
    controller.edit.setSelection(.init(anchor: 0, head: 1))
    let equivalent = try await session.framebuffer()
    #expect(PixelDiff.compare(selected, equivalent).mismatchedPixels == 0)
  }

  @Test("The full single line follows the active head and hit-tests its visible suffix")
  func longField() async throws {
    let source = String(repeating: "M", count: 80)
    let controller = TextFieldController(text: source)
    let session = try await focused(
      TextField("Name", controller: controller).frame(width: 200, height: 52)
        .id("input").accessibilityLabel("Name")
    )
    let bounds = try #require(session.host.layoutRect(forKey: "input"))
    let leaf = try #require(session.host.activeTextInputAnchor).textNodeID
    let layout = try #require(session.host.session.textLayout(for: leaf))
    #expect(!layout.wasTruncated && layout.width > bounds.width)
    let end = try await area(session)
    let before = try await session.framebuffer()
    #expect(end.x < bounds.x + bounds.width - 2)
    // The padding lies above the leaf. Its hit must still account for horizontal panning.
    try await session.click(at: SIMD2(end.x - 12, bounds.y + 4))
    #expect(controller.selection.head == source.utf8.count - 1)
    try await session.click(at: SIMD2(end.x - 12, end.y + 4))
    #expect(controller.selection.head == source.utf8.count - 1)
    try await session.key(.home)
    let start = try await area(session)
    let after = try await session.framebuffer()
    #expect(start.x > bounds.x && start.x + 100 < end.x)
    #expect(changes(before, after, inside: start) > 8)
    #expect(changes(before, after, inside: end) > 8)
    try await session.key(.end)
    #expect(try await area(session) == end)
    #expect(controller.text == source)
  }

  @Test("A lone newline remains visible when selected")
  func newline() async throws {
    let controller = TextFieldController(text: "a\nb")
    let session = try await focused(
      TextEditor(controller: controller).id("input").accessibilityLabel("Notes")
    )
    let before = try await session.framebuffer()
    controller.edit.setSelection(.init(anchor: 1, head: 2))
    let after = try await session.framebuffer()
    let leaf = try #require(session.host.activeTextInputAnchor).textNodeID
    let origin = try #require(session.host.session.textContentOrigin(for: leaf))
    var end = try #require(session.host.session.textCaretRect(nodeID: leaf, byteOffset: 1))
    end.x += origin.x
    end.y += origin.y
    end.width = 4
    #expect(changes(before, after, inside: end) > 30)
  }

  @Test("Multiline fields reveal the active head without fighting manual scrolling")
  func multilineReveal() async throws {
    let text = String(repeating: "M\n", count: 20) + "tail"
    let controller = TextFieldController(text: text)
    let session = try await focused(
      TextEditor(controller: controller, minHeight: 80).frame(width: 220, height: 98)
        .id("input").accessibilityLabel("Notes")
    )
    let bounds = try #require(session.host.layoutRect(forKey: "input"))
    let end = try await area(session)
    let initial = try #require(await session.host.scrollGeometry(forKey: "input"))
    #expect(initial.contentOffset.y > 100)
    #expect(end.y + end.height < bounds.y + bounds.height)
    let before = try await session.framebuffer()
    try await session.key(.arrowLeft)
    let after = try await session.framebuffer()
    #expect(changes(before, after, inside: end) > 8)
    await session.host.setScrollOffset(forKey: "input", offset: .zero)
    try await session.host.commitAndRender()
    let manual = try #require(await session.host.scrollGeometry(forKey: "input"))
    #expect(manual.contentOffset.y == 0)
    try await session.key(.arrowRight, modifiers: .shift)
    let selected = try #require(await session.host.scrollGeometry(forKey: "input"))
    #expect(selected.contentOffset.y == initial.contentOffset.y)
    controller.edit.setCaret(0)
    _ = try await session.framebuffer()
    let start = try #require(await session.host.scrollGeometry(forKey: "input"))
    #expect(start.contentOffset.y == 0)
  }

  @Test("Secure pointer offsets map through canceled preedit before snapping to plaintext")
  func securePreeditClick() async throws {
    let controller = TextFieldController(text: "abcd")
    controller.edit.setCaret(1)
    let session = try await focused(
      SecureField("Secret", controller: controller).id("input").accessibilityLabel("Secret")
    )
    try await session.host.dispatch(.ime(.preedit("かな", 6..<6)))
    _ = try await session.framebuffer()
    #expect(controller.text == "aかなbcd")
    let leaf = try #require(session.host.activeTextInputAnchor).textNodeID
    let origin = try #require(session.host.session.textContentOrigin(for: leaf))
    let caret = try #require(
      session.host.session.textCaretRect(nodeID: leaf, byteOffset: "••••".utf8.count))
    try await session.click(at: origin + SIMD2(caret.x, caret.y + 4))
    #expect(controller.text == "abcd")
    #expect(controller.selection.head == 2)
    #expect(!controller.edit.isComposing)
  }

  @Test("A secondary insertion point repaints independently of the primary caret")
  func secondaryCaret() async throws {
    let controller = TextFieldController(text: "abcdef")
    controller.edit.setCaret(1)
    let session = try await focused(
      TextEditor(controller: controller).id("input").accessibilityLabel("Notes")
    )
    let primary = try await area(session)
    let before = try await session.framebuffer()
    controller.edit.setSelections(.init(selections: [.caret(1), .caret(4)]))
    let after = try await session.framebuffer()
    #expect(try await area(session) == primary)
    #expect(changes(before, after, inside: primary) == 0)
    let leaf = try #require(session.host.activeTextInputAnchor).textNodeID
    let origin = try #require(session.host.session.textContentOrigin(for: leaf))
    var secondary = try #require(session.host.session.textCaretRect(nodeID: leaf, byteOffset: 4))
    secondary.x += origin.x
    secondary.y += origin.y
    #expect(changes(before, after, inside: secondary) > 8)
    #expect(controller.text == "abcdef")
  }

  @Test("An empty field paints a caret only while focused")
  func emptyField() async throws {
    let controller = TextFieldController()
    let session = try await focused(
      TextField("Empty", controller: controller).id("input").accessibilityLabel("Empty")
    )
    let caret = try await area(session)
    let focused = try await session.framebuffer()
    try #require(await session.host.invokeSemanticAction(.blur, on: "input"))
    let unfocused = try await session.framebuffer()
    #expect(changes(focused, unfocused, inside: caret) > 8)
  }
}
