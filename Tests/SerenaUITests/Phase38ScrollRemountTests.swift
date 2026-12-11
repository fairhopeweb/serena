import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHost
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class RemountDemoModel {
  var badgeCount: Int = 0
  var showList: Bool = true
  var rowTexts: [Int: String] = [0: "Alpha"]
}

@Suite("Phase 38A: Virtual-Scroll CommitKind.remount & Offscreen Focus Preservation")
struct Phase38ScrollRemountTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private final class EvalTracker {
    var sidebarEvals = 0
    var realizedRows = 0
  }

  private struct SidebarView: View {
    let tracker: EvalTracker

    var body: some View {
      tracker.sidebarEvals += 1
      return VStack(spacing: 4) {
        Text("Sidebar Header")
        Text("Static Nav")
      }
      .frame(width: 160, height: 400)
      .background(Color.srgb(red: 0.12, green: 0.14, blue: 0.18))
      .id("remount-sidebar")
    }
  }

  private struct VirtualListWithSidebarView: View {
    let controller: ListController
    let model: RemountDemoModel
    let tracker: EvalTracker
    let focusStore: FocusBindingStore<Int?>

    var body: some View {
      HStack(spacing: 0) {
        ObservedSubtree(id: "sidebar-subtree") {
          SidebarView(tracker: tracker)
        }
        VStack(spacing: 0) {
          Text("Badge: \(model.badgeCount)")
            .id("badge-label")
          if model.showList {
            List(count: 10_000, controller: controller, estimatedRowHeight: 44.0, overscan: 2) {
              idx in
              tracker.realizedRows += 1
              let textBinding = Binding<String>(
                get: { model.rowTexts[idx] ?? "Row \(idx)" },
                set: { model.rowTexts[idx] = $0 }
              )
              return HStack(spacing: 8) {
                Text("#\(idx)")
                TextField("Item \(idx)", text: textBinding)
                  .focused(focusStore.binding, equals: idx)
                  .id("row-field-\(idx)")
              }
              .padding(horizontal: 8, vertical: 4)
              .id("row-\(idx)")
            }
            .frame(width: 440, height: 360)
            .id("remount-list")
          }
        }
      }
      .frame(width: 600, height: 400)
    }
  }

  private struct PureVirtualListView: View {
    let controller: ListController

    var body: some View {
      List(count: 5_000, controller: controller, estimatedRowHeight: 40.0, overscan: 2) { idx in
        let bg =
          idx.isMultiple(of: 2)
          ? Color.srgb(red: 0.18, green: 0.22, blue: 0.30)
          : Color.srgb(red: 0.24, green: 0.28, blue: 0.36)
        return HStack(spacing: 8) {
          Text("Row \(idx)")
            .foregroundStyle(.white)
        }
        .padding(horizontal: 8, vertical: 6)
        .background(bg)
        .id("pure-row-\(idx)")
      }
      .frame(width: 320, height: 240)
      .id("pure-list")
    }
  }

  @Test("EnvironmentValues and EnvironmentDependency stay within memory layout budgets")
  func environmentSizeInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("List scroll-only jump triggers .remount and skips clean ObservedSubtrees")
  @AppActor
  func listScrollTriggersRemountAndSkipsCleanSubtrees() async {
    let controller = ListController(
      count: 10_000, estimatedRowHeight: 44.0, viewportExtent: 360.0, overscan: 2
    )
    let model = RemountDemoModel()
    let tracker = EvalTracker()
    let focusStore = FocusBindingStore<Int?>()
    let host = await SerenaAppHost.start(
      root: VirtualListWithSidebarView(
        controller: controller, model: model, tracker: tracker, focusStore: focusStore
      ),
      width: 600,
      height: 400,
      preferNativeWebGPU: false
    )

    // Initial commit is always `.full`.
    _ = await host.commit(at: 0.0)
    #expect(host.lastCommitKind == .full)
    #expect(host.session.lastCommitKind == .full)
    #expect(tracker.sidebarEvals == 1)

    // Scroll-only jump triggers `.remount` and does NOT re-evaluate the clean sidebar subtree.
    _ = controller.scrollTo(rowIndex: 4_000, anchor: .top)
    _ = await host.commit(at: 0.016)
    #expect(host.lastCommitKind == .remount)
    #expect(host.session.lastCommitKind == .remount)
    #expect(tracker.sidebarEvals == 1)
    #expect(host.nodeID(forKey: "row-4000") != nil)
    #expect(host.nodeID(forKey: "row-0") == nil)

    // External `@Observable` mutation uses `.delta` (not `.remount`), still skipping clean sidebar.
    model.badgeCount += 1
    _ = await host.commit(at: 0.032)
    #expect(host.lastCommitKind == .delta)
    #expect(host.session.lastCommitKind == .delta)
    #expect(tracker.sidebarEvals == 1)

    // Another scroll-only jump returns cleanly to `.remount`.
    _ = controller.scrollTo(rowIndex: 8_500, anchor: .top)
    _ = await host.commit(at: 0.048)
    #expect(host.lastCommitKind == .remount)
    #expect(tracker.sidebarEvals == 1)
    #expect(host.nodeID(forKey: "row-8500") != nil)

    // Viewport resize is NOT scroll-only (even if combined with a scroll).
    try? await host.dispatch(.resize(width: 640, height: 420), at: 0.064)
    _ = controller.scrollTo(rowIndex: 100, anchor: .top)
    _ = await host.commit(at: 0.064)
    #expect(host.lastCommitKind != .remount)
  }

  @Test("Focused offscreen TextField and @FocusState survive scroll-out and scroll-back")
  @AppActor
  func focusedOffscreenTextFieldPreservedAcrossRemount() async throws {
    let controller = ListController(
      count: 10_000, estimatedRowHeight: 44.0, viewportExtent: 360.0, overscan: 2
    )
    let model = RemountDemoModel()
    let focusStore = FocusBindingStore<Int?>()
    let host = await SerenaAppHost.start(
      root: VirtualListWithSidebarView(
        controller: controller, model: model, tracker: EvalTracker(), focusStore: focusStore
      ),
      width: 600,
      height: 400,
      preferNativeWebGPU: false
    )

    _ = await host.commit(at: 0.0)
    guard let field0ID = host.nodeID(forKey: "row-field-0") else {
      Issue.record("Expected row-field-0 to be mounted initially")
      return
    }
    let field0SemID = SemanticNodeID(field0ID.rawValue)

    #expect(await host.invokeSemanticAction(.focus, on: field0ID))
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)

    try await host.dispatch(
      .key(KeyEvent(code: .a, text: "!", isDown: true, timestamp: 0.016)), at: 0.016)
    #expect(model.rowTexts[0] == "Alpha!")
    _ = await host.commit(at: 0.016)

    // Scroll far away so Row 0 unmounts -> `.remount` preserves focus and accepts offscreen typing.
    _ = controller.scrollTo(rowIndex: 2_500, anchor: .top)
    _ = await host.commit(at: 0.032)
    #expect(host.lastCommitKind == .remount)
    #expect(host.nodeID(forKey: "row-field-0") == nil)
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)

    try await host.dispatch(
      .key(KeyEvent(code: .b, text: "?", isDown: true, timestamp: 0.048)), at: 0.048)
    #expect(model.rowTexts[0] == "Alpha!?")

    // Scroll back to Row 0 -> remounted with focus, @FocusState, and live typing intact.
    _ = controller.scrollTo(rowIndex: 0, anchor: .top)
    _ = await host.commit(at: 0.064)
    #expect(host.nodeID(forKey: "row-field-0") == field0ID)
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)

    try await host.dispatch(
      .key(KeyEvent(code: .c, text: "+", isDown: true, timestamp: 0.080)), at: 0.080)
    #expect(model.rowTexts[0] == "Alpha!?+")

    // Explicit Escape blurs focus cleanly.
    try await host.dispatch(
      .key(KeyEvent(code: .escape, isDown: true, timestamp: 0.096)), at: 0.096)
    #expect(host.focusedNodeID == nil)
    #expect(focusStore.value == nil)
  }

  @Test("Remount scroll jump matches a full commit's framebuffer and hit-test results")
  @AppActor
  func remountMatchesFullCommitFrameAndHitTests() async throws {
    let targetRow = 1_234

    // Host A: initial commit at row 0, then `.remount` jump to `targetRow`.
    let remountController = ListController(
      count: 5_000, estimatedRowHeight: 40.0, viewportExtent: 240.0, overscan: 2
    )
    let remountHost = await SerenaAppHost.start(
      root: PureVirtualListView(controller: remountController),
      width: 320,
      height: 240,
      preferNativeWebGPU: false
    )
    _ = try await remountHost.commitAndRender(at: 0.0)
    _ = remountController.scrollTo(rowIndex: targetRow, anchor: .top)
    _ = try await remountHost.commitAndRender(at: 0.016)
    #expect(remountHost.lastCommitKind == .remount)

    // Host B: fresh full commit directly at `targetRow`.
    let fullController = ListController(
      count: 5_000, estimatedRowHeight: 40.0, viewportExtent: 240.0, overscan: 2
    )
    _ = fullController.scrollTo(rowIndex: targetRow, anchor: .top)
    let fullHost = await SerenaAppHost.start(
      root: PureVirtualListView(controller: fullController),
      width: 320,
      height: 240,
      preferNativeWebGPU: false
    )
    _ = try await fullHost.commitAndRender(at: 0.016)
    #expect(fullHost.lastCommitKind == .full)

    let remountFB = await remountHost.pipeline.framebuffer()
    let fullFB = await fullHost.pipeline.framebuffer()
    #expect(remountFB.width == fullFB.width)
    #expect(remountFB.height == fullFB.height)
    #expect(remountFB.bytes == fullFB.bytes)

    // Hit-testing every visible row position matches exactly.
    for rowOffset in 0..<6 {
      let y = Float(rowOffset) * 40.0 + 20.0
      let remountHit = await remountHost.pick(at: SIMD2(100, y))
      let fullHit = await fullHost.pick(at: SIMD2(100, y))
      let expectedKey = "pure-row-\(targetRow + rowOffset)"
      #expect(remountHit.hits.contains(where: { $0.key == expectedKey }))
      #expect(fullHit.hits.contains(where: { $0.key == expectedKey }))
      #expect(remountHit.hits.map(\.key) == fullHit.hits.map(\.key))
    }
  }
}

