import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

@Observable
@AppActor
final class WorkspaceModel {
  var selected = "A"
  var order = ["A", "B", "C"]
  var moves: [Int] = []
  var inspector = true
  var active: String? = "Leaf"
  var open = Set<String>()
  var appeared: [String] = []
  var disappeared: [String] = []
  var position = ScrollPosition()
  var presses: [String] = []

  func move(_ source: [Int], _ destination: Int) {
    moves = source + [destination]
    guard let index = source.first else { return }
    let page = order.remove(at: index)
    order.insert(page, at: destination > index ? destination - 1 : destination)
  }
}

private struct WorkspacePage: View {
  @Bindable var model: WorkspaceModel
  let name: String
  @State private var count = 0

  var body: some View {
    VStack(spacing: 0) {
      Button("Increment") {
        model.presses.append(name)
        count += 1
      }
      .keyboardShortcut("k")
      .id("increment-\(name)")
      Text("\(name):\(count)").id("count-\(name)")
      NativeSurfaceView(semanticLabel: "Surface \(name)")
        .frame(width: 60, height: 40)
        .onAppear { model.appeared.append(name) }
        .onDisappear { model.disappeared.append(name) }
      if name == "A" {
        ScrollView(.vertical) {
          Box().frame(width: 120, height: 800)
        }
        .frame(width: 120, height: 120)
        .id("page-scroll")
        .scrollPosition($model.position)
      }
    }
    .fillCrossAxis()
  }
}

private struct WorkspaceTabs: View {
  @Bindable var model: WorkspaceModel
  var retention: TabRetention = .keepAlive
  var floating = false

  var body: some View {
    ObservedSubtree(id: "workspace") {
      TabView(selection: $model.selected, retention: retention, onMove: model.move) {
        ForEach(model.order, id: \.self) { name in
          Tab("Page \(name)", value: name) {
            ObservedSubtree(id: "content-\(name)") {
              WorkspacePage(model: model, name: name)
            }
          }
          .id("tab-\(name)")
        }
      }
      .tabBarGlass(.regular.interactive(), floating: floating)
      .frame(width: 540, height: 300)
    }
  }
}

private struct WorkspaceOutline: View {
  struct Item: Identifiable {
    let id: String
    var children: [Item]?
  }

  @Bindable var model: WorkspaceModel

  var body: some View {
    let group = Item(id: "Group", children: [Item(id: "Other"), Item(id: "Leaf")])
    let items = [Item(id: "Root", children: [group]), Item(id: "Last")]
    SidebarOutline(items, children: \.children, selection: $model.active, expanded: $model.open) {
      Text($0.id)
    }
    .frame(width: 240)
  }
}

@AppActor
func mouse<Root: View>(
  _ host: SerenaAppHost<Root>, _ phase: PointerPhase, _ point: SIMD2<Float>, _ time: Double
) async throws {
  try await host.dispatch(
    .pointer(PointerEvent(position: point, button: .primary, phase: phase, timestamp: time)),
    at: time
  )
}

@AppActor
func center<Root: View>(
  _ host: SerenaAppHost<Root>, _ key: String
) throws -> SIMD2<Float> {
  let rect = try #require(host.layoutRect(forKey: key))
  return SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
}

@AppActor
func drag<Root: View>(
  _ host: SerenaAppHost<Root>, from start: SIMD2<Float>, by delta: SIMD2<Float>, at time: Double
) async throws {
  try await mouse(host, .down, start, time)
  try await mouse(host, .moved, start + delta / 2, time + 0.01)
  _ = try await host.commitAndRender(at: time + 0.02)
  try await mouse(host, .moved, start + delta, time + 0.03)
  try await mouse(host, .up, start + delta, time + 0.04)
  _ = try await host.commitAndRender(at: time + 0.05)
}

