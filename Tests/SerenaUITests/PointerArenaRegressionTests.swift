import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Pointer ownership across swipe, selection, presentation and gesture ticks")
struct PointerArenaRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func pointer(
    _ host: SerenaAppHost<some View>, _ phase: PointerPhase, _ point: SIMD2<Float>,
    at time: Double, button: PointerButton? = .primary
  ) async throws {
    let event = PointerEvent(position: point, button: button, phase: phase, clickCount: 1)
    try await host.dispatch(.pointer(event), at: time)
  }

  @AppActor
  private func row<Content: View>(
    _ content: Content, archive: @escaping @AppActor () -> Void = {}
  ) -> some View {
    content.frame(width: 280, height: 48)
      .background(Color.white)
      .id("content")
      .swipeActions(edge: .trailing, allowsFullSwipe: true) {
        Button("Archive", action: archive).id("archive").accessibilityLabel("Archive")
      }
      .id("row")
      .accessibilityLabel("Message")
  }

  @AppActor
  @Test("A swipe ends a selectable text drag at takeover, before the pointer is released")
  func swipeEndsReadOnlySelection() async throws {
    let root = row(Text("A long selectable message")).textSelection(.enabled)
    let host = await SerenaAppHost.start(root: root, width: 280, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "content"))
    let start = SIMD2(rect.x + 60, rect.y + rect.height / 2)
    let end = start - SIMD2<Float>(20, 0)
    try await pointer(host, .down, start, at: 0.1)
    #expect(host.textSelection.readOnlySelection?.isDragging == true)
    try await pointer(host, .moved, end, at: 0.2)
    #expect(host.pointerArena.state.swipeOwnerNodeID != nil)
    #expect(host.textSelection.readOnlySelection?.isDragging == false)
    try await pointer(host, .up, end, at: 0.3)
    let settled = host.textSelection.readOnlySelection
    try await pointer(host, .moved, start + SIMD2<Float>(100, 0), at: 0.4, button: nil)
    #expect(host.textSelection.readOnlySelection == settled)
  }

  @AppActor
  @Test("Hover after swiping a field cannot extend the selection")
  func swipeEndsEditableSelection() async throws {
    let controller = TextFieldController(text: "A long editable message")
    let field = TextField("Message", controller: controller).accessibilityLabel("Message")
    let host = await SerenaAppHost.start(root: row(field), width: 280, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "content"))
    let start = SIMD2(rect.x + 60, rect.y + rect.height / 2)
    let end = start - SIMD2<Float>(20, 0)
    try await pointer(host, .down, start, at: 0.1)
    #expect(host.textSelection.editableDragState != .idle)
    try await pointer(host, .moved, end, at: 0.2)
    #expect(host.pointerArena.state.swipeOwnerNodeID != nil)
    #expect(host.textSelection.editableDragState == .idle)
    try await pointer(host, .up, end, at: 0.3)
    let settled = controller.selection
    try await pointer(host, .moved, start + SIMD2<Float>(100, 0), at: 0.4, button: nil)
    #expect(controller.selection == settled)
  }

  @AppActor
  @Test("Focus loss discards a partial trackpad swipe before the next discrete scroll")
  func focusLossCancelsTrackpadSwipe() async throws {
    var archives = 0
    let root = row(Text("Message")) { archives += 1 }
    let host = await SerenaAppHost.start(root: root, width: 280, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "row"))
    let point = SIMD2(rect.x + 140, rect.y + 24)
    let begin = ScrollEvent(position: point, delta: SIMD2(120, 0), phase: .began)
    try await host.dispatch(.scroll(begin), at: 0.1)
    #expect(host.pointerArena.activeSwipeScrollNodeID != nil)
    try await host.dispatch(.focusChange(false), at: 0.2)
    #expect(host.pointerArena.activeSwipeScrollNodeID == nil)
    let wheel = ScrollEvent(position: point, delta: SIMD2(60, 0), phase: .discrete)
    try await host.dispatch(.scroll(wheel), at: 0.3)
    #expect(archives == 0)
    _ = try await host.commitAndRender(at: 0.4)
    #expect(await host.invokeSemanticAction(.press, on: "archive"))
    #expect(archives == 1)
  }

  @AppActor
  @Test("A high-priority long press recognized on tick suppresses only the held button press")
  func tickSuppressesChildPress() async throws {
    var log: [String] = []
    let root = VStack {
      Button("Open") { log.append("button") }.id("button").accessibilityLabel("Open")
    }
    .frame(width: 180, height: 60)
    .background(Color.white)
    .highPriorityGesture(LongPressGesture(minimumDuration: 0.3).onEnded { _ in log.append("hold") })
    .id("parent")
    .accessibilityLabel("Hold")
    let host = await SerenaAppHost.start(root: root, width: 180, height: 60)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "button"))
    let point = SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
    try await pointer(host, .down, point, at: 0.1)
    host.advanceGestures(at: 0.5)
    #expect(log == ["hold"])
    try await pointer(host, .up, point, at: 0.55)
    #expect(log == ["hold"])
    try await pointer(host, .down, point, at: 0.7)
    try await pointer(host, .up, point, at: 0.75)
    #expect(log == ["hold", "button"])
  }

  @AppActor
  @Test("A sheet opened after swipe capture blocks the background row's full action")
  func modalBlocksSwipeRelease() async throws {
    var presented = false
    var archives = 0
    let root = row(Text("Message")) { archives += 1 }
      .sheet(isPresented: Binding(get: { presented }, set: { presented = $0 })) {
        Button("Save") {}.id("save").accessibilityLabel("Save")
      }
    let host = await SerenaAppHost.start(root: root, width: 280, height: 200)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "row"))
    let start = SIMD2(rect.x + 240, rect.y + 24)
    let end = start - SIMD2<Float>(210, 0)
    try await pointer(host, .down, start, at: 0.1)
    try await pointer(host, .moved, end, at: 0.2)
    let owner = try #require(host.pointerArena.state.swipeOwnerNodeID)
    presented = true
    host.invalidateAllSubtrees()
    _ = try await host.commitAndRender(at: 0.3)
    #expect(host.tables.focusState.activeScopeID != nil)
    #expect(host.pointerArena.state.swipeOwnerNodeID == owner)
    try await pointer(host, .up, end, at: 0.4)
    #expect(archives == 0)
    #expect(host.pointerArena.state.swipeOwnerNodeID == nil)
  }

  @AppActor
  @Test("Swipe takeover clears active drop targets and prevents a competing drop or reorder")
  func swipePreemptsDragAndDrop() async throws {
    var log: [String] = []
    var targeting: [Bool] = []
    let content = Color.blue.draggable("message").dropDestination(
      for: String.self,
      action: { _, _ in
        log.append("drop")
        return true
      },
      isTargeted: { targeting.append($0) }
    ).reorderable(id: "item")
    let root = VStack(spacing: 0) {
      row(content) { log.append("archive") }
      Color.green.frame(width: 280, height: 48).reorderable(id: "second")
    }
    .reorderContainer { _, _ in log.append("reorder") }
    let host = await SerenaAppHost.start(root: root, width: 280, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "row"))
    let start = SIMD2(rect.x + 240, rect.y + 20)
    let end = start - SIMD2<Float>(210, 0)
    try await pointer(host, .down, start, at: 0.1)
    try await pointer(host, .moved, start + SIMD2<Float>(0, 6), at: 0.15)
    #expect(targeting == [true])
    try await pointer(host, .moved, end, at: 0.2)
    #expect(targeting == [true, false])
    guard case .idle = host.pointerArena.gestureHost.reorderDragSession else {
      Issue.record("Reorder retained ownership of the swipe")
      return
    }
    try await pointer(host, .up, end, at: 0.3)
    #expect(log == ["archive"])
  }
}
