import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Virtualized message selection")
struct VirtualTextSelectionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Pin only endpoints, copy unmounted rows, publish visible geometry and release on escape")
  @AppActor
  func crossRowCopy() async throws {
    let controller = ListController(
      count: 250, estimatedRowHeight: 24, viewportExtent: 112, overscan: 1)
    var reported = ""
    var bounds = LayoutRect.zero
    var copied = ""
    let root = List(
      count: 250, controller: controller, estimatedRowHeight: 24,
      rowCopyText: { "row-\($0)" }
    ) { index in
      Text("row-\(index)").id("r\(index)")
    }
    .textSelection(.enabled)
    .onTextSelectionChange {
      reported = $0
      bounds = $1
    }
    .onCopySelection { selection in
      copied = selection.text
      return .plainText("quote " + selection.text)
    }
    let host = await SerenaAppHost.start(root: root, width: 220, height: 112)
    try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "r0"))
    let start = SIMD2(rect.x + 0.5, rect.y + 8)
    try await host.dispatch(
      .pointer(.init(position: start, button: .primary, phase: .down)), at: 0.1)
    #expect(controller.selectionPins?.keys.count == 1)
    _ = controller.scrollTo(rowIndex: 120)
    try await host.commitAndRender(at: 0.2)
    #expect(!controller.materializedRange.contains(0))
    #expect(host.layoutRect(forKey: "r0") != nil)
    #expect(host.layoutRect(forKey: "r20") == nil)
    let last = try #require(host.layoutRect(forKey: "r122"))
    let end = SIMD2(last.x + last.width - 1, last.y + 8)
    for phase in [PointerPhase.moved, .up] {
      try await host.dispatch(.pointer(.init(position: end, button: .primary, phase: phase)))
    }
    let expected = (0...122).map { "row-\($0)" }.joined(separator: "\n")
    #expect(host.selectedReadOnlyText == expected)
    #expect(reported == expected)
    #expect(bounds.width > 0 && bounds.height > 0 && bounds.y >= 0)
    _ = controller.scrollTo(rowIndex: 210)
    try await host.commitAndRender(at: 0.4)
    #expect(controller.selectionPins?.keys.count == 2)
    #expect(host.layoutRect(forKey: "r122") != nil)
    #expect(host.layoutRect(forKey: "r121") == nil)
    try await host.dispatch(.key(.init(code: .c, modifiers: [.meta], isDown: true)))
    #expect(copied == expected)
    #expect(host.clipboard.read().plainText == "quote " + expected)
    try await host.dispatch(.key(.init(code: .escape, isDown: true)))
    #expect(controller.selectionPins == nil)
    try await host.commitAndRender(at: 0.6)
    #expect(host.layoutRect(forKey: "r0") == nil)
    #expect(host.layoutRect(forKey: "r122") == nil)
    #expect(reported.isEmpty && bounds == .zero)
  }
}