@Suite("Workspace panes, tab retention and outlines")
struct WorkspacePaneTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("VSplitView drags in Y, clamps both sides, and keeps clipped panes separate")
  @AppActor
  func split() async throws {
    let host = await SerenaAppHost.start(
      root: VSplitView(min: 60, ideal: 125, max: 225) {
        Color.blue
        Color.red
      }
      .frame(width: 400, height: 300),
      width: 400, height: 300
    )
    _ = try await host.commitAndRender(at: 0)
    #expect(host.layoutRect(forKey: "vsplit.top")?.height == 125)
    #expect(host.layoutRect(forKey: "vsplit.bottom")?.height == 174)
    let first = try center(host, "vsplit.divider")
    try await drag(host, from: first, by: SIMD2(75, 150), at: 0.1)
    #expect(host.layoutRect(forKey: "vsplit.top")?.height == 225)
    let next = try center(host, "vsplit.divider")
    try await drag(host, from: next, by: SIMD2(0, -200), at: 0.2)
    #expect(host.layoutRect(forKey: "vsplit.top")?.height == 60)
    #expect(host.layoutRect(forKey: "vsplit.bottom")?.height == 239)
  }

  @Test("Inspector resizes from its trailing edge and restores the dragged width on reopen")
  @AppActor
  func inspector() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: Color.blue.frame(width: 800, height: 400).id("main")
        .inspector(isPresented: Bindable(model).inspector) {
          Text("Inspector").inspectorColumnWidth(min: 120, ideal: 200, max: 320)
        },
      width: 800, height: 400
    )
    _ = try await host.commitAndRender(at: 0)
    let divider = try center(host, "main.inspector.divider")
    try await drag(host, from: divider, by: SIMD2(-90, 10), at: 0.1)
    #expect(host.layoutRect(forKey: "main.inspector")?.width == 290)
    model.inspector = false
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.layoutRect(forKey: "main.inspector.divider") == nil)
    model.inspector = true
    _ = try await host.commitAndRender(at: 0.3)
    #expect(host.layoutRect(forKey: "main.inspector")?.width == 290)
  }

  @Test("Inactive pages retain state, scroll and mount identity while excluded from input")
  @AppActor
  func retention() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(root: WorkspaceTabs(model: model), width: 540, height: 300)
    _ = try await host.commitAndRender(at: 0)
    let surface = try #require(host.nativeSurfacePlacements.first(where: { !$0.isHidden })?.id)
    #expect(host.nativeSurfacePlacements.count == 3)
    #expect(host.nativeSurfacePlacements.filter(\.isHidden).count == 2)
    #expect(host.semanticTree.node(forKey: "increment-C") == nil)
    #expect(await host.invokeSemanticAction(.press, on: "increment-A"))
    #expect(await host.invokeSemanticAction(.focus, on: "increment-A"))
    let focused = try #require(host.focusedNodeID)
    let scroll = try #require(host.nodeID(forKey: "page-scroll"))
    model.position.scrollTo(y: 182)
    _ = try await host.commitAndRender(at: 0.1)
    #expect(await host.pipeline.scrollOffset(for: scroll)?.y == 182)
    model.selected = "B"
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.focusedNodeID != focused)
    #expect(host.semanticTree.node(for: focused) == nil)
    #expect(host.nodeID(forKey: "increment-A") == nil)
    #expect(host.nativeSurfacePlacements.first { $0.id == surface }?.isHidden == true)
    #expect(host.nativeSurfacePlacements.filter(\.isEffectivelyVisible).count == 1)
    #expect(await host.pipeline.scrollOffset(for: scroll)?.y == 182)
    try await host.dispatch(.key(.init(code: .k, modifiers: .meta, isDown: true, timestamp: 0.3)))
    #expect(model.presses == ["A", "B"])
    let point = try center(host, "increment-B")
    try await mouse(host, .down, point, 0.31)
    try await mouse(host, .up, point, 0.32)
    #expect(model.presses == ["A", "B", "B"])
    model.selected = "A"
    _ = try await host.commitAndRender(at: 0.4)
    #expect(host.semanticTree.node(forKey: "count-A")?.label == "A:1")
    #expect(host.nativeSurfacePlacements.first { $0.id == surface }?.isHidden == false)
    #expect(host.nodeID(forKey: "page-scroll") == scroll)
    #expect(await host.pipeline.scrollOffset(for: scroll)?.y == 182)
    #expect(model.position.point?.y == 182)
    #expect(model.appeared.sorted() == ["A", "B", "C"])
    #expect(model.disappeared.isEmpty)
    model.order.removeLast()
    _ = try await host.commitAndRender(at: 0.5)
    #expect(model.disappeared == ["C"])
    #expect(host.nativeSurfacePlacements.count == 2)
  }
}

