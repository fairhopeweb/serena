import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

final class PageDriver: NativeSurfaceDriver {
  let backendName = "page"
  let isAvailable = true
  let contexts = Mutex<[NativeSurfaceContext]>([])
  let trace = Mutex<[String]>([])
  let focus = Mutex<[Bool]>([])
  let hidden = Mutex<[Bool]>([])
  let destroyed = Mutex(0)

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    EmbeddedSurfaceHandle(rawValue: 1)
  }

  func setFocused(_ focused: Bool, for _: EmbeddedSurfaceHandle) {
    trace.withLock { $0.append(focused ? "focus" : "resign") }
    focus.withLock { $0.append(focused) }
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {
    trace.withLock { $0.append(placement.isEffectivelyVisible ? "show" : "hide") }
    hidden.withLock { $0.append(placement.isHidden) }
  }

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    destroyed.withLock { $0 += 1 }
  }
}

struct PageRepresentable: NativeSurfaceRepresentable {
  let driver: PageDriver

  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    driver.contexts.withLock { $0.append(context) }
    context.requestFocus()
    return try driver.createSurface(parentWindow: context.parentWindow)
  }

  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {}
}

@Suite("Workspace interaction lifetimes")
struct WorkspaceInteractionTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  @Test(
    "Initial and renewed focus require both committed and applied visibility",
    arguments: [true, false])
  func stagedFocus(driverFirst: Bool) throws {
    let reconciler = NativeSurfaceReconciler()
    let driver = PageDriver()
    let id = NativeSurfaceID.next()
    let created = NativeSurfaceMount(reconciler: reconciler, id: id, driver: driver, invalidate: {})
    let mount = try #require(created)
    let context = NativeSurfaceContext(
      surfaceID: id, parentWindow: nil, environment: EnvironmentValues(), driver: driver,
      scrollPassthroughPolicy: .none, mount: mount
    )
    context.requestFocus()
    reconciler.bind(id: id, driver: driver, handle: .init(rawValue: 1))
    reconciler.drainPendingCommands()
    reconciler.reconcile([])
    #expect(driver.trace.withLock { $0 }.isEmpty)
    #expect(!reconciler.hasPendingCommands)
    let visible = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 0, y: 0, width: 80, height: 40))
    var hidden = visible
    hidden.isHidden = true
    if driverFirst {
      reconciler.reconcile([visible])
      #expect(driver.trace.withLock { $0 } == ["show"])
      reconciler.updateFocusVisibility([visible])
      #expect(reconciler.hasPendingCommands)
      reconciler.drainPendingCommands()
    } else {
      reconciler.updateFocusVisibility([visible])
      reconciler.reconcile([])
      #expect(driver.trace.withLock { $0 }.isEmpty)
      reconciler.reconcile([visible])
    }
    #expect(driver.trace.withLock { $0 } == ["show", "focus"])
    reconciler.updateFocusVisibility([hidden])
    reconciler.reconcile([hidden])
    reconciler.updateFocusVisibility([visible])
    context.requestFocus()
    reconciler.drainPendingCommands()
    reconciler.reconcile([hidden])
    #expect(driver.trace.withLock { $0 } == ["show", "focus", "resign", "hide"])
    reconciler.reconcile([visible])
    let trace = driver.trace.withLock { $0 }
    #expect(trace == ["show", "focus", "resign", "hide", "show", "focus"])
    reconciler.destroyAll()
  }

  @Test("Resignation cancels a parked request before the first visible placement")
  @AppActor
  func cancelledFocus() throws {
    let reconciler = NativeSurfaceReconciler()
    let driver = PageDriver()
    let id = NativeSurfaceID.next()
    let created = NativeSurfaceMount(reconciler: reconciler, id: id, driver: driver, invalidate: {})
    let mount = try #require(created)
    mount.requestFocus(true)
    reconciler.bind(id: id, driver: driver, handle: .init(rawValue: 1))
    reconciler.drainPendingCommands()
    mount.requestFocus(false)
    let visible = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 0, y: 0, width: 80, height: 40))
    reconciler.updateFocusVisibility([visible])
    reconciler.reconcile([visible])
    #expect(driver.focus.withLock { $0 } == [false])
    #expect(!reconciler.hasPendingCommands)
    reconciler.destroyAll()
  }

  @Test(
    "Drop targets exit as soon as a page hides and only a live source can drop",
    arguments: [true, false])
  @AppActor
  func draggingAcrossTabs(external: Bool) async throws {
    let model = WorkspaceModel()
    let source = Color.blue.frame(width: 80, height: 40).draggable("payload").id("source")
    func target(_ name: String) -> some View {
      Color.red.frame(width: 80, height: 40).dropDestination(
        for: String.self,
        action: { _, _ in
          model.presses.append("drop-\(name)")
          return true
        },
        isTargeted: { model.presses.append("\(name)-\($0)") }
      ).id("target-\(name)")
    }
    let root = VStack(spacing: 0) {
      if external { source }
      TabView(selection: Bindable(model).selected, retention: .keepAlive) {
        Tab("One", value: "A") {
          HStack {
            if !external { source }
            target("A")
          }
        }
        Tab("Two", value: "B") { target("B") }
      }
      .frame(width: 400, height: 200)
    }
    let host = await SerenaAppHost.start(root: root, width: 400, height: 260)
    _ = try await host.commitAndRender(at: 0)
    try await mouse(host, .down, center(host, "source"), 0.1)
    try await mouse(host, .moved, center(host, "target-A"), 0.11)
    #expect(model.presses == ["A-true"])
    model.selected = "B"
    _ = try await host.commitAndRender(at: 0.2)
    #expect(model.presses == ["A-true", "A-false"])
    try await mouse(host, .up, center(host, "target-B"), 0.21)
    let expected = external ? ["A-true", "A-false", "drop-B"] : ["A-true", "A-false"]
    #expect(model.presses == expected)
  }

  @Test(
    "A fresh split drag rebases after a tab switch or window deactivation",
    arguments: [true, false])
  @AppActor
  func lostCapture(hidePage: Bool) async throws {
    let model = WorkspaceModel()
    let root = TabView(selection: Bindable(model).selected, retention: .keepAlive) {
      Tab("One", value: "A") {
        VSplitView(min: 40, ideal: 100, max: 180) {
          Color.red
          Color.blue
        }.frame(width: 400, height: 210).id("panel")
      }
      Tab("Two", value: "B") { Text("Elsewhere") }
    }.frame(width: 400, height: 280)
    let host = await SerenaAppHost.start(root: root, width: 400, height: 280)
    _ = try await host.commitAndRender(at: 0)
    let start = try center(host, "panel.divider") + SIMD2<Float>(0, 3)
    try await mouse(host, .down, start, 0.1)
    try await mouse(host, .moved, start + SIMD2(0, 20), 0.11)
    _ = try await host.commitAndRender(at: 0.12)
    #expect(host.layoutRect(forKey: "panel.top")?.height == 120)
    #expect(host.pointerArena.state.pointerCaptureNodeID != nil)
    if hidePage {
      model.selected = "B"
      _ = try await host.commitAndRender(at: 0.2)
      model.selected = "A"
    } else {
      try await host.dispatch(.focusChange(false), at: 0.2)
      try await host.dispatch(.focusChange(true), at: 0.25)
    }
    #expect(host.pointerArena.state.pointerCaptureNodeID == nil)
    _ = try await host.commitAndRender(at: 0.3)
    let next = try center(host, "panel.divider") - SIMD2<Float>(0, 2)
    try await drag(host, from: next, by: SIMD2(0, 10), at: 0.4)
    #expect(host.layoutRect(forKey: "panel.top")?.height == 130)
  }
}

