import Observation
import SerenaA11y
import SerenaCore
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
@Observable
private final class VirtualBoundaryModel {
  var listDisabled = false
  var showModal = false
  var showField = true
  var showList = true
  var count = 100
  var targetRow = 5
  var directRow = false
}

private struct VirtualBoundaryView: View {
  let model: VirtualBoundaryModel
  let controller: TextFieldController
  let list: ListController
  let focusStore: FocusBindingStore<Bool>
  let sections: [ListSectionDescriptor]

  var body: some View {
    ZStack {
      if model.showList {
        VStack {
          List(
            count: model.count, controller: list, sections: sections, estimatedRowHeight: 40,
            overscan: 1, sectionHeader: { sec in Text(sec.id).frame(height: 24) }
          ) { row in
            if model.directRow {
              if row == model.targetRow && model.showField {
                TextField("Name", controller: controller)
                  .focused(focusStore.binding).id("name").accessibilityLabel("Name")
              } else {
                Text("Row \(row)")
              }
            } else {
              HStack {
                if row == model.targetRow && model.showField {
                  TextField("Name", controller: controller)
                    .focused(focusStore.binding).id("name").accessibilityLabel("Name")
                } else {
                  Text("Row \(row)")
                }
              }.frame(height: 40).id("row-\(row)")
            }
          }.frame(width: 280, height: 120).id("rows").accessibilityLabel("Rows")
        }.disabled(model.listDisabled)
      }
      if model.showModal {
        VStack {
          Button("Close") {}.id("close-modal").accessibilityLabel("Close")
        }.modal(true).id("modal-scope").accessibilityLabel("Dialog")
      }
    }.frame(width: 300, height: 160)
  }
}

private struct KeyedRowItem: Identifiable, Sendable {
  let id: String
}

private final class ReferenceRowCollection: RandomAccessCollection {
  var storage: [KeyedRowItem]

  init(_ items: [KeyedRowItem]) { self.storage = items }
  var startIndex: Int { storage.startIndex }
  var endIndex: Int { storage.endIndex }
  subscript(position: Int) -> KeyedRowItem { storage[position] }
}

@AppActor
@Observable
private final class KeyedListModel {
  var items: [KeyedRowItem] = (0..<80).map { KeyedRowItem(id: "item-\($0)") }
  var refItems = ReferenceRowCollection((0..<80).map { KeyedRowItem(id: "item-\($0)") })
  var showList = true
  var texts: [String: String] = ["item-0": "base"]
}

private struct KeyedVirtualListView: View {
  let model: KeyedListModel
  let list: ListController
  let focusStore: FocusBindingStore<String?>?
  let useLazyStack: Bool
  let useRefCollection: Bool

  var body: some View {
    if model.showList {
      if useRefCollection {
        List(model.refItems, controller: list, estimatedRowHeight: 40) { item in
          rowView(item, explicitIDs: false)
        }.frame(width: 280, height: 120).id("keyed-rows").accessibilityLabel("Keyed rows")
      } else if useLazyStack {
        LazyVStack(model.items, controller: list, estimatedItemHeight: 40) { item in
          rowView(item, explicitIDs: false)
        }.frame(width: 280, height: 120).id("keyed-rows").accessibilityLabel("Keyed rows")
      } else {
        List(model.items, controller: list, estimatedRowHeight: 40) { item in
          rowView(item, explicitIDs: true)
        }.frame(width: 280, height: 120).id("keyed-rows").accessibilityLabel("Keyed rows")
      }
    }
  }

  @ViewBuilder
  private func rowView(_ item: KeyedRowItem, explicitIDs: Bool) -> some View {
    let binding = Binding(
      get: { model.texts[item.id] ?? "base" }, set: { model.texts[item.id] = $0 }
    )
    if explicitIDs {
      HStack {
        if let focusStore {
          TextField("Item", text: binding)
            .focused(focusStore.binding, equals: item.id)
            .id("field-\(item.id)").accessibilityLabel(item.id)
        } else {
          TextField("Item", text: binding).id("field-\(item.id)").accessibilityLabel(item.id)
        }
      }.frame(height: 40).id("row-\(item.id)")
    } else {
      HStack {
        TextField("Item", text: binding).accessibilityLabel(item.id)
      }.frame(height: 40)
    }
  }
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

