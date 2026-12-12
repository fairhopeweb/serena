import Observation
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class SelectionSibling {
  var title = "A"
}

@AppActor
@Suite("Pointer selection in presented text coordinates")
struct TextSelectionHitTests {
  init() { ensureTestGPUBackendRegistered() }

  private func focused<R: View>(_ view: R) async throws -> SerenaAppHost<R> {
    let host = await SerenaAppHost.start(
      root: view, width: 480, height: 300, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0)
    try #require(await host.invokeSemanticAction(.focus, on: "input"))
    try await host.commitAndRender(at: 0.1)
    return host
  }

  private func pointer<R: View>(
    _ phase: PointerPhase, at point: SIMD2<Float>, in host: SerenaAppHost<R>, clicks: Int = 1
  ) async throws {
    let event = PointerEvent(position: point, button: .primary, phase: phase, clickCount: clicks)
    try await host.dispatch(.pointer(event))
  }

  @Test("A scaled panned field survives a cached sibling update, including padding hits")
  func pannedField() async throws {
    let controller = TextFieldController(text: String(repeating: "M", count: 70))
    let sibling = SelectionSibling()
    let view = VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "field") {
        TextField("Name", controller: controller).frame(width: 224, height: 60)
          .scaleEffect(1.5, anchor: .topLeading).id("input").accessibilityLabel("Name")
      }
      ObservedSubtree(id: "sibling") {
        Text(sibling.title).id("sibling-label").frame(width: 80, height: 24)
      }
    }.id("form").accessibilityLabel("Form")
    let host = try await focused(view)
    let anchor = try #require(host.activeTextInputAnchor)
    let count = host.subtreeEvaluationCount
    sibling.title = "B"
    try await host.commitAndRender(at: 0.2)
    #expect(host.subtreeEvaluationCount == count + 1)
    let entries = await host.pipeline.hitEntries
    let leaf = try #require(entries.last { $0.nodeID == anchor.textNodeID })
    let field = try #require(entries.last { $0.nodeID == anchor.fieldNodeID })
    try #require(leaf.rect.x < field.rect.x - 80 && leaf.transform.a > 1)
    let layout = try #require(host.session.textLayout(for: leaf.nodeID))
    let a = layout.caretRect(forByteOffset: 60)
    let b = layout.caretRect(forByteOffset: 66)
    let start = leaf.transform.apply(to: leaf.rect.origin + SIMD2(a.x + 1, a.y + a.height / 2))
    let end = leaf.transform.apply(to: leaf.rect.origin + SIMD2(b.x + 1, b.y + b.height / 2))
    let padding = leaf.transform.apply(to: SIMD2(leaf.rect.x + b.x + 1, field.rect.y + 2))
    try #require(leaf.contains(start) && leaf.contains(end))
    try #require(field.contains(padding) && !leaf.contains(padding))
    try await pointer(.down, at: start, in: host)
    #expect(controller.selection == .caret(60))
    try await pointer(.moved, at: end, in: host)
    #expect(controller.selection == TextSelection(anchor: 60, head: 66))
    try await pointer(.up, at: end, in: host)
    try await pointer(.down, at: padding, in: host)
    #expect(controller.selection == .caret(66))
    try await pointer(.moved, at: start, in: host)
    #expect(controller.selection == TextSelection(anchor: 66, head: 60))
    try await pointer(.up, at: start, in: host)
    let before = await host.pipeline.framebuffer()
    try await host.commitAndRender(at: 0.3)
    let after = await host.pipeline.framebuffer()
    #expect(PixelDiff.compare(before, after, channelTolerance: 1).maxChannelDelta > 1)
    _ = try PNGCodec.validate(await host.capturePNG())
  }

  @Test("Rotation and render-only scrolling update the drag's text coordinates")
  func rotatedEditor() async throws {
    let controller = TextFieldController(text: String(repeating: "MMMMMMMM\n", count: 24))
    controller.edit.setCaret(0)
    let sibling = SelectionSibling()
    let form = VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "editor") {
        TextEditor(controller: controller).frame(width: 224, height: 120)
          .rotationEffect(.degrees(20), anchor: .topLeading).id("input").accessibilityLabel("Notes")
      }
      ObservedSubtree(id: "sibling") { Text(sibling.title).frame(width: 80, height: 24) }
    }.scaleEffect(1.25, anchor: .topLeading).id("form").accessibilityLabel("Form")
    let host = try await focused(form)
    let anchor = try #require(host.activeTextInputAnchor)
    let layout = try #require(host.session.textLayout(for: anchor.textNodeID))
    let offset = layout.caretRect(forByteOffset: 45).y
    await host.pipeline.setScrollOffset(for: anchor.fieldNodeID, offset: SIMD2(0, offset))
    try await host.renderFrame(at: 0.15)
    let count = host.subtreeEvaluationCount
    sibling.title = "B"
    try await host.commitAndRender(at: 0.2)
    #expect(host.subtreeEvaluationCount == count + 1)
    let caret = layout.caretRect(forByteOffset: 51)
    let entries = await host.pipeline.hitEntries
    let leaf = try #require(entries.last { $0.nodeID == anchor.textNodeID })
    let point = leaf.transform.apply(
      to: leaf.rect.origin + SIMD2(caret.x + 1, caret.y + caret.height / 2))
    try #require(leaf.contains(point) && leaf.transform.b != 0 && leaf.transform.a > 1)
    try await pointer(.down, at: point, in: host)
    #expect(controller.selection == .caret(51))
    await host.pipeline.setScrollOffset(for: anchor.fieldNodeID, offset: .zero)
    try await host.renderFrame(at: 0.3)
    try await pointer(.moved, at: point, in: host)
    #expect(controller.selection == TextSelection(anchor: 51, head: 6))
    try await pointer(.up, at: point, in: host)
  }

  @Test("Triple click and line drag distinguish both visual positions at the same wrap byte")
  func wrapAffinity() async throws {
    let controller = TextFieldController(text: String(repeating: "M", count: 78))
    controller.edit.setCaret(0)
    let host = try await focused(
      TextEditor(controller: controller).frame(width: 220, height: 160)
        .id("input").accessibilityLabel("Notes")
    )
    let id = try #require(host.activeTextInputAnchor).textNodeID
    let layout = try #require(host.session.textLayout(for: id))
    let origin = try #require(host.session.textContentOrigin(for: id))
    try #require(layout.lines.count > 2)
    let first = layout.lines[0].byteRange
    let second = layout.lines[1].byteRange
    try #require(first.upperBound == second.lowerBound)
    let upstream = TextCaret(byteOffset: first.upperBound, affinity: .upstream)
    let downstream = TextCaret(byteOffset: second.lowerBound)
    let last = layout.caretRect(for: upstream)
    let next = layout.caretRect(for: downstream)
    let trailing = SIMD2(last.x - 1, last.y + last.height / 2)
    let leading = SIMD2(next.x + 1, next.y + next.height / 2)
    try #require(layout.hitTestCaret(point: trailing) == upstream)
    try #require(layout.hitTestCaret(point: leading) == downstream)
    #expect(host.session.textLineRange(nodeID: id, caret: upstream) == first)
    #expect(host.session.textLineRange(nodeID: id, caret: downstream) == second)
    try await pointer(.down, at: origin + trailing, in: host, clicks: 3)
    #expect(controller.selection.range == first)
    #expect(controller.edit.caretAffinity == .upstream)
    try await pointer(.moved, at: origin + leading, in: host)
    #expect(controller.selection.range == first.lowerBound..<second.upperBound)
    try await pointer(.moved, at: origin + trailing, in: host)
    #expect(controller.selection.range == first)
    try await pointer(.up, at: origin + trailing, in: host)
    try await pointer(.down, at: origin + leading, in: host, clicks: 3)
    #expect(controller.selection.range == second)
    try await pointer(.moved, at: origin + trailing, in: host)
    #expect(
      controller.selection == TextSelection(anchor: second.upperBound, head: first.lowerBound))
    try await pointer(.up, at: origin + trailing, in: host)
  }
}