extension Phase38ScrollRemountTests {
  private struct VirtualButtonListView: View {
    let controller: ListController
    let focusStore: FocusBindingStore<Int?>

    var body: some View {
      List(count: 1_000, controller: controller, estimatedRowHeight: 40.0, overscan: 2) { idx in
        Button("Row \(idx)") {}
          .focused(focusStore.binding, equals: idx)
          .id("row-button-\(idx)")
      }
      .frame(width: 320, height: 240)
      .id("button-list")
    }
  }

  @Test("Offscreen focused TextField survives non-scroll commits, caret edits, and IME cancel")
  @AppActor
  func offscreenFocusedTextFieldSurvivesNonScrollCommitsAndIMECancel() async throws {
    let controller = ListController(
      count: 10_000, estimatedRowHeight: 44.0, viewportExtent: 360.0, overscan: 2
    )
    let model = RemountDemoModel()
    let focusStore = FocusBindingStore<Int?>()
    let host = await SerenaAppHost.start(
      root: VirtualListWithSidebarView(
        controller: controller, model: model, tracker: EvalTracker(), focusStore: focusStore
      ),
      width: 600,
      height: 400,
      preferNativeWebGPU: false
    )

    _ = await host.commit(at: 0.0)
    let field0ID = try #require(host.nodeID(forKey: "row-field-0"))
    let field0SemID = SemanticNodeID(field0ID.rawValue)
    let statePath = try #require(host.subtreeCache.textFieldStatePathsByNodeID[field0ID])
    let initialCtrl: TextFieldController = try #require(
      host.subtreeCache.viewStateStore.existingEntry(at: statePath, slot: 0)
    )