extension WorkspacePaneTests {
  @Test("Glass tab drag preserves selected page identity, visible state and surface IDs")
  @AppActor
  func tabReorder() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: WorkspaceTabs(model: model, floating: true), width: 540, height: 300)
    _ = try await host.commitAndRender(at: 0)
    let surface = try #require(host.nativeSurfacePlacements.first(where: { !$0.isHidden })?.id)
    #expect(await host.invokeSemanticAction(.press, on: "increment-A"))
    let first = try center(host, "tab-A")
    let content = try #require(host.layoutRect(forKey: "increment-A"))
    #expect(content.y < first.y)
    let descriptor = host.lowerDescriptor()
    func frontControls(_ node: NodeDescriptor) -> Int {
      node.children.reduce(node.visual.isFrontChrome ? 1 : 0) { $0 + frontControls($1) }
    }
    #expect(frontControls(descriptor) == 3)
    let last = try center(host, "tab-C")
    try await drag(host, from: first, by: last - first + SIMD2(10, 0), at: 0.1)
    #expect(model.moves == [0, 3])
    #expect(model.order == ["B", "C", "A"])
    #expect(model.selected == "A")
    #expect(host.semanticTree.node(forKey: "count-A")?.label == "A:1")
    #expect(host.nativeSurfacePlacements.first(where: { !$0.isHidden })?.id == surface)
    #expect(model.disappeared.isEmpty)
    #expect(model.appeared.count == 3)
    let start = try center(host, "tab-A")
    try await mouse(host, .down, start, 0.2)
    try await mouse(host, .moved, first, 0.21)
    model.order = ["B", "A", "C"]
    _ = try await host.commitAndRender(at: 0.22)
    try await mouse(host, .up, first - SIMD2(10, 0), 0.23)
    #expect(model.moves == [1, 0])
    #expect(model.order == ["A", "B", "C"])
  }

  @Test("Horizontal reorder accounts for viewport scroll and ignores a vertical drag")
  @AppActor
  func scrolledReorder() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: ScrollView(.horizontal) {
        HStack(spacing: 0) {
          ForEach(0..<6, id: \.self) { i in
            Color.blue.frame(width: 100, height: 40).reorderable(id: i)
          }
        }
        .frame(width: 600, height: 40)
        .reorderContainer(axis: .horizontal) { source, dest in model.moves = source + [dest] }
      }
      .frame(width: 300, height: 40).id("tabs-scroll"),
      width: 300, height: 60
    )
    _ = try await host.commitAndRender(at: 0)
    await host.setScrollOffset(forKey: "tabs-scroll", offset: SIMD2(200, 0))
    try await drag(host, from: SIMD2(45, 20), by: SIMD2(0, 80), at: 0.1)
    #expect(model.moves.isEmpty)
    try await drag(host, from: SIMD2(45, 20), by: SIMD2(220, 0), at: 0.2)
    #expect(model.moves == [2, 5])
  }

  @Test("Default tab retention unmounts inactive pages and releases their state")
  @AppActor
  func activeOnly() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: WorkspaceTabs(model: model, retention: .activeOnly), width: 540, height: 300
    )
    _ = try await host.commitAndRender(at: 0)
    #expect(host.nativeSurfacePlacements.count == 1)
    #expect(await host.invokeSemanticAction(.press, on: "increment-A"))
    model.selected = "B"
    _ = try await host.commitAndRender(at: 0.1)
    model.selected = "A"
    _ = try await host.commitAndRender(at: 0.2)
    #expect(model.appeared == ["A", "B", "A"])
    #expect(model.disappeared == ["A", "B"])
    #expect(host.semanticTree.node(forKey: "count-A")?.label == "A:0")
  }

  @Test("Arrow keys reveal a nested pinned selection, move focus and fold to one stand-in")
  @AppActor
  func sidebar() async throws {
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: WorkspaceOutline(model: model), width: 260, height: 280
    )
    _ = try await host.commitAndRender(at: 0)
    let key = "sidebar.row.Leaf"
    let pinned = try #require(host.semanticTree.node(forKey: key))
    #expect(pinned.states.contains(.selected))
    #expect(pinned.value == "Pinned selection")
    #expect(host.semanticTree.node(forKey: "sidebar.row.Group") == nil)
    #expect(await host.invokeSemanticAction(.focus, on: key))
    func send(_ code: KeyCode, _ time: Double) async throws {
      try await host.dispatch(.key(.init(code: code, isDown: true, timestamp: time)), at: time)
      _ = try await host.commitAndRender(at: time + 0.01)
    }
    try await send(.arrowRight, 0.1)
    #expect(model.open == ["Root", "Group"])
    #expect(host.semanticTree.node(forKey: key)?.id == pinned.id)
    #expect(host.semanticTree.node(forKey: key)?.value != "Pinned selection")
    try await send(.arrowLeft, 0.2)
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "sidebar.row.Group")?.id)
    try await send(.arrowLeft, 0.3)
    #expect(model.open == ["Root"])
    #expect(host.semanticTree.node(forKey: "sidebar.row.Other") == nil)
    #expect(host.semanticTree.node(forKey: key)?.value == "Pinned selection")
    try await send(.arrowDown, 0.4)
    #expect(host.focusedNodeID == pinned.id)
    try await send(.arrowDown, 0.5)
    #expect(model.active == "Last")
    #expect(host.semanticTree.node(forKey: key) == nil)
    try await send(.arrowUp, 0.6)
    try await send(.arrowRight, 0.7)
    try await send(.arrowRight, 0.8)
    #expect(model.active == "Other")
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "sidebar.row.Other")?.id)
  }
}

