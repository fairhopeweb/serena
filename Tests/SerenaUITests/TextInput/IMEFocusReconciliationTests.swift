import Observation
import SerenaA11y
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class EditorVisibility {
  var mounted = true
  var disabled = false
  var alternate = false
  var changes: [String] = []
}

@AppActor
@Suite("IME composition during focus reconciliation")
struct IMEFocusReconciliationTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Losing an observed editor cancels preedit before refocus", arguments: [false, true])
  func observedEditor(unmount: Bool) async throws {
    let visibility = EditorVisibility()
    let controller = TextFieldController(text: "abcde")
    let selection = TextSelection(anchor: 4, head: 1)
    controller.edit.setSelection(selection)
    let view = VStack {
      ObservedSubtree(id: "observed-editor") {
        if visibility.mounted {
          TextEditor(controller: controller)
            .onTextChange { visibility.changes.append($0) }
            .disabled(visibility.disabled)
            .id("editor").accessibilityLabel("Editor")
        }
      }
    }.id("form").accessibilityLabel("Form")
    let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
    _ = await host.commit(at: 0.2)
    #expect(controller.edit.isComposing && controller.text == "adrafte")

    if unmount {
      visibility.mounted = false
    } else {
      visibility.disabled = true
    }
    _ = await host.commit(at: 0.3)
    #expect(host.focusedNodeID == nil)
    #expect((host.nodeID(forKey: "editor") == nil) == unmount)
    #expect(!controller.edit.isComposing && controller.text == "abcde")
    #expect(controller.selection == selection)
    #expect(!controller.canUndo && visibility.changes.isEmpty)

    visibility.mounted = true
    visibility.disabled = false
    _ = await host.commit(at: 0.4)
    #expect(host.semanticTree.node(forKey: "editor")?.value == "abcde")
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    try await host.dispatch(.key(KeyEvent(code: .x, text: "x", timestamp: 0.5)), at: 0.5)
    #expect(controller.text == "axe")
    #expect(visibility.changes == ["axe"])
  }

  @Test("A focused editor can switch documents and resume ordinary input at the same ID")
  func replacingController() async throws {
    let visibility = EditorVisibility()
    let first = TextFieldController(text: "abcde")
    let second = TextFieldController(text: "other")
    let selection = TextSelection(anchor: 4, head: 1)
    first.edit.setSelection(selection)
    let view = ObservedSubtree(id: "document") {
      TextEditor(controller: visibility.alternate ? second : first)
        .onTextChange { visibility.changes.append($0) }
        .id("editor").accessibilityLabel("Editor")
    }
    let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    let focused = try #require(host.focusedNodeID)
    try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
    _ = await host.commit(at: 0.2)
    #expect(first.edit.isComposing && first.text == "adrafte")

    visibility.alternate = true
    _ = await host.commit(at: 0.3)
    #expect(host.focusedNodeID == focused)
    #expect(host.semanticTree.node(forKey: "editor")?.value == "other")
    #expect(!first.edit.isComposing && first.text == "abcde")
    #expect(first.selection == selection && !first.canUndo)
    #expect(visibility.changes.isEmpty)

    visibility.alternate = false
    _ = await host.commit(at: 0.4)
    #expect(host.focusedNodeID == focused)
    #expect(host.semanticTree.node(forKey: "editor")?.value == "abcde")
    try await host.dispatch(.key(KeyEvent(code: .x, text: "x", timestamp: 0.5)), at: 0.5)
    #expect(first.text == "axe" && visibility.changes == ["axe"])
    #expect(second.text == "other" && !second.canUndo)
  }

  @Test("Disabled secure inputs never publish the restored secret into the semantic tree")
  func disabledSecureField() async throws {
    let visibility = EditorVisibility()
    let controller = TextFieldController(text: "secret")
    let view = ObservedSubtree(id: "observed-password") {
      SecureField("Password", controller: controller)
        .disabled(visibility.disabled).id("password").accessibilityLabel("Password")
    }
    let host = await SerenaAppHost.start(root: view, width: 300, height: 100)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "password"))
    try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
    #expect(controller.edit.isComposing)
    visibility.disabled = true
    _ = await host.commit(at: 0.2)
    #expect(!controller.edit.isComposing && controller.text == "secret")
    let disabled = try #require(host.semanticTree.node(forKey: "password"))
    #expect(disabled.value?.allSatisfy { $0 == "•" } == true)
    #expect(disabled.textSelection == nil)
    _ = await host.commit(at: 0.3)
    #expect(host.semanticTree.node(forKey: "password")?.value == "••••••")
  }

  @Test("Virtual focus retains preedit across scroll-out, unrelated commits and remount")
  func virtualFocus() async throws {
    let controller = TextFieldController(text: "base")
    let list = ListController(count: 100, estimatedRowHeight: 40, viewportExtent: 160, overscan: 1)
    let view = List(count: 100, controller: list, estimatedRowHeight: 40, overscan: 1) { row in
      HStack {
        if row == 0 {
          TextField("Name", controller: controller).id("name").accessibilityLabel("Name")
        } else {
          Text("Row \(row)")
        }
      }.frame(height: 40).id("row-\(row)")
    }.frame(width: 300, height: 160).id("rows").accessibilityLabel("Rows")
    let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "name"))
    let focused = try #require(host.focusedNodeID)
    try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
    _ = await host.commit(at: 0.2)
    _ = list.scrollTo(rowIndex: 60, anchor: .top)
    _ = await host.commit(at: 0.3)
    #expect(host.nodeID(forKey: "name") == nil)
    #expect(host.focusedNodeID == focused && controller.edit.isComposing)
    _ = await host.commit(at: 0.4)
    #expect(host.focusedNodeID == focused && controller.edit.isComposing)
    _ = list.scrollTo(rowIndex: 0, anchor: .top)
    _ = await host.commit(at: 0.5)
    #expect(host.semanticTree.node(forKey: "name")?.id == focused)
    #expect(host.focusedNodeID == focused && controller.edit.isComposing)
    try await host.dispatch(.ime(.commit("done")), at: 0.6)
    #expect(!controller.edit.isComposing && controller.text == "basedone")
  }
}