  @Test("Offscreen virtual IME honors disabled, read-only, modal, removed, shrink, focus-state")
  func virtualSessionBoundaries() async throws {
    enum CaseKind {
      case disabled, readOnly, modal, removedField, removedDirect, shrunk, removedList, blurState
    }
    let cases: [CaseKind] = [
      .disabled, .readOnly, .modal, .removedField, .removedDirect, .shrunk, .removedList,
      .blurState,
    ]
    for kind in cases {
      let model = VirtualBoundaryModel()
      model.targetRow = kind == .shrunk ? 90 : 5
      model.directRow = kind == .removedDirect
      let sections =
        kind == .shrunk
        ? [] : [ListSectionDescriptor(id: "s0", headerHeight: 24, startIndex: 0, rowCount: 100)]
      let controller = TextFieldController(text: "base")
      let list = ListController(
        count: 100, estimatedRowHeight: 40, viewportExtent: 120, overscan: 1
      )
      let focusStore = FocusBindingStore<Bool>()
      let view = VirtualBoundaryView(
        model: model, controller: controller, list: list, focusStore: focusStore, sections: sections
      )
      let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
      _ = await host.commit(at: 0)
      _ = list.scrollTo(rowIndex: model.targetRow, anchor: .top)
      _ = await host.commit(at: 0.05)
      #expect(await host.invokeSemanticAction(.focus, on: "name"))
      let nameID = try #require(host.nodeID(forKey: "name"))
      let awayRow = kind == .shrunk ? 0 : 50
      if kind == .readOnly {
        host.semanticTree.nodes[SemanticNodeID(nameID.rawValue)]?.states.insert(.readOnly)
        #expect(host.activeTextInputSession == .inactive)
        _ = list.scrollTo(rowIndex: awayRow, anchor: .top)
        _ = await host.commit(at: 0.1)
        try await host.dispatch(.ime(.commit("blocked")), at: 0.12)
        try await host.dispatch(.key(KeyEvent(code: .x, text: "x", timestamp: 0.14)), at: 0.14)
        #expect(host.activeTextInputSession == .inactive && controller.text == "base")
        continue
      }
      try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
      _ = await host.commit(at: 0.2)
      _ = list.scrollTo(rowIndex: awayRow, anchor: .top)
      _ = await host.commit(at: 0.3)
      // Section header (setSize=1) must not cancel row 5 offscreen composition.
      #expect(host.activeTextInputSession == .active(anchor: nil) && controller.edit.isComposing)
      switch kind {
      case .disabled: model.listDisabled = true
      case .modal: model.showModal = true
      case .removedField, .removedDirect:
        model.showField = false
        _ = list.scrollTo(rowIndex: model.targetRow, anchor: .top)
      case .shrunk: model.count = 50
      case .removedList: model.showList = false
      case .blurState: focusStore.value = false
      case .readOnly: break
      }
      _ = await host.commit(at: 0.4)
      #expect(host.activeTextInputSession == .inactive && host.activeTextInputAnchor == nil)
      #expect(!controller.edit.isComposing && controller.text == "base")
      let expected = kind == .modal ? host.semanticTree.node(forKey: "close-modal")?.id : nil
      #expect(host.focusedNodeID == expected)
    }
  }