extension WorkspacePaneTests {
  @Test("Switching focus on native child surfaces invalidates stale and hidden focus requests")
  @AppActor
  func nativeFocus() async throws {
    let model = WorkspaceModel()
    let first = PageDriver()
    let second = PageDriver()
    let host = await SerenaAppHost.start(
      root: TabView(selection: Bindable(model).selected, retention: .keepAlive) {
        Tab("One", value: "A") { PageRepresentable(driver: first).frame(width: 100, height: 80) }
        Tab("Two", value: "B") { PageRepresentable(driver: second).frame(width: 100, height: 80) }
      }
      .frame(width: 360, height: 200), width: 360, height: 200
    )
    let reconciler = NativeSurfaceReconciler()
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)
    _ = await host.commit()
    reconciler.reconcile(host.nativeSurfacePlacements)
    let one = try #require(first.contexts.withLock { $0.first })
    let two = try #require(second.contexts.withLock { $0.first })
    #expect(first.focus.withLock { $0 } == [true])
    #expect(second.focus.withLock { $0 }.isEmpty)
    one.requestFocus()
    two.requestFocus()
    model.selected = "B"
    _ = await host.commit()
    two.requestFocus()
    reconciler.reconcile(host.nativeSurfacePlacements)
    #expect(first.focus.withLock { $0 } == [true, false])
    #expect(second.focus.withLock { $0 } == [true])
    one.requestFocus()
    model.selected = "A"
    _ = await host.commit()
    reconciler.reconcile(host.nativeSurfacePlacements)
    #expect(first.focus.withLock { $0 } == [true, false])
    #expect(second.focus.withLock { $0 } == [true, false])
    #expect(first.hidden.withLock { $0 } == [false, true, false])
    #expect(second.hidden.withLock { $0 } == [true, false, true])
    #expect(first.contexts.withLock { $0.count } == 1)
    #expect(second.contexts.withLock { $0.count } == 1)
    #expect(reconciler.activeSurfaceCount == 2)
    host.teardownNativeSurfaces()
    #expect(first.destroyed.withLock { $0 } == 1)
    #expect(second.destroyed.withLock { $0 } == 1)
    #expect(reconciler.activeSurfaceCount == 0)
  }
}

extension WorkspacePaneTests {
  @Test("Vertical split follows live resize and sanitizes non-finite preferences")
  @AppActor
  func resize() async throws {
    let host = await SerenaAppHost.start(
      root: VSplitView(min: .nan, ideal: .infinity, max: -.infinity) {
        Color.red
      } bottom: {
        Color.blue
      }
      .id("height"),
      width: 400, height: 300
    )
    _ = try await host.commitAndRender(at: 0)
    let divider = try center(host, "height.divider")
    #expect(abs(divider.y - 150) <= 1)
    try await drag(host, from: divider, by: SIMD2(0, 50), at: 0.1)
    let dragged = try #require(host.layoutRect(forKey: "height.top")?.height)
    #expect(abs(dragged - 200) <= 1)
    try await host.dispatch(.resize(width: 340, height: 80), at: 0.2)
    _ = try await host.commitAndRender(at: 0.21)
    let upper = try #require(host.layoutRect(forKey: "height.top"))
    let lower = try #require(host.layoutRect(forKey: "height.bottom"))
    #expect(upper.height > 0 && lower.height > 0)
    #expect(abs(upper.height + lower.height - 79) <= 1)
    try await host.dispatch(.resize(width: 400, height: 300), at: 0.3)
    _ = try await host.commitAndRender(at: 0.31)
    #expect(host.layoutRect(forKey: "height.top")?.height == dragged)
  }

