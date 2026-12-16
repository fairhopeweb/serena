import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

@Suite("Pointer and keyboard focus visibility")
struct FocusVisibilityTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func descriptor(
    _ host: SerenaAppHost<some View>, _ key: String
  ) throws -> NodeDescriptor {
    func find(_ node: NodeDescriptor) -> NodeDescriptor? {
      if node.key == key { return node }
      for child in node.children {
        if let match = find(child) { return match }
      }
      return nil
    }
    return try #require(find(host.lowerDescriptor()))
  }

  @AppActor
  private func center(
    _ host: SerenaAppHost<some View>, _ key: String
  ) throws -> SIMD2<Float> {
    let rect = try #require(host.layoutRect(forKey: key))
    return SIMD2(rect.x + rect.width / 2, rect.y + rect.height / 2)
  }

  @AppActor
  private func click(_ host: SerenaAppHost<some View>, _ key: String) async throws {
    let point = try center(host, key)
    try await host.dispatch(.pointer(.init(position: point, phase: .down)))
    try await host.dispatch(.pointer(.init(position: point, phase: .up)))
    try await host.commitAndRender()
  }

  @AppActor
  private func moveAndRelease(
    _ host: SerenaAppHost<some View>, _ key: String, by offset: SIMD2<Float> = [8, 0]
  ) async throws {
    let start = try center(host, key)
    let end = start + offset
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    try await host.dispatch(.pointer(.init(position: end, phase: .moved)))
    try await host.dispatch(.pointer(.init(position: end, phase: .up)))
    try await host.commitAndRender()
  }

  @Test("Changing input on a cached button updates the ring without changing layout")
  @AppActor
  func cachedButton() async throws {
    var presses = 0
    let root = HStack {
      ObservedSubtree(id: "first") {
        Button("First") { presses += 1 }.buttonStyle(.plain).id("first")
      }
      Button("Next") {}.buttonStyle(.bordered).id("next")
    }
    let host = await SerenaAppHost.start(root: root, width: 240, height: 70)
    try await host.commitAndRender()
    let first = try #require(host.semanticTree.node(forKey: "first")?.id)
    let bounds = try #require(host.layoutRect(forKey: "first"))
    try await host.dispatch(.key(.init(code: .tab)))
    try await host.commitAndRender()
    #expect(host.focusedNodeID == first)
    #expect(try descriptor(host, "first").visual.focusRingWidth > 0)
    #expect(try descriptor(host, "first").visual.borderWidth == 0)
    #expect(host.layoutRect(forKey: "first") == bounds)

    try await click(host, "first")
    #expect(presses == 1)
    #expect(host.focusedNodeID == first)
    #expect(host.semanticTree.focusedID == first)
    #expect(try descriptor(host, "first").visual.focusRingWidth == 0)
    #expect(host.layoutRect(forKey: "first") == bounds)

    #expect(await host.invokeSemanticAction(.focus, on: "first"))
    #expect(host.needsCommit)
    try await host.commitAndRender()
    #expect(try descriptor(host, "first").visual.focusRingWidth > 0)
    try await click(host, "first")
    try await host.dispatch(.key(.init(code: .arrowRight)))
    try await host.commitAndRender()
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "next")?.id)
    #expect(try descriptor(host, "next").visual.focusRingWidth > 0)
    #expect(try descriptor(host, "next").visual.borderWidth == 1)
  }

  @Test("Custom buttons keep their styling during presses and single-control Tab traversal")
  @AppActor
  func customButton() async throws {
    let root = Button("Print") {}.buttonStyle(PressedProbeButtonStyle()).id("print")
    let host = await SerenaAppHost.start(root: root, width: 260, height: 64)
    try await host.commitAndRender()
    let point = try center(host, "print")
    try await host.dispatch(.pointer(.init(position: point, phase: .down)))
    try await host.commitAndRender()
    let pressed = try descriptor(host, "print")
    #expect(pressed.visual.borderWidth == 0)
    #expect(pressed.visual.focusRingWidth == 0)
    try await host.dispatch(.pointer(.init(position: point, phase: .up)))
    try await host.commitAndRender()
    try await host.dispatch(.key(.init(code: .tab, modifiers: [.shift])))
    #expect(host.needsCommit)
    try await host.commitAndRender()
    let focused = try descriptor(host, "print")
    #expect(focused.visual.borderWidth == 0)
    #expect(focused.visual.focusRingWidth > 0)
  }

  @Test("A pointer-opened menu accepts keyboard navigation and keeps visible trigger focus")
  @AppActor
  func menuKeyboardNavigation() async throws {
    var selected = false
    let root = VStack {
      Menu("Actions") { Button("Select") { selected = true }.id("item") }.id("actions")
      Spacer()
    }
    let host = await SerenaAppHost.start(root: root, width: 280, height: 200)
    try await host.commitAndRender()
    try await click(host, "actions")
    #expect(host.semanticTree.node(forKey: "item") != nil)
    #expect(try descriptor(host, "actions").visual.focusRingWidth == 0)
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.commitAndRender()
    try await host.dispatch(.key(.init(code: .enter)))
    try await host.commitAndRender()
    #expect(selected)
    #expect(host.semanticTree.node(forKey: "item") == nil)
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "actions")?.id)
    #expect(try descriptor(host, "actions").visual.focusRingWidth > 0)
  }

  @Test("Modal focus restoration follows the input used to dismiss")
  @AppActor
  func restoredButton() async throws {
    var presented = false
    let root = Button("Open") { presented = true }.id("open")
      .sheet(isPresented: Binding(get: { presented }, set: { presented = $0 })) {
        Button("Close") { presented = false }.id("close")
      }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 240, reducedMotion: true)
    try await host.commitAndRender()
    try await click(host, "open")
    try await host.commitAndRender()
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "close")?.id)
    #expect(try descriptor(host, "close").visual.focusRingWidth == 0)
    try await moveAndRelease(host, "close")
    #expect(!presented)
    try await host.commitAndRender()
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "open")?.id)
    #expect(try descriptor(host, "open").visual.focusRingWidth == 0)
    try await host.dispatch(.key(.init(code: .enter)))
    try await host.commitAndRender()
    #expect(presented)
    try await host.dispatch(.key(.init(code: .escape)))
    try await host.commitAndRender()
    #expect(!presented)
    #expect(host.focusedNodeID == host.semanticTree.node(forKey: "open")?.id)
    #expect(try descriptor(host, "open").visual.focusRingWidth > 0)
  }

  @Test("A titlebar button accepts movement inside its cutout and preserves the editor")
  @AppActor
  func titlebarPress() async throws {
    var presses = 0
    let root = VStack {
      HStack {
        Spacer()
        Button {
          presses += 1
        } label: {
          Image(systemName: "plus", size: 16)
        }
        .buttonStyle(.plain).frame(width: 32, height: 32)
        .accessibilityLabel("Add").help("Add").id("add").nonFocusStealingInteractive()
      }
      .frame(width: 280, height: 48).windowDragRegion()
      TextField("Draft", controller: TextFieldController(text: "Hello")).id("field")
    }
    let host = await SerenaAppHost.start(root: root, width: 280, height: 120)
    try await host.commitAndRender()
    try await click(host, "field")
    let field = try #require(host.semanticTree.node(forKey: "field")?.id)
    #expect(host.focusedNodeID == field)
    #expect(try descriptor(host, "field").visual.focusRingWidth > 0)
    let store = SDL3DragRegionStore(host.windowDragRegions())
    let start = try center(host, "add")
    let inside = start + [8, 0]
    let outside = start - [60, 0]
    #expect(!store.isDraggable(x: inside.x, y: inside.y))
    #expect(store.isDraggable(x: outside.x, y: outside.y))

    for end in [inside, outside] {
      try await host.dispatch(.pointer(.init(position: start, button: .primary, phase: .down)))
      try await host.commitAndRender()
      try await host.dispatch(.pointer(.init(position: end, phase: .moved)))
      try await host.dispatch(.pointer(.init(position: end, button: .primary, phase: .up)))
      try await host.commitAndRender()
      #expect(presses == 1)
      #expect(host.focusedNodeID == field)
    }
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    try await host.dispatch(.pointer(.init(position: outside, phase: .moved)))
    try await host.dispatch(.pointer(.init(position: inside, phase: .moved)))
    try await host.dispatch(.pointer(.init(position: inside, phase: .up)))
    #expect(presses == 2)
    #expect(host.focusedNodeID == field)
  }

  @Test("A context menu leaves primary clicks intact and Shift+F10 shows keyboard focus")
  @AppActor
  func contextMenuPress() async throws {
    var presses = 0
    let root = Button("Open") { presses += 1 }.frame(width: 120, height: 40).id("open")
      .contextMenu { Button("Copy") {}.id("copy") }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    try await moveAndRelease(host, "open")
    #expect(presses == 1)
    #expect(try descriptor(host, "open").visual.focusRingWidth == 0)
    try await host.dispatch(.key(.init(code: .f10, modifiers: [.shift])))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy") != nil)
    #expect(try descriptor(host, "open").visual.focusRingWidth > 0)
  }

  @Test("A pending recognizer or off-axis movement leaves a button armed until takeover")
  @AppActor
  func gestureOwnership() async throws {
    var presses: [String] = []
    let root = VStack {
      Button("Item") { presses.append("item") }.frame(width: 120, height: 40)
        .simultaneousGesture(DragGesture(minimumDistance: 20)).id("item")
        .reorderable(id: "item")
      Button("Drag") { presses.append("drag") }.frame(width: 120, height: 40)
        .gesture(DragGesture(minimumDistance: 10)).id("drag")
    }
    .reorderContainer { _, _ in }
    let host = await SerenaAppHost.start(root: root, width: 240, height: 160)
    try await host.commitAndRender()
    try await moveAndRelease(host, "item")
    try await moveAndRelease(host, "item", by: [0, 8])
    #expect(presses == ["item"])
    try await moveAndRelease(host, "drag")
    try await moveAndRelease(host, "drag", by: [14, 0])
    #expect(presses == ["item", "drag"])
  }

  @Test("A drag first recognized on release consumes only its own button press")
  @AppActor
  func releaseCrossesDragThreshold() async throws {
    var presses = 0
    var drags = 0
    let root = Button("Move") { presses += 1 }.frame(width: 120, height: 40)
      .gesture(DragGesture(minimumDistance: 10).onEnded { _ in drags += 1 })
      .id("move")
    let host = await SerenaAppHost.start(root: root, width: 240, height: 100)
    try await host.commitAndRender()
    let start = try center(host, "move")
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    try await host.dispatch(.pointer(.init(position: start + [8, 0], phase: .moved)))
    try await host.dispatch(.pointer(.init(position: start + [14, 0], phase: .up)))
    #expect(drags == 1)
    #expect(presses == 0)
    try await click(host, "move")
    #expect(drags == 1)
    #expect(presses == 1)
  }

  private final class DragRecorder: NativeDropBridge {
    let offers = Mutex<[OSDragPayload]>([])
    func beginDrag(_ payload: OSDragPayload) { offers.withLock { $0.append(payload) } }
    func close() {}
  }

  @Test("Dragging a button as a local or native drag source suppresses the press")
  @AppActor
  func dragSources() async throws {
    var presses = 0
    let root = VStack {
      Button("Export") { presses += 1 }.id("native").osDraggable(.text("file"))
      Button("Move") { presses += 1 }.id("local").draggable("file")
    }
    let host = await SerenaAppHost.start(root: root, width: 240, height: 120)
    let recorder = DragRecorder()
    host.nativeDropBridge = recorder
    try await host.commitAndRender()
    for key in ["local", "native"] {
      let start = try center(host, key)
      let end = start + [8, 0]
      try await host.dispatch(.pointer(.init(position: start, phase: .down)))
      try await host.dispatch(.pointer(.init(position: end, phase: .moved)))
      try await host.dispatch(.pointer(.init(position: end, phase: .up)))
    }
    #expect(presses == 0)
    #expect(recorder.offers.withLock { $0 } == [.text("file")])
    try await click(host, "native")
    #expect(presses == 1)
  }
}
