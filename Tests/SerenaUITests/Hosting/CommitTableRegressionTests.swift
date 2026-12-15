import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
private final class EditProbe {
  var read: () -> String? = { nil }
  var values: [String?] = []
}

private struct SwipeRow: View {
  let archive: @AppActor () -> Void

  var body: some View {
    Text("Message")
      .frame(width: 280, height: 48)
      .background(Color.white)
      .id("message")
      .swipeActions(edge: .trailing, allowsFullSwipe: true) {
        Button("Archive", action: archive).id("archive").accessibilityLabel("Archive")
      }
      .id("row")
      .accessibilityLabel("Message")
  }
}

@Suite("Commit table, selection, pointer and lazy patch regressions")
struct CommitTableRegressionTests {
  @AppActor
  @Test("Text callbacks can read the just-published semantic tree for key, IME and setValue")
  func reentrantSemanticRead() async throws {
    let probe = EditProbe()
    let field = TextField("Name", controller: TextFieldController())
      .id("name")
      .accessibilityLabel("Name")
      .onTextChange { _ in probe.values.append(probe.read()) }
    let host = await SerenaAppHost.start(root: field, width: 240, height: 60)
    probe.read = { [weak host] in host?.semanticTree.node(forKey: "name")?.value }
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    try await host.dispatch(.key(KeyEvent(code: .unknown, text: "A")), at: 0.1)
    try await host.dispatch(.ime(.commit("B")), at: 0.2)
    #expect(await host.invokeSemanticAction(.setValue, on: "name", value: "C"))
    #expect(probe.values == ["A", "AB", "C"])
  }

