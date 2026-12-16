import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@AppActor @Observable
private final class Choices {
  var value = 1
  var open = false
}

@Suite("Floating menus and pointer routing")
struct FloatingMenuTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private func center(
    _ host: SerenaAppHost<some View>, _ key: String
  ) throws -> SIMD2<Float> {
    let rect = try #require(host.layoutRect(forKey: key))
    return rect.origin + rect.size / 2
  }

  @AppActor
  private func row(
    _ host: SerenaAppHost<some View>, _ id: SemanticNodeID
  ) throws -> NodeDescriptor {
    func find(_ node: NodeDescriptor) -> NodeDescriptor? {
      if node.id.rawValue == id.rawValue { return node }
      for child in node.children {
        if let match = find(child) { return match }
      }
      return nil
    }
    return try #require(find(host.lowerDescriptor()))
  }

  @Test("Pressing opens a menu immediately, dragging to a row highlights and selects it")
  @AppActor
  func pressAndDrag() async throws {
    var choices: [String] = []
    var rowHover: [Bool] = []
    var behindHover: [Bool] = []
    let root = VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "actions") {
        Menu("Edit") {
          Button("Copy") { choices.append("Copy") }.onHover { rowHover.append($0) }.id("copy")
          Button("Paste") { choices.append("Paste") }.disabled(true).id("paste")
          Divider()
          Button("Cut") { choices.append("Cut") }.id("cut")
        }.id("edit")
      }
      Button("Behind") { choices.append("Behind") }
        .frame(width: 320, height: 180)
        .onHover { behindHover.append($0) }
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 250)
    try await host.commitAndRender()
    let before = try #require(host.layoutRect(forKey: "edit"))
    let point = try center(host, "edit")
    try await host.dispatch(.pointer(.init(position: point, button: .primary, phase: .down)))
    try await host.commitAndRender()
    #expect(host.layoutRect(forKey: "edit") == before)
    let copy = try #require(host.semanticTree.node(forKey: "copy"))
    let item = try center(host, "copy")
    try await host.dispatch(.pointer(.init(position: item, button: .primary, phase: .moved)))
    #expect(host.needsCommit)
    try await host.commitAndRender()
    #expect(rowHover == [true])
    #expect(behindHover.isEmpty)
    #expect(host.semanticTree.node(for: copy.id)?.states.contains(.selected) == true)
    let highlighted = try row(host, copy.id)
    #expect(highlighted.visual.background != .clear)
    #expect(highlighted.visual.cornerRadius > 0)
    #expect(highlighted.children.first?.text?.1.fontSize == 13)
    let disabled = try center(host, "paste")
    try await host.dispatch(.pointer(.init(position: disabled, button: .primary, phase: .moved)))
    try await host.commitAndRender()
    #expect(rowHover == [true, false])
    #expect(try row(host, copy.id).visual.background == .clear)
    #expect(host.semanticTree.node(forKey: "paste")?.states.contains(.selected) == false)
    let cut = try center(host, "cut")
    try await host.dispatch(.pointer(.init(position: cut, button: .primary, phase: .up)))
    try await host.commitAndRender()
    #expect(choices == ["Cut"])
    #expect(host.layoutRect(forKey: "edit.menu") == nil)
    #expect(behindHover == [true])
  }

  @Test("A batched click stays open, and keyboard navigation continues from the hovered row")
  @AppActor
  func quickClickAndKeyboard() async throws {
    var choices: [String] = []
    let root = HStack {
      Menu("Actions") {
        ForEach(["Cut", "Copy", "Paste"], id: \.self) { label in
          Button(label) { choices.append(label) }.id(label)
        }
      }.id("actions")
    }.frame(width: 300, height: 36)
    let host = await SerenaAppHost.start(root: root, width: 300, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "actions")
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: trigger, button: .primary, phase: phase)))
    }
    try await host.commitAndRender()
    let copy = try center(host, "Copy")
    try await host.dispatch(.pointer(.init(position: copy, phase: .moved)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "Copy")?.states.contains(.selected) == true)
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "Paste")?.states.contains(.selected) == true)
    try await host.dispatch(.key(.init(code: .enter)))
    try await host.commitAndRender()
    #expect(choices == ["Paste"])
    #expect(host.layoutRect(forKey: "actions.menu") == nil)

    // The pointer is still over the position where Copy will reappear.
    #expect(await host.invokeSemanticAction(.focus, on: "actions"))
    try await host.dispatch(.key(.init(code: .space)))
    try await host.commitAndRender()
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "Copy")?.states.contains(.selected) == false)
    try await host.dispatch(.key(.init(code: .space)))
    try await host.commitAndRender()
    #expect(choices == ["Paste"])
    #expect(host.layoutRect(forKey: "actions.menu") == nil)
  }

  @Test("A picker highlights the hovered option without mutating its binding before release")
  @AppActor
  func picker() async throws {
    @Bindable var choices = Choices()
    let root = VStack(alignment: .leading) {
      Picker("Count", selection: $choices.value) {
        Text("One").tag(1)
        Text("Two").tag(2)
      }.pickerStyle(.menu).id("count")
    }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 200, theme: .dark)
    try await host.commitAndRender()
    let trigger = try center(host, "count")
    try await host.dispatch(.pointer(.init(position: trigger, button: .primary, phase: .down)))
    try await host.commitAndRender()
    let option = try #require(host.semanticTree.nodes(withRole: .menuItem).last)
    let target = option.bounds.origin + option.bounds.size / 2
    try await host.dispatch(.pointer(.init(position: target, button: .primary, phase: .moved)))
    try await host.commitAndRender()
    #expect(choices.value == 1)
    #expect(try row(host, option.id).visual.background != .clear)
    #expect(host.semanticTree.node(for: option.id)?.states.contains(.checked) == false)
    try await host.dispatch(.pointer(.init(position: target, button: .primary, phase: .up)))
    try await host.commitAndRender()
    #expect(choices.value == 2)
    #expect(host.layoutRect(forKey: "count.menu") == nil)
  }

  @Test("A context menu above a sheet routes hits to its own panel and backdrop")
  @AppActor
  func nestedContextMenu() async throws {
    @Bindable var choices = Choices()
    choices.open = true
    var copies = 0
    let root = Text("Page").sheet(isPresented: $choices.open) {
      Button("More") {}.id("more").contextMenu {
        Button("Copy") { copies += 1 }.id("copy")
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 460, height: 360, reducedMotion: true)
    try await host.commitAndRender()
    #expect(await host.invokeSemanticAction(.showContextMenu, on: "more"))
    try await host.commitAndRender()
    let panel = try #require(host.layoutRect(forKey: "more.contextMenu"))
    let padding = panel.origin + SIMD2<Float>(2, panel.height / 2)
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: padding, phase: phase)))
    }
    try await host.commitAndRender()
    let point = try center(host, "copy")
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == true)
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: point, phase: phase)))
    }
    try await host.commitAndRender()
    #expect(choices.open && copies == 1)
    #expect(host.layoutRect(forKey: "more.contextMenu") == nil)
  }

  @Test("A popover clears stationary hover, blocks underlying controls and restores hover on close")
  @AppActor
  func popover() async throws {
    @Bindable var choices = Choices()
    var hovered: [Bool] = []
    var hits = 0
    var inner: [Bool] = []
    let root = VStack(alignment: .leading, spacing: 0) {
      Button("More") { choices.open = true }.id("more")
        .popover(isPresented: $choices.open) {
          Button("Details") {}.onHover { inner.append($0) }.id("details")
        }
      Button("Behind") { hits += 1 }.frame(width: 320, height: 180)
        .onHover { hovered.append($0) }.id("behind")
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 250)
    try await host.commitAndRender()
    let outside = SIMD2<Float>(295, 80)
    try await host.dispatch(.pointer(.init(position: outside, phase: .moved)))
    #expect(hovered == [true])
    choices.open = true
    try await host.commitAndRender()
    #expect(hovered == [true, false])
    let detail = try center(host, "details")
    try await host.dispatch(.pointer(.init(position: detail, phase: .moved)))
    #expect(inner == [true])
    try await host.dispatch(.pointer(.init(position: outside, phase: .moved)))
    #expect(inner == [true, false])
    #expect(hovered == [true, false])
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: outside, button: .primary, phase: phase)))
    }
    try await host.commitAndRender()
    #expect(!choices.open && hits == 0)
    #expect(hovered == [true, false, true])
  }
}