  @Test("Hidden modal portals are excluded, including from keyboard traversal")
  @AppActor
  func portals() async throws {
    let driver = PageDriver()
    let reconciler = NativeSurfaceReconciler()
    let model = WorkspaceModel()
    let host = await SerenaAppHost.start(
      root: TabView(selection: Bindable(model).selected, retention: .keepAlive) {
        Tab("One", value: "A") {
          Button("Visible") {}.id("visible")
        }
        Tab("Two", value: "B") {
          ObservedSubtree(id: "hidden-portal") {
            Button("Hidden") {}.id("hidden")
              .sheet(isPresented: .constant(true)) {
                VStack {
                  Button("Dismiss") {}.id("dismiss")
                  PageRepresentable(driver: driver).frame(width: 100, height: 50)
                }
              }
          }
        }
      }.frame(width: 420, height: 320),
      width: 420, height: 320
    )
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)
    _ = try await host.commitAndRender(at: 0)
    reconciler.reconcile(host.nativeSurfacePlacements)
    let context = try #require(driver.contexts.withLock { $0.first })
    #expect(driver.hidden.withLock { $0 } == [true])
    #expect(driver.focus.withLock { $0 }.isEmpty)
    #expect(host.semanticTree.node(forKey: "dismiss") == nil)
    #expect(host.semanticTree.node(forKey: "hidden") == nil)
    #expect(await host.invokeSemanticAction(.focus, on: "tab.1"))
    try await host.dispatch(.key(.init(code: .tab, isDown: true, timestamp: 0.1)))
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "visible")?.id)
    model.selected = "B"
    _ = try await host.commitAndRender(at: 0.2)
    context.requestFocus()
    reconciler.reconcile(host.nativeSurfacePlacements)
    #expect(driver.focus.withLock { $0 } == [true])
    #expect(host.semanticTree.node(forKey: "dismiss") != nil)
    model.selected = "A"
    _ = try await host.commitAndRender(at: 0.3)
    reconciler.reconcile(host.nativeSurfacePlacements)
    #expect(driver.hidden.withLock { $0 } == [true, false, true])
    #expect(driver.focus.withLock { $0 } == [true, false])
    #expect(driver.contexts.withLock { $0.count } == 1)
    #expect(driver.destroyed.withLock { $0 } == 0)
    #expect(reconciler.activeSurfaceCount == 1)
    host.teardownNativeSurfaces()
    #expect(driver.destroyed.withLock { $0 } == 1)
    #expect(host.semanticTree.node(forKey: "dismiss") == nil)
    #expect(host.semanticTree.node(forKey: "visible") != nil)
    #expect(await host.invokeSemanticAction(.focus, on: "visible"))
  }
}

extension WorkspacePaneTests {
  @Test("A trailing RTL inspector expands rightward and clamps to the configured drag limit")
  @AppActor
  func rtlInspector() async throws {
    let host = await SerenaAppHost.start(
      root: Color.blue.frame(width: 800, height: 400).id("rtl")
        .inspector(isPresented: .constant(true)) {
          Text("Inspector").inspectorColumnWidth(min: 150, ideal: 210, max: 410)
        }
        .environment(\.layoutDirection, .rightToLeft),
      width: 800, height: 400
    )
    _ = try await host.commitAndRender(at: 0)
    let divider = try center(host, "rtl.inspector.divider")
    #expect(abs(divider.x - 210.5) < 1)
    try await drag(host, from: divider, by: SIMD2(220, 0), at: 0.1)
    #expect(host.layoutRect(forKey: "rtl.inspector")?.width == 410)
  }
}