  @AppActor
  @Test("A secure field's semantic value stays masked inside onTextChange")
  func secureSemanticRead() async {
    let probe = EditProbe()
    let field = SecureField("Password", controller: TextFieldController())
      .id("secret")
      .accessibilityLabel("Password")
      .onTextChange { _ in probe.values.append(probe.read()) }
    let host = await SerenaAppHost.start(root: field, width: 240, height: 60)
    probe.read = { [weak host] in host?.semanticTree.node(forKey: "secret")?.value }
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.setValue, on: "secret", value: "abc"))
    #expect(probe.values == ["•••"])
  }

  @AppActor
  @Test("An in-flight full swipe resolves the current row action after the render-side pick")
  func swipeUsesLiveHandler() async throws {
    var log: [String] = []
    let host = await SerenaAppHost.start(
      root: SwipeRow { log.append("stale") }, width: 280, height: 100
    )
    _ = try await host.commitAndRender(at: 0)
    let rect = try #require(host.layoutRect(forKey: "row"))
    let swipe = ScrollEvent(
      position: SIMD2(rect.x + 140, rect.y + 24), delta: SIMD2(250, 0), phase: .discrete
    )
    // Start synchronously through the first actor hop; rebuild before the pick can resume.
    let dispatch = Task.immediate { @AppActor in
      try await host.dispatch(.scroll(swipe), at: 0.1)
    }
    host.root = SwipeRow { log.append("current") }
    _ = host.buildSceneCommit(at: 0.2)
    try await dispatch.value
    #expect(log == ["current"])
  }

  @AppActor
  @Test(
    "A drag falling back to live hit entries requires a current field with the same bytes",
    arguments: ["message", "messagE", "message!", nil] as [String?])
  func editableDragUsesLiveController(replacement: String?) async throws {
    let initial = TextFieldController(text: "message")
    let current = TextFieldController(text: replacement ?? "message")
    let field = TextField("Message", controller: initial).id("field").accessibilityLabel("Message")
    let host = await SerenaAppHost.start(root: field, width: 240, height: 60)
    _ = try await host.commitAndRender(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "field"))
    let id = try #require(host.nodeID(forKey: "field"))
    let textID = try #require(host.tables.actionsByNodeID[id]?.editableTextLeaves.first?.nodeID)
    host.textSelection.editableDragState = .active(
      fieldNodeID: id, textNodeID: textID, windowToLayout: .identity,
      granularity: .character(anchor: 0)
    )
    let move = PointerEvent(position: SIMD2(300, 25), button: .primary, phase: .moved)
    let drag = Task.immediate { @AppActor in
      try await host.dispatch(.pointer(move), at: 0.1)
    }
    if replacement == nil {
      host.tables.actionsByNodeID[id] = nil
    } else {
      host.tables.actionsByNodeID[id]?.textFieldBinding?.editBinding = .init(
        controller: current, onChange: nil
      )
    }
    try await drag.value
    #expect(initial.selection.range.isEmpty)
    if replacement == "message" {
      #expect(current.selection.range == 0..<7)
    } else {
      #expect(current.selection.range.isEmpty)
      #expect(host.textSelection.editableDragState == .idle)
    }
  }

  @AppActor
  @Test("A read-only drag cannot restart after cancellation while fetching hit entries")
  func cancelledReadOnlyDragStaysCancelled() async throws {
    let text = Text("message").id("message").textSelection(.enabled)
    let host = await SerenaAppHost.start(root: text, width: 240, height: 60)
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.tables.orderedSelectableTextNodeIDs.first)
    let anchor = ReadOnlyTextSelectionAnchor(nodeID: id, byteOffset: 0)
    host.textSelection.readOnlySelection = ReadOnlyTextSelectionState(
      anchor: anchor, focus: anchor, isDragging: true, granularity: .character(anchor: 0),
      downPosition: .zero, didDrag: false
    )
    let move = PointerEvent(position: SIMD2(300, 25), button: .primary, phase: .moved)
    let drag = Task.immediate { @AppActor in
      await host.textSelection.handleReadOnlyPointerMove(
        move, hits: [], tables: host.tables, accentColor: .blue, session: host.session,
        markHighlightChanged: {}
      )
    }
    host.textSelection.cancelAllDrags()
    await drag.value
    #expect(host.textSelection.readOnlySelection?.isDragging == false)
    #expect(host.textSelection.readOnlySelection?.focus == anchor)
  }

  @AppActor
  @Test("Window queries and off-surface pointer events leave a lazy semantic snapshot pending")
  func noTargetsDoNotMaterializeSemantics() async throws {
    let host = await SerenaAppHost.start(root: Text("Idle").id("idle"), width: 100, height: 30)
    _ = try await host.commitAndRender(at: 0)
    #expect(host.tables.semanticTreeNeedsRebuild)
    #expect(host.windowDragRegions().isEmpty)
    #expect(host.activeCursorStyle == .default)
    #expect(host.effectiveHits(from: []).isEmpty)
    for phase: PointerPhase in [.moved, .down, .up] {
      let event = PointerEvent(position: SIMD2(-50, -50), button: .primary, phase: phase)
      try await host.dispatch(.pointer(event), at: 0.1)
    }
    #expect(host.tables.semanticTreeNeedsRebuild)
    #expect(host.semanticTree.node(forKey: "idle") != nil)
  }

  @AppActor
  @Test("Virtual scroll sync uses the current handler when its snapshot suspends")
  func virtualScrollUsesLiveHandler() async throws {
    var log: [String] = []
    let list = List(
      count: 100, estimatedRowHeight: 24, overscan: 4, scrollOffset: 0,
      onScroll: { _ in log.append("stale") }
    ) { index in
      Box().frame(width: 200, height: 24).id("row-\(index)")
    }
    .frame(width: 200, height: 240)
    .id("items")
    .accessibilityLabel("Items")
    let host = await SerenaAppHost.start(root: list, width: 200, height: 240)
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "items"))
    await host.session.setScrollOffset(for: id, offset: SIMD2(0, 48), animated: false)
    let sync = Task.immediate { @AppActor in await host.syncVirtualScrollOffsetsIfNeeded() }
    host.tables.actionsByNodeID[id]?.onVirtualScroll = { _ in log.append("current") }
    await sync.value
    #expect(log == ["current"])
  }

  @AppActor
  @Test("A scroll geometry request does not write to a detached position binding")
  func syncUserScrollUsesLiveBinding() async throws {
    var initial = ScrollPosition()
    var current = ScrollPosition()
    let scroll = ScrollView {
      Box().frame(width: 200, height: 800)
    }
    .frame(width: 200, height: 200)
    .id("scroll")
    .accessibilityLabel("Scroll")
    .scrollPosition(Binding(get: { initial }, set: { initial = $0 }))
    let host = await SerenaAppHost.start(root: scroll, width: 200, height: 200)
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "scroll"))
    await host.session.setScrollOffset(for: id, offset: SIMD2(0, 48), animated: false)
    let sync = Task.immediate { @AppActor in await host.syncUserScrollPosition(for: id) }
    host.subtreeCache.scrollHost.scrollRegistrations[id]?.positionBinding = Binding(
      get: { current }, set: { current = $0 }
    )
    await sync.value
    #expect(!initial.isPositionedByUser)
    #expect(current.isPositionedByUser)
    #expect(current.point?.y == 48)
  }

  @AppActor
  @Test("Ignored momentum terminals cannot snap a new drag in a paged scroll view")
  func ignoredMomentumDoesNotSnap() async throws {
    let pages = ScrollView {
      ForEach(0..<8, id: \.self) { index in
        Box().frame(width: 240, height: 100).id("page-\(index)")
      }
    }
    .frame(width: 240, height: 200)
    .id("pages")
    .accessibilityLabel("Pages")
    .scrollTargetBehavior(.paging)
    let host = await SerenaAppHost.start(root: pages, width: 240, height: 200)
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "pages"))
    let point = SIMD2<Float>(60, 60)
    let begin = ScrollEvent(
      position: point, delta: SIMD2(0, 70), phase: .began, hasNativePhases: true
    )
    try await host.dispatch(.scroll(begin), at: 0.1)
    let before = try #require(await host.pipeline.scrollOffset(for: id))
    #expect(before.y > 0)
    _ = host.consumeNeedsPresent()
    for phase: ScrollMomentumPhase in [.ended, .cancelled] {
      let terminal = ScrollEvent(
        position: point, delta: .zero, phase: .momentum, momentumPhase: phase,
        hasNativePhases: true
      )
      try await host.dispatch(.scroll(terminal), at: 0.2)
      #expect(!host.needsPresent)
    }
    _ = try await host.renderFrame(at: 0.3)
    #expect(await host.pipeline.scrollOffset(for: id) == before)
  }

  @AppActor
  @Test("Armed drags resolve the current producer when crossing the movement threshold")
  func dragUsesLiveProducer() async throws {
    let source = Box().frame(width: 100, height: 60).background(Color.white)
      .draggable("stale").id("source").accessibilityLabel("Source")
    let host = await SerenaAppHost.start(root: source, width: 100, height: 60)
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "source"))
    let down = PointerEvent(position: SIMD2(20, 20), button: .primary, phase: .down)
    try await host.dispatch(.pointer(down), at: 0.1)
    host.tables.actionsByNodeID[id]?.draggable = DraggableSpec(produce: { "current" })
    let move = PointerEvent(position: SIMD2(30, 20), button: .primary, phase: .moved)
    try await host.dispatch(.pointer(move), at: 0.2)
    guard case .dragging(_, let payload, _) = host.pointerArena.gestureHost.dragDropSession else {
      Issue.record("The drag did not cross its threshold")
      return
    }
    #expect(payload.value as? String == "current")
  }

  @AppActor
  @Test("Pointer pruning keeps active capabilities and drops disabled or missing ones")
  func pruneActiveCapabilities() {
    let arena = PointerArena()
    let id = NodeID(7)
    let removed = NodeID(9)
    var action = ActionRecord(nodeID: id, key: nil, disabled: false, scrollEnabled: false)
    action.onPointer = { _, _ in }
    action.onSwipePointer = { _, _ in true }
    action.multiTap = MultiTapHandler(count: 2, action: {})
    arena.state.pointerCaptureNodeID = id
    arena.state.swipeCandidates = [id, removed]
    arena.state.tapTrackerByNodeID[id] = .init(count: 1, lastTimestamp: 0.1)
    arena.prune(keeping: [id], actions: [id: action])
    #expect(arena.state.pointerCaptureNodeID == id)
    #expect(arena.state.swipeCandidates == [id])
    #expect(arena.state.tapTrackerByNodeID[id]?.count == 1)
    action.disabled = true
    arena.prune(keeping: [id], actions: [id: action])
    #expect(arena.state.pointerCaptureNodeID == nil)
    #expect(arena.state.swipeCandidates.isEmpty)
    #expect(arena.state.tapTrackerByNodeID.isEmpty)
  }

  @Test("Explicit defaults clear lazy style groups without mutating shared values")
  func resetLazyStyleFields() {
    var base = StylePatch(id: "stable", disabled: true, onIncrement: {})
    base.layout.width = .points(96)
    base.visual.opacity = 0.25
    base.fontSize = 16
    base.assigned.formUnion([.width, .opacity, .fontSize])
    let reset = StylePatch(assigned: [.width, .opacity, .fontSize, .disabled, .onIncrement])
    var combined = StylePatch()
    combined.formMerge(with: reset)
    let result = base.merged(with: combined)
    #expect(result.layout.width == CompactStyle().width)
    #expect(result.visual.opacity == NodeVisual.empty.opacity)
    #expect(result.fontSize == nil)
    #expect(!result.disabled)
    #expect(result.onIncrement == nil)
    #expect(result.id == "stable")
    #expect(base.layout.width == .points(96))
    #expect(base.visual.opacity == 0.25)
    #expect(base.fontSize == 16)
    #expect(base.disabled)
    #expect(base.onIncrement != nil)
  }
}