extension FloatingMenuTests {
  @Test("An oversized menu over the trigger stays open after a stationary release")
  @AppActor
  func stationaryRelease() async throws {
    var pressed = false
    let root = VStack(alignment: .leading) {
      Menu("Actions") {
        Button("Copy") { pressed = true }.id("copy")
        Button("Paste") { pressed = true }
      }.id("actions")
    }
    let host = await SerenaAppHost.start(root: root, width: 250, height: 55)
    try await host.commitAndRender()
    let trigger = try center(host, "actions")
    try await host.dispatch(.pointer(.init(position: trigger, phase: .down)))
    try await host.commitAndRender()
    let copy = try #require(host.layoutRect(forKey: "copy"))
    #expect(trigger.y >= copy.y && trigger.y < copy.y + copy.height)
    try await host.dispatch(.pointer(.init(position: trigger, phase: .up)))
    try await host.commitAndRender()
    #expect(!pressed)
    #expect(host.layoutRect(forKey: "actions.menu") != nil)
  }

  @Test("A keyboard highlight cannot select a picker option on release over the backdrop")
  @AppActor
  func releaseOutside() async throws {
    @Bindable var choices = Choices()
    let root = VStack(alignment: .leading) {
      Picker("Count", selection: $choices.value) {
        Text("One").tag(1)
        Text("Two").tag(2)
      }.pickerStyle(.menu).id("count")
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "count")
    try await host.dispatch(.pointer(.init(position: trigger, phase: .down)))
    try await host.commitAndRender()
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.commitAndRender()
    let last = try #require(host.semanticTree.nodes(withRole: .menuItem).last)
    #expect(last.states.contains(.selected) && !last.states.contains(.checked))
    try await host.dispatch(.pointer(.init(position: [305, 160], phase: .up)))
    try await host.commitAndRender()
    #expect(choices.value == 1)
    #expect(host.layoutRect(forKey: "count.menu") != nil)
  }

