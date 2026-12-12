import Observation
import SerenaA11y
import SerenaHostSPI
import SerenaUI
import Testing

@Suite("Single-selection list cursor")
@AppActor
struct ListSelectionBindingTests {
  @Observable
  @AppActor
  final class Selection {
    var row: Int?
    var item: String?
  }

  @Test func searchAfterPointerSelection() async throws {
    ensureTestGPUBackendRegistered()
    let selection = Selection()
    let binding = Bindable(selection)
    let controller = ListController(count: 200_000, estimatedRowHeight: 32)
    let root = List(
      count: controller.count, controller: controller, estimatedRowHeight: 32,
      selection: binding.row
    ) { index in
      Text("Row \(index)")
    }
    .frame(width: 240, height: 160).id("results")
    let host = await SerenaAppHost.start(root: root, width: 240, height: 160)
    _ = try await host.commitAndRender(at: 0)
    for phase in [PointerPhase.down, .up] {
      let event = PointerEvent(position: [20, 48], button: .primary, phase: phase, timestamp: 0.1)
      try await host.dispatch(.pointer(event), at: 0.1)
    }
    #expect(selection.row == 1)
    selection.row = 150_000
    controller.scrollTo(rowIndex: 150_000)
    _ = try await host.commitAndRender(at: 0.2)
    #expect(await host.invokeSemanticAction(.focus, on: "results"))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.3)), at: 0.3)
    #expect(selection.row == 150_001)
    selection.row = nil
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.4)), at: 0.4)
    #expect(selection.row == 0)
  }

  @Test func collectionActivatesAndNavigatesPastTheMultiSelectionLimit() async throws {
    ensureTestGPUBackendRegistered()
    let selection = Selection()
    let binding = Bindable(selection)
    let root = List(
      10..<200_010, id: \.self, selection: binding.row, estimatedRowHeight: 32,
      onActivate: { selection.item = "Activated \($0)" }
    ) { value in Text("Row \(value)") }
    .frame(width: 240, height: 160).id("items")
    let host = await SerenaAppHost.start(root: root, width: 240, height: 160)
    _ = try await host.commitAndRender(at: 0)
    for phase in [PointerPhase.down, .up] {
      let event = PointerEvent(position: [20, 48], button: .primary, phase: phase, timestamp: 0.1)
      try await host.dispatch(.pointer(event), at: 0.1)
    }
    #expect(selection.row == 11)
    #expect(await host.invokeSemanticAction(.focus, on: "items"))
    selection.row = 150_000
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.2)), at: 0.2)
    #expect(selection.item == "Activated 150000")
    selection.row = 170_000
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.3)), at: 0.3)
    #expect(selection.row == 170_001)
  }

  @Test func collectionFollowsBoundIdentifier() async throws {
    ensureTestGPUBackendRegistered()
    let selection = Selection()
    let binding = Bindable(selection)
    let root = List(["a", "b", "c", "d"], id: \.self, selection: binding.item) { Text($0) }
      .frame(width: 240, height: 160).id("items")
    let host = await SerenaAppHost.start(root: root, width: 240, height: 160)
    _ = try await host.commitAndRender(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "items"))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
    #expect(selection.item == "a")
    selection.item = "d"
    try await host.dispatch(.key(KeyEvent(code: .arrowUp, timestamp: 0.2)), at: 0.2)
    #expect(selection.item == "c")
  }
}