    #expect(await host.invokeSemanticAction(.focus, on: field0ID))
    _ = await host.commit(at: 0.008)
    _ = controller.scrollTo(rowIndex: 2_500, anchor: .top)
    _ = await host.commit(at: 0.016)
    #expect(host.lastCommitKind == .remount)
    #expect(host.focusedNodeID == field0SemID)
    #expect(
      host.tables.offscreenFocus?.virtualScrollContainerID == host.nodeID(forKey: "remount-list")
    )

    // Type while offscreen, commit while still offscreen, then mutate unrelated state and commit.
    try await host.dispatch(
      .key(KeyEvent(code: .a, text: "X", isDown: true, timestamp: 0.032)), at: 0.032
    )
    #expect(model.rowTexts[0] == "AlphaX")
    _ = await host.commit(at: 0.032)
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)
    #expect(host.subtreeCache.viewStateStore.containsPath(statePath))

    model.badgeCount += 1
    _ = await host.commit(at: 0.048)
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)
    #expect(host.subtreeCache.viewStateStore.containsPath(statePath))

    // Start offscreen IME preedit, then scroll back and verify the controller instance persisted.
    try await host.dispatch(.ime(.preedit("ka", 0..<2)), at: 0.064)
    #expect(initialCtrl.edit.isComposing)
    _ = controller.scrollTo(rowIndex: 0, anchor: .top)
    _ = await host.commit(at: 0.080)
    let remountedCtrl: TextFieldController = try #require(
      host.subtreeCache.viewStateStore.existingEntry(at: statePath, slot: 0)
    )
    #expect(ObjectIdentifier(remountedCtrl) == ObjectIdentifier(initialCtrl))
    #expect(host.focusedNodeID == field0SemID)
    #expect(focusStore.value == 0)

    // Scroll offscreen again with IME preedit active, then blur and verify IME cancels cleanly.
    _ = controller.scrollTo(rowIndex: 2_500, anchor: .top)
    _ = await host.commit(at: 0.096)
    try await host.dispatch(.ime(.preedit("ni", 0..<2)), at: 0.112)
    #expect(initialCtrl.edit.isComposing)
    try await host.dispatch(.focusChange(false), at: 0.128)
    #expect(host.focusedNodeID == nil)
    #expect(focusStore.value == nil)
    #expect(!initialCtrl.edit.isComposing)
  }

  @Test("Unmounting owning List clears offscreen focus, @FocusState, and prunes controller state")
  @AppActor
  func unmountingOwningListClearsOffscreenFocusAndPrunesController() async throws {
    let controller = ListController(
      count: 10_000, estimatedRowHeight: 44.0, viewportExtent: 360.0, overscan: 2
    )
    let model = RemountDemoModel()
    let focusStore = FocusBindingStore<Int?>()
    let host = await SerenaAppHost.start(
      root: VirtualListWithSidebarView(
        controller: controller, model: model, tracker: EvalTracker(), focusStore: focusStore
      ),
      width: 600,
      height: 400,
      preferNativeWebGPU: false
    )

    _ = await host.commit(at: 0.0)
    let field0ID = try #require(host.nodeID(forKey: "row-field-0"))
    let statePath = try #require(host.subtreeCache.textFieldStatePathsByNodeID[field0ID])
    let ctrl: TextFieldController = try #require(
      host.subtreeCache.viewStateStore.existingEntry(at: statePath, slot: 0)
    )

    #expect(await host.invokeSemanticAction(.focus, on: field0ID))
    _ = controller.scrollTo(rowIndex: 2_500, anchor: .top)
    _ = await host.commit(at: 0.016)
    try await host.dispatch(.ime(.preedit("ha", 0..<2)), at: 0.032)
    #expect(ctrl.edit.isComposing)
    #expect(host.focusedNodeID == SemanticNodeID(field0ID.rawValue))
    #expect(focusStore.value == 0)

    // Unmount the entire List while Row 0 is offscreen-focused.
    model.showList = false
    _ = await host.commit(at: 0.048)
    #expect(host.focusedNodeID == nil)
    #expect(focusStore.value == nil)
    #expect(host.tables.offscreenFocus == nil)
    #expect(!host.subtreeCache.viewStateStore.containsPath(statePath))
    #expect(host.subtreeCache.retainedTextEdits[field0ID] == nil)
    #expect(host.subtreeCache.textFieldStatePathsByNodeID[field0ID] == nil)
    #expect(!ctrl.edit.isComposing)
  }

  @Test("Escape blurs an offscreen focused non-text control cleanly")
  @AppActor
  func escapeBlursOffscreenFocusedNonTextControl() async throws {
    let controller = ListController(
      count: 1_000, estimatedRowHeight: 40.0, viewportExtent: 240.0, overscan: 2
    )
    let focusStore = FocusBindingStore<Int?>()
    let host = await SerenaAppHost.start(
      root: VirtualButtonListView(controller: controller, focusStore: focusStore),
      width: 320,
      height: 240,
      preferNativeWebGPU: false
    )

    _ = await host.commit(at: 0.0)
    let button0ID = try #require(host.nodeID(forKey: "row-button-0"))
    #expect(await host.invokeSemanticAction(.focus, on: button0ID))
    #expect(host.focusedNodeID == SemanticNodeID(button0ID.rawValue))
    #expect(focusStore.value == 0)
    _ = await host.commit(at: 0.008)

    _ = controller.scrollTo(rowIndex: 500, anchor: .top)
    _ = await host.commit(at: 0.016)
    #expect(host.lastCommitKind == .remount)
    #expect(host.nodeID(forKey: "row-button-0") == nil)
    #expect(host.focusedNodeID == SemanticNodeID(button0ID.rawValue))
    #expect(focusStore.value == 0)

    try await host.dispatch(
      .key(KeyEvent(code: .escape, isDown: true, timestamp: 0.032)), at: 0.032
    )
    #expect(host.focusedNodeID == nil)
    #expect(host.tables.offscreenFocus == nil)
    #expect(focusStore.value == nil)
  }

  @Test("LoweredNode.ensureExtras and ActionRecord.ensureExtras reuse unique boxes and CoW clone")
  @AppActor
  func loweredNodeAndActionExtrasCoWUniqueness() throws {
    let sem = SemanticNodeSpec(
      id: SemanticNodeID(10),
      key: nil,
      role: .generic,
      label: nil,
      value: nil,
      description: nil,
      states: [],
      supportedActions: [],
      liveRegion: .off,
      setIndex: nil,
      setSize: nil,
      textSelection: nil,
      provenance: SourceProvenance(),
      childIDs: []
    )
    var node = LoweredNode(
      descriptor: NodeDescriptor(id: NodeID(10)),
      semantic: sem,
      children: []
    )
    #expect(node.extras == nil)

    node.action = ActionRecord(nodeID: NodeID(10), key: "a", disabled: false, scrollEnabled: false)
    let idAfterAction = ObjectIdentifier(try #require(node.extras))

    node.lifecycle = NodeLifecycleSpec()
    let idAfterLifecycle = ObjectIdentifier(try #require(node.extras))
    #expect(idAfterLifecycle == idAfterAction)

    let store = FocusBindingStore<Bool>()
    let reg = FocusBindingRegistration(
      storeID: ObjectIdentifier(store),
      store: store,
      matchesCurrentProgrammaticValue: { false },
      syncMatchedFromHost: {}
    )
    node.focusRegistrations.append(reg)
    let idAfterFocus = ObjectIdentifier(try #require(node.extras))
    #expect(idAfterFocus == idAfterAction)

    // Copying shares the extras box until mutation, then clones without affecting original.
    var copy = node
    #expect(ObjectIdentifier(try #require(copy.extras)) == idAfterAction)
    copy.selectionTag = AnyHashable("tag-copy")
    #expect(ObjectIdentifier(try #require(copy.extras)) != idAfterAction)
    #expect(node.selectionTag == nil)
    #expect(copy.selectionTag == AnyHashable("tag-copy"))

    // ActionRecord.interactionExtras also reuses when unique and clones when shared.
    var action = ActionRecord(nodeID: NodeID(10), key: "a", disabled: false, scrollEnabled: false)
    action.cursorStyle = CursorStyle.pointer
    let actionExtrasID = ObjectIdentifier(try #require(action.interactionExtras))
    action.isWindowDragRegion = true
    #expect(ObjectIdentifier(try #require(action.interactionExtras)) == actionExtrasID)

    var actionCopy = action
    actionCopy.cursorStyle = CursorStyle.text
    #expect(ObjectIdentifier(try #require(actionCopy.interactionExtras)) != actionExtrasID)
    #expect(action.cursorStyle == CursorStyle.pointer)
    #expect(actionCopy.cursorStyle == CursorStyle.text)
  }
}