  @Test("Escape cancels a picker drag even when release arrives before the next commit")
  @AppActor
  func escapeDuringPickerDrag() async throws {
    @Bindable var choices = Choices()
    let root = VStack(alignment: .leading) {
      Picker("Count", selection: $choices.value) {
        Text("One").tag(1)
        Text("Two").tag(2)
      }.pickerStyle(.menu).id("count")
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "count")
    try await host.dispatch(.pointer(.init(position: trigger, button: .primary, phase: .down)))
    try await host.commitAndRender()
    let option = try #require(host.semanticTree.nodes(withRole: .menuItem).last)
    let target = option.bounds.origin + option.bounds.size / 2
    try await host.dispatch(.key(.init(code: .escape)))
    try await host.dispatch(.pointer(.init(position: target, button: .primary, phase: .up)))
    #expect(choices.value == 1)
    try await host.commitAndRender()
    #expect(host.layoutRect(forKey: "count.menu") == nil)
  }

  @Test("Disabling a hovered row during a drag never activates the next item")
  @AppActor
  func disabledDuringDrag() async throws {
    let choices = Choices()
    var pressed = false
    let root = VStack(alignment: .leading) {
      ObservedSubtree(id: "toggle") {
        Menu("Edit") {
          Button("Copy") { pressed = true }.disabled(choices.open).id("copy")
          Button("Paste") { pressed = true }.id("paste")
        }.id("edit")
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "edit")
    try await host.dispatch(.pointer(.init(position: trigger, phase: .down)))
    try await host.commitAndRender()
    let target = try center(host, "copy")
    try await host.dispatch(.pointer(.init(position: target, phase: .moved)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == true)
    choices.open = true
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.disabled) == true)
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == false)
    #expect(host.semanticTree.node(forKey: "paste")?.states.contains(.selected) == false)
    try await host.dispatch(.pointer(.init(position: target, phase: .up)))
    try await host.commitAndRender()
    #expect(!pressed)
    #expect(host.layoutRect(forKey: "edit.menu") != nil)
    try await host.dispatch(.key(.init(code: .enter)))
    #expect(!pressed)
  }

  @Test("A disabled picker row loses its highlight and stays clear when reenabled")
  @AppActor
  func disabledPickerOption() async throws {
    @Bindable var choices = Choices()
    let root = VStack(alignment: .leading) {
      ObservedSubtree(id: "options") {
        Picker("Count", selection: $choices.value) {
          Text("One").tag(1)
          Text("Two").disabled(choices.open).tag(2)
        }.pickerStyle(.menu).id("count")
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "count")
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: trigger, phase: phase)))
    }
    try await host.commitAndRender()
    let option = try #require(host.semanticTree.nodes(withRole: .menuItem).last)
    let target = option.bounds.origin + option.bounds.size / 2
    try await host.dispatch(.pointer(.init(position: target, phase: .moved)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(for: option.id)?.states.contains(.selected) == true)
    choices.open = true
    try await host.commitAndRender()
    #expect(host.semanticTree.node(for: option.id)?.states.contains(.disabled) == true)
    #expect(try row(host, option.id).visual.background == .clear)
    try await host.dispatch(.pointer(.init(position: [305, 160], phase: .moved)))
    choices.open = false
    try await host.commitAndRender()
    #expect(host.semanticTree.node(for: option.id)?.states.contains(.selected) == false)
    try await host.dispatch(.key(.init(code: .enter)))
    #expect(choices.value == 1)
  }

  @Test("A navigation link inside a menu pushes on the enclosing navigation stack")
  @AppActor
  func menuNavigationLink() async throws {
    let root = NavigationStack {
      Menu("Go") {
        NavigationLink("Details") { Text("Destination").id("destination") }.id("link")
      }.id("go")
    }.frame(width: 480, height: 300)
    let host = await SerenaAppHost.start(root: root, width: 480, height: 300)
    try await host.commitAndRender()
    #expect(await host.invokeSemanticAction(.press, on: "go"))
    try await host.commitAndRender()
    #expect(await host.invokeSemanticAction(.press, on: "link"))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "destination") != nil)
    #expect(host.semanticTree.node(forKey: "go.menu") == nil)
  }

  @Test("Dragging from a secondary click to a context menu row invokes its action once")
  @AppActor
  func secondaryDrag() async throws {
    var presses = 0
    let root = VStack(alignment: .leading) {
      Button("More") {}.id("more").contextMenu {
        Button("Copy") { presses += 1 }.id("copy")
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 200)
    try await host.commitAndRender()
    let trigger = try center(host, "more")
    try await host.dispatch(.pointer(.init(position: trigger, button: .secondary, phase: .down)))
    try await host.commitAndRender()
    let target = try center(host, "copy")
    try await host.dispatch(.pointer(.init(position: target, button: .secondary, phase: .moved)))
    try await host.dispatch(.pointer(.init(position: target, button: .secondary, phase: .up)))
    try await host.commitAndRender()
    #expect(presses == 1)
    #expect(host.layoutRect(forKey: "more.contextMenu") == nil)
  }
}

