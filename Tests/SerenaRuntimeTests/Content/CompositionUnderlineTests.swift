import SerenaCore
import SerenaLayout
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Marked text paint")
struct CompositionUnderlineTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Marked range uses a thin underline and only the active clause is thick")
  @AppActor
  func clauseGeometry() async throws {
    let session = await AppSession.start(width: 250, height: 40, preferNativeWebGPU: false)
    var node = NodeDescriptor(
      id: 1, style: CompactStyle(width: .points(250), height: .points(40)),
      text: ("かなもの", TextStyle()))
    node.editingSelections = [
      EditingSelection(
        selectionRanges: [], head: TextCaret(byteOffset: 9), markedRange: 0..<12,
        selectedInMarked: 3..<9)
    ]
    node.visual.selectionHighlightColor = .blue
    await session.commit(root: node, viewport: SIMD2(250, 40), at: 0)
    let rect = try #require(session.lastLayoutRect(for: 1))
    _ = session.resolveEditingSelection(for: &node, parentID: nil, rect: rect)
    let strokes = node.visual.imeUnderlineRects
    let thin = try #require(strokes.first { $0.height == 1 })
    let thick = try #require(strokes.first { $0.height == 2 })
    #expect(thin.x < thick.x && thin.width > thick.width)
    #expect(thin.y + thin.height == thick.y + thick.height)
    #expect(node.visual.selectionHighlightRects.isEmpty)
    #expect(node.visual.caretRects.isEmpty)
  }
}