  @Test("Offscreen preedit follows its row key and cancels if that key disappears")
  func keyedOffscreenRowIdentityChanges() async throws {
    enum Mutation { case delete, replace, shift, replaceAndRemountLazyStack, emptyRefAndUnmount }
    let mutations: [Mutation] = [
      .delete, .replace, .shift, .replaceAndRemountLazyStack, .emptyRefAndUnmount,
    ]
    for mutation in mutations {
      let model = KeyedListModel()
      let list = ListController(count: 80, estimatedRowHeight: 40, viewportExtent: 120, overscan: 1)
      let useLazyStack = mutation == .replaceAndRemountLazyStack
      let useRef = mutation == .emptyRefAndUnmount
      let view = KeyedVirtualListView(
        model: model, list: list, focusStore: nil, useLazyStack: useLazyStack,
        useRefCollection: useRef
      )
      let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
      _ = await host.commit(at: 0)
      let field0 = try #require(host.semanticTree.nodes.values.first { $0.label == "item-0" }?.id)
      #expect(await host.invokeSemanticAction(.focus, on: field0))
      try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
      _ = await host.commit(at: 0.2)
      _ = list.scrollTo(rowIndex: 60, anchor: .top)
      _ = await host.commit(at: 0.3)
      #expect(host.activeTextInputSession == .active(anchor: nil))

      switch mutation {
      case .delete: model.items.removeFirst()
      case .replace: model.items[0] = KeyedRowItem(id: "item-replaced")
      case .shift: model.items.insert(KeyedRowItem(id: "item-new"), at: 0)
      case .replaceAndRemountLazyStack:
        model.items[0] = KeyedRowItem(id: "item-replaced")
        model.texts["item-replaced"] = "base"
        _ = list.scrollTo(rowIndex: 0, anchor: .top)
      case .emptyRefAndUnmount:
        model.refItems.storage.removeAll()
        model.showList = false
      }
      _ = await host.commit(at: 0.4)
      if mutation == .shift {
        #expect(host.focusedNodeID == field0 && host.activeTextInputSession == .active(anchor: nil))
        try await host.dispatch(.ime(.commit("kept")), at: 0.5)
        #expect(model.texts["item-0"] == "basekept")
        continue
      }
      #expect(host.focusedNodeID == nil && host.activeTextInputSession == .inactive)
      try await host.dispatch(.ime(.commit("stale")), at: 0.5)
      #expect(model.texts["item-0"] == "base" && model.texts["item-60"] == nil)
      if useLazyStack { #expect(model.texts["item-replaced"] == "base") }
    }
  }

  @Test("Shared @FocusState clear-then-restore to same offscreen value keeps focus and preedit")
  func sharedFocusStoreClearThenRestoreOffscreen() async throws {
    let model = KeyedListModel()
    let list = ListController(count: 80, estimatedRowHeight: 40, viewportExtent: 120, overscan: 1)
    let focusStore = FocusBindingStore<String?>()
    let view = KeyedVirtualListView(
      model: model, list: list, focusStore: focusStore, useLazyStack: false,
      useRefCollection: false
    )
    let host = await SerenaAppHost.start(root: view, width: 300, height: 160)
    _ = await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.focus, on: "field-item-0"))
    let focused = try #require(host.focusedNodeID)
    try await host.dispatch(.ime(.preedit("draft", 0..<5)), at: 0.1)
    _ = await host.commit(at: 0.2)
    _ = list.scrollTo(rowIndex: 60, anchor: .top)
    _ = await host.commit(at: 0.3)
    #expect(host.focusedNodeID == focused && focusStore.value == "item-0")

    focusStore.value = nil
    focusStore.value = "item-0"
    _ = await host.commit(at: 0.4)
    #expect(host.focusedNodeID == focused && focusStore.value == "item-0")
    #expect(host.activeTextInputSession == .active(anchor: nil))
    try await host.dispatch(.ime(.commit("kept")), at: 0.5)
    #expect(model.texts["item-0"] == "basekept")

    focusStore.value = nil
    _ = await host.commit(at: 0.6)
    #expect(host.focusedNodeID == nil && host.activeTextInputSession == .inactive)
  }

  @Test("PreCommitFocusSnapshot.isRowRemoved honors container setSize and children truth table")
  func isRowRemovedContainerTruthTable() {
    let containerID = NodeID(10)
    let semanticContainerID = SemanticNodeID(containerID.rawValue)
    let childID = SemanticNodeID(40)
    let snapshot = PreCommitFocusSnapshot(
      nodeID: SemanticNodeID(30), virtualScrollContainerID: containerID,
      rowNodeID: SemanticNodeID(20), rowIdentity: nil, isReadOnly: false,
      focusTarget: .focused(nodeID: SemanticNodeID(30), scopeID: nil), action: nil,
      statePath: nil, focusRegistrations: []
    )
    let scrollHost = ScrollHostBucket()
    let child = SemanticNode(id: childID, role: .listItem)
    let cases: [(setSize: Int?, hasChildren: Bool, expected: Bool)] = [
      (0, false, true), (0, true, true), (1, false, false),
      (1, true, false), (nil, false, true), (nil, true, false),
    ]
    for entry in cases {
      let container = SemanticNode(
        id: semanticContainerID, role: .list, setSize: entry.setSize,
        children: entry.hasChildren ? [childID] : []
      )
      let nodes = entry.hasChildren ? [container, child] : [container]
      let tree = SemanticTree(rootID: semanticContainerID, nodeList: nodes)
      #expect(snapshot.isRowRemoved(in: tree, scrollHost: scrollHost) == entry.expected)
    }
  }
}