extension FloatingMenuTests {
  @Test("Motion in a row retakes selection, while layout changes preserve keyboard selection")
  @AppActor
  func keyboardAndPointerOwnership() async throws {
    let choices = Choices()
    var pressed: [String] = []
    let root = VStack(alignment: .leading) {
      ObservedSubtree(id: "items") {
        Menu("Edit") {
          Button("Cut") { pressed.append("Cut") }.frame(height: choices.open ? 72 : 28)
          Button("Copy") { pressed.append("Copy") }.id("copy")
          Button("Paste") { pressed.append("Paste") }.id("paste")
        }.id("edit")
      }
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 320)
    try await host.commitAndRender()
    let trigger = try center(host, "edit")
    for phase in [PointerPhase.down, .up] {
      try await host.dispatch(.pointer(.init(position: trigger, phase: phase)))
    }
    try await host.commitAndRender()
    let copy = try center(host, "copy")
    try await host.dispatch(.pointer(.init(position: copy, phase: .moved)))
    try await host.commitAndRender()
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "paste")?.states.contains(.selected) == true)
    try await host.dispatch(.pointer(.init(position: copy + [2, 0], phase: .moved)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == true)
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.dispatch(.key(.init(code: .arrowUp)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == true)
    choices.open = true
    try await host.commitAndRender()
    try await host.commitAndRender()
    #expect(try center(host, "copy").y > copy.y + 28)
    #expect(host.semanticTree.node(forKey: "copy")?.states.contains(.selected) == true)
    try await host.dispatch(.key(.init(code: .enter)))
    #expect(pressed == ["Copy"])
  }

  @Test("Menu toggles keep their switch role and support dragging and keyboard reopening")
  @AppActor
  func toggleRow() async throws {
    @Bindable var choices = Choices()
    let root = VStack(alignment: .leading) {
      Menu("View") {
        Toggle("Show sidebar", isOn: $choices.open).id("sidebar")
      }.id("view")
    }
    let host = await SerenaAppHost.start(root: root, width: 320, height: 220)
    try await host.commitAndRender()
    let trigger = try center(host, "view")
    try await host.dispatch(.pointer(.init(position: trigger, phase: .down)))
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "sidebar")?.role == .switchControl)
    let target = try center(host, "sidebar")
    try await host.dispatch(.pointer(.init(position: target, phase: .up)))
    try await host.commitAndRender()
    #expect(choices.open)
    #expect(host.layoutRect(forKey: "view.menu") == nil)
    #expect(await host.invokeSemanticAction(.focus, on: "view"))
    try await host.dispatch(.key(.init(code: .space)))
    try await host.commitAndRender()
    try await host.commitAndRender()
    #expect(host.semanticTree.node(forKey: "sidebar")?.states.contains(.selected) == false)
    try await host.dispatch(.key(.init(code: .space)))
    #expect(choices.open)
  }

  @Test("Custom menu rows reenter on movement after keyboard navigation")
  @AppActor
  func customMenuRow() async throws {
    var hover: [Bool] = []
    let root = VStack {
      Text("Option")
        .frame(width: 180, height: 28)
        .onHover { hover.append($0) }
        .accessibilityRole(.menuItem)
        .id("option")
    }
    let host = await SerenaAppHost.start(root: root, width: 240, height: 200)
    try await host.commitAndRender()
    let point = try center(host, "option")
    try await host.dispatch(.pointer(.init(position: point, phase: .moved)))
    try await host.dispatch(.key(.init(code: .arrowDown)))
    try await host.commitAndRender()
    #expect(hover == [true, false])
    try await host.dispatch(.pointer(.init(position: point + [2, 0], phase: .moved)))
    #expect(hover == [true, false, true])
  }
}