extension WorkspaceInteractionTests {
  @Test("Modal scope blocks a background reorder and onMove runs after the drag ends")
  @AppActor
  func modalReorder() async throws {
    var presented = false
    var moves: [Int] = []
    @AppActor
    final class Session {
      weak var arena: PointerArena?
      func check() {
        guard let arena, case .idle = arena.gestureHost.reorderDragSession else {
          Issue.record("A reorder was still active")
          return
        }
      }
    }
    let session = Session()
    let root = HStack(spacing: 0) {
      Color.red.frame(width: 100, height: 40).reorderable(id: 0).id("item-A")
      Color.blue.frame(width: 100, height: 40).reorderable(id: 1).id("item-B")
    }
    .reorderContainer(axis: .horizontal) { source, destination in
      session.check()
      moves = source + [destination]
    }
    .sheet(isPresented: Binding(get: { presented }, set: { presented = $0 })) {
      Button("Save") {}
    }
    let host = await SerenaAppHost.start(root: root, width: 400, height: 280)
    session.arena = host.pointerArena
    _ = try await host.commitAndRender(at: 0)
    let start = try center(host, "item-A")
    let end = try center(host, "item-B") + SIMD2<Float>(20, 0)
    try await mouse(host, .down, start, 0.1)
    try await mouse(host, .moved, end, 0.2)
    guard case .dragging = host.pointerArena.gestureHost.reorderDragSession else {
      Issue.record("Expected an active reorder before presentation")
      return
    }
    presented = true
    host.invalidateAllSubtrees()
    _ = try await host.commitAndRender(at: 0.3)
    #expect(host.tables.focusState.activeScopeID != nil)
    try await mouse(host, .up, end, 0.4)
    #expect(moves.isEmpty)
    session.check()
    presented = false
    host.invalidateAllSubtrees()
    _ = try await host.commitAndRender(at: 0.5)
    try await drag(host, from: start, by: end - start, at: 0.6)
    #expect(moves == [0, 2])
  }

  @Test("RTL arrows skip disabled tabs and a leftward drag reorders toward the end")
  @AppActor
  func rtlTabs() async throws {
    let model = WorkspaceModel()
    let root = TabView(
      selection: Bindable(model).selected, retention: .keepAlive,
      onMove: { model.moves = $0 + [$1] }
    ) {
      Tab("One", value: "A") { Text("One") }.id("tabA")
      Tab("Two", value: "B") { Text("Two") }.disabled(true).id("tabB")
      Tab("Three", value: "C") { Text("Three") }.id("tabC")
      Tab("Four", value: "D") { Text("Four") }.id("tabD")
    }
    .frame(width: 480, height: 200)
    .environment(\.layoutDirection, .rightToLeft)
    let host = await SerenaAppHost.start(root: root, width: 480, height: 200)
    _ = try await host.commitAndRender(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "tabA"))
    func send(_ code: KeyCode, _ time: Double) async throws {
      try await host.dispatch(.key(.init(code: code, isDown: true, timestamp: time)), at: time)
      _ = try await host.commitAndRender(at: time + 0.01)
    }
    try await send(.arrowLeft, 0.1)
    #expect(model.selected == "C")
    try await send(.arrowRight, 0.2)
    #expect(model.selected == "A")
    try await send(.arrowRight, 0.3)
    #expect(model.selected == "D")
    let first = try center(host, "tabA")
    let last = try center(host, "tabD")
    #expect(first.x > last.x)
    try await drag(host, from: first, by: last - first - SIMD2(10, 0), at: 0.4)
    #expect(model.moves == [0, 4])
  }
}
