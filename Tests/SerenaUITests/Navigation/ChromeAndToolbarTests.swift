import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Inspector Fixtures

@AppActor
@Observable
private final class InspectorHostModel {
  var isPresented = false
  var useFixedWidth = false
  var fixedWidth: Float = 300
}

private struct InspectorMainCounterView: View {
  @State private var count = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("count:\(count)").id("insp-main-count")
      Button("Bump") { count += 1 }.id("insp-main-bump")
    }
    .padding(8)
  }
}

private struct InspectorPaneBodyView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Inspector Details").id("insp-detail-title")
      Button("Close Inspector") { dismiss() }.id("insp-close-btn")
    }
    .padding(8)
  }
}

private struct InspectorDemoView: View {
  @Bindable var model: InspectorHostModel

  var body: some View {
    InspectorMainCounterView()
      .frame(width: 800, height: 400)
      .id("insp-host")
      .inspector(isPresented: $model.isPresented) {
        if model.useFixedWidth {
          InspectorPaneBodyView()
            .inspectorColumnWidth(model.fixedWidth)
        } else {
          InspectorPaneBodyView()
            .inspectorColumnWidth(min: 180, ideal: 280, max: 340)
        }
      }
  }
}

// MARK: - ContextMenu & Help Fixtures

@AppActor
@Observable
private final class ChromeHostModel {
  var menuAction = "none"
  var hoverEvents: [Bool] = []
  var helpAnchorY: Float = 120
}

private struct ContextMenuDemoView: View {
  let model: ChromeHostModel

  var body: some View {
    Box {
      Text("Right-click target")
        .padding(12)
        .frame(width: 180, height: 48)
        .focusable(true)
        .id("ctx-target")
        .contextMenu {
          Button("Rename") { model.menuAction = "rename" }.id("ctx-rename")
          Divider()
          Button("Delete", role: .destructive) { model.menuAction = "delete" }.id("ctx-delete")
        }
        .position(.absolute, insets: PositionInsets(top: 40, left: 40))
    }
    .frame(width: 400, height: 280)
  }
}

private struct HelpDemoView: View {
  let model: ChromeHostModel

  var body: some View {
    Box {
      Button("Sync") {}
        .onHover { model.hoverEvents.append($0) }
        .id("help-btn")
        .help("Synchronize workspace with remote")
        .position(.absolute, insets: PositionInsets(top: model.helpAnchorY, left: 60))
    }
    .frame(width: 400, height: 240)
  }
}

// MARK: - Searchable & Toolbar Fixtures

@AppActor
@Observable
private final class SearchToolbarHostModel {
  var query = ""
  var showExtra = true
  var isEditing = false
  var log: [String] = []
  let items = ["Alpha", "Bravo", "Charlie", "Delta"]
}

private struct StandaloneSearchView: View {
  @Bindable var model: SearchToolbarHostModel

  var body: some View {
    let needle = model.query.lowercased()
    let filtered = model.items.filter { item in
      needle.isEmpty || item.lowercased().contains(needle)
    }
    VStack(alignment: .leading, spacing: 4) {
      Text("matches:\(filtered.count)").id("standalone-search-count")
      ForEach(filtered, id: \.self) { item in
        Text(item).id("item-\(item)")
      }
    }
    .frame(width: 360, height: 240)
    .searchable(text: $model.query, prompt: "Filter items")
  }
}

private struct NavSearchToolbarView: View {
  @Bindable var model: SearchToolbarHostModel

  var body: some View {
    NavigationStack {
      let needle = model.query.lowercased()
      let filtered = model.items.filter { item in
        needle.isEmpty || item.lowercased().contains(needle)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text("nav-matches:\(filtered.count)").id("nav-search-count")
      }
      .navigationTitle("Catalog")
      .searchable(text: $model.query, prompt: "Search catalog")
      .toolbar {
        ToolbarItem(id: "tb-nav", placement: .navigation) {
          Button("Menu") { model.log.append("menu") }.id("tb-menu-btn")
        }
        ToolbarItem(placement: .status) {
          Text("Online").id("tb-status")
        }
        if model.showExtra {
          ToolbarItem(placement: .primaryAction) {
            Button("Refresh") { model.log.append("refresh") }.id("tb-refresh-btn")
          }
        }
        ToolbarSpacer()
        if model.isEditing {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { model.log.append("done") }.id("tb-done-btn")
          }
        } else {
          ToolbarItem(placement: .primaryAction) {
            Button("Edit") { model.log.append("edit") }.id("tb-edit-btn")
          }
        }
        ToolbarItem(placement: .bottomBar) {
          Text("FooterStatus").id("tb-bottom-status")
        }
        ToolbarSpacer(placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
          Button("Export") { model.log.append("export") }.id("tb-bottom-export")
        }
      }
    }
    .frame(width: 640, height: 320)
  }
}

private struct StandaloneToolbarView: View {
  @Bindable var model: SearchToolbarHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Body").id("standalone-tb-body")
    }
    .frame(width: 480, height: 240)
    .toolbar {
      ToolbarItem(placement: .navigation) {
        Button("Left") { model.log.append("left") }.id("st-left")
      }
      ToolbarItem(placement: .primaryAction) {
        Button("Right") { model.log.append("right") }.id("st-right")
      }
      ToolbarItem(placement: .bottomBar) {
        Button("Bottom") { model.log.append("bottom") }.id("st-bottom")
      }
    }
  }
}

// MARK: - Pushed Destination Toolbar Environment Fixtures (Blocker 5b)

@AppActor
@Observable
private final class DestToolbarEnvModel {
  var tag: String
  var saveCount = 0

  init(tag: String) {
    self.tag = tag
  }
}

private struct DestToolbarActionButton: View {
  @Environment(DestToolbarEnvModel.self) private var destModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    HStack(alignment: .center, spacing: 6) {
      Button("Save \(destModel.tag)") { destModel.saveCount += 1 }
        .id("dest-tb-save")
      Button("Pop \(destModel.tag)") { dismiss() }
        .id("dest-tb-pop")
    }
  }
}

private struct DestToolbarHostView: View {
  let destModel: DestToolbarEnvModel

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 6) {
        Text("Root Screen").id("dest-tb-root")
        NavigationLink("Push Detail") {
          VStack(alignment: .leading, spacing: 6) {
            Text("Detail Body").id("dest-tb-detail")
          }
          .navigationTitle("Detail")
          .toolbar {
            ToolbarItem(placement: .primaryAction) {
              DestToolbarActionButton()
            }
          }
          .environment(destModel)
        }
        .id("dest-tb-push")
      }
      .navigationTitle("Home")
    }
    .frame(width: 560, height: 300)
  }
}

// MARK: - Tests

@Suite("Chrome (.inspector, .contextMenu, .help, .searchable, .toolbar)")
struct ChromeAndToolbarTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Inspector toggles side pane preserving state, honors fixed/adaptive widths and dismiss()")
  @AppActor
  func inspectorToggleWidthsAndDismiss() async throws {
    let model = InspectorHostModel()
    let host = await SerenaAppHost.start(
      root: InspectorDemoView(model: model),
      width: 800,
      height: 400
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "insp-host.inspector") == nil)
    #expect(await host.invokeSemanticAction(.press, on: "insp-main-bump") == true)
    _ = try await host.commitAndRender(at: 0.016)
    #expect(host.semanticTree.node(forKey: "insp-main-count")?.label == "count:1")

    // Open adaptive inspector -> main @State preserved, width resolves to ideal 280 at 800px.
    model.isPresented = true
    _ = try await host.commitAndRender(at: 0.032)
    #expect(host.semanticTree.node(forKey: "insp-main-count")?.label == "count:1")
    let paneNode = try #require(host.semanticTree.node(forKey: "insp-host.inspector"))
    #expect(paneNode.role == .group && paneNode.label == "Inspector")
    let adaptiveRect = try #require(host.layoutRect(forKey: "insp-host.inspector"))
    #expect(abs(adaptiveRect.width - 280) <= 1.0)

    // Narrow viewport adaptively clamps flexible inspector down to min 180.
    try await host.dispatch(.resize(width: 400, height: 400), at: 0.04)
    _ = try await host.commitAndRender(at: 0.048)
    let narrowRect = try #require(host.layoutRect(forKey: "insp-host.inspector"))
    #expect(abs(narrowRect.width - 180) <= 1.0)

    // Restore viewport & test fixed width 300.
    try await host.dispatch(.resize(width: 800, height: 400), at: 0.056)
    model.useFixedWidth = true
    model.fixedWidth = 300
    _ = try await host.commitAndRender(at: 0.064)
    let fixedRect = try #require(host.layoutRect(forKey: "insp-host.inspector"))
    #expect(abs(fixedRect.width - 300) <= 1.0)

    // @Environment(\.dismiss) closes inspector while keeping main state intact.
    #expect(await host.invokeSemanticAction(.press, on: "insp-close-btn") == true)
    #expect(model.isPresented == false)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(host.semanticTree.node(forKey: "insp-host.inspector") == nil)
    #expect(host.semanticTree.node(forKey: "insp-main-count")?.label == "count:1")
  }

  @Test("ContextMenu opens on right-click, Shift+F10, showContextMenu and closes cleanly")
  @AppActor
  func contextMenuTriggersAndDismissal() async throws {
    let model = ChromeHostModel()
    let host = await SerenaAppHost.start(
      root: ContextMenuDemoView(model: model),
      width: 400,
      height: 280
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") == nil)

    // Right-click (.secondary) inside target opens menu anchored near click point.
    let clickPt = SIMD2<Float>(80, 60)
    try await host.dispatch(
      .pointer(PointerEvent(position: clickPt, button: .secondary, phase: .down, timestamp: 0.02)),
      at: 0.02
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: clickPt, button: .secondary, phase: .up, timestamp: 0.03)),
      at: 0.03
    )
    _ = try await host.commitAndRender(at: 0.04)
    let menuNode = try #require(host.semanticTree.node(forKey: "ctx-target.contextMenu"))
    #expect(menuNode.role == .menu)
    let menuRect = try #require(host.layoutRect(forKey: "ctx-target.contextMenu"))
    #expect(menuRect.x >= 78 && menuRect.y >= 60)
    #expect(host.semanticTree.node(forKey: "ctx-rename")?.role == .menuItem)

    // Activating menu item executes handler and closes menu.
    #expect(await host.invokeSemanticAction(.press, on: "ctx-rename") == true)
    #expect(model.menuAction == "rename")
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") == nil)

    // Shift+F10 on focused target opens context menu; Escape dismisses it.
    #expect(await host.invokeSemanticAction(.focus, on: "ctx-target") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .f10, modifiers: [.shift], isDown: true, timestamp: 0.06)),
      at: 0.06
    )
    _ = try await host.commitAndRender(at: 0.07)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") != nil)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.08)), at: 0.08)
    _ = try await host.commitAndRender(at: 0.09)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") == nil)

    // Semantic .showContextMenu opens menu; outside click closes it.
    #expect(await host.invokeSemanticAction(.showContextMenu, on: "ctx-target") == true)
    _ = try await host.commitAndRender(at: 0.10)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") != nil)
    let outsidePt = SIMD2<Float>(380, 260)
    try await host.dispatch(
      .pointer(PointerEvent(position: outsidePt, button: .primary, phase: .down, timestamp: 0.11)),
      at: 0.11
    )
    _ = try await host.commitAndRender(at: 0.12)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") == nil)

    // Shift+F10 -> ArrowDown x2 -> Enter invokes Delete and closes menu.
    #expect(await host.invokeSemanticAction(.focus, on: "ctx-target") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .f10, modifiers: [.shift], isDown: true, timestamp: 0.13)),
      at: 0.13
    )
    _ = try await host.commitAndRender(at: 0.14)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.15)),
      at: 0.15
    )
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.16)),
      at: 0.16
    )
    try await host.dispatch(.key(KeyEvent(code: .enter, isDown: true, timestamp: 0.17)), at: 0.17)
    #expect(model.menuAction == "delete")
    _ = try await host.commitAndRender(at: 0.18)
    #expect(host.semanticTree.node(forKey: "ctx-target.contextMenu") == nil)
  }

  @Test("Help shows auto-anchored tooltip on hover without stealing hit-testing")
  @AppActor
  func helpTooltipHoverHitTestingAndFlip() async throws {
    let model = ChromeHostModel()
    let host = await SerenaAppHost.start(root: HelpDemoView(model: model), width: 400, height: 240)

    _ = try await host.commitAndRender(at: 0.0)
    let btnNode = try #require(host.semanticTree.node(forKey: "help-btn"))
    #expect(btnNode.description == "Synchronize workspace with remote")
    #expect(host.semanticTree.node(forKey: "help-btn.help") == nil)

    // Ordinary hover is immediate, but a tooltip waits for the pointer to rest.
    let btnRect = try #require(host.layoutRect(forKey: "help-btn"))
    let insidePt = SIMD2<Float>(btnRect.x + 12, btnRect.y + btnRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: insidePt, phase: .moved, timestamp: 0.02)),
      at: 0.02
    )
    _ = try await host.commitAndRender(at: 0.03)
    #expect(model.hoverEvents == [true])
    #expect(host.semanticTree.node(forKey: "help-btn.help") == nil)
    _ = try await host.renderFrame(at: 0.53)
    let tipRect = try #require(host.layoutRect(forKey: "help-btn.help"))
    #expect(tipRect.y + tipRect.height <= btnRect.y + 1.0)

    // Tooltip never steals hit-testing (allowsHitTesting == false).
    let tipCenter = SIMD2<Float>(tipRect.x + tipRect.width * 0.5, tipRect.y + tipRect.height * 0.5)
    let pickAtTip = await host.pick(at: tipCenter)
    #expect(!pickAtTip.hits.map(\.key).contains("help-btn.help"))

    // Hover exit hides tooltip cleanly.
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2<Float>(380, 220), phase: .moved)), at: 0.6
    )
    _ = try await host.commitAndRender(at: 0.61)
    #expect(model.hoverEvents == [true, false])
    #expect(host.semanticTree.node(forKey: "help-btn.help") == nil)

    // Anchor near top edge -> tooltip flips below anchor.
    model.helpAnchorY = 4
    _ = try await host.commitAndRender(at: 0.7)
    let topBtnRect = try #require(host.layoutRect(forKey: "help-btn"))
    let topCenter = topBtnRect.origin + topBtnRect.size / 2
    try await host.dispatch(.pointer(.init(position: topCenter, phase: .moved)), at: 0.71)
    _ = try await host.commitAndRender(at: 1.22)
    let flippedTip = try #require(host.layoutRect(forKey: "help-btn.help"))
    #expect(flippedTip.y >= topBtnRect.y + topBtnRect.height)
  }

  @Test("Searchable and Toolbar work in NavigationStack and standalone without duplicates")
  @AppActor
  func searchableAndToolbarNavigationAndStandalone() async throws {
    // 1. Standalone .searchable outside NavigationStack.
    let standaloneModel = SearchToolbarHostModel()
    let standaloneHost = await SerenaAppHost.start(
      root: StandaloneSearchView(model: standaloneModel),
      width: 360,
      height: 240
    )
    _ = try await standaloneHost.commitAndRender(at: 0.0)
    let countKey = "standalone-search-count"
    #expect(standaloneHost.semanticTree.node(forKey: countKey)?.label == "matches:4")
    #expect(
      await standaloneHost.invokeSemanticAction(.setValue, on: "searchable.field", value: "brav")
        == true
    )
    _ = try await standaloneHost.commitAndRender(at: 0.016)
    #expect(standaloneModel.query == "brav")
    #expect(standaloneHost.semanticTree.node(forKey: countKey)?.label == "matches:1")
    #expect(await standaloneHost.invokeSemanticAction(.press, on: "searchable.field.clear") == true)
    _ = try await standaloneHost.commitAndRender(at: 0.032)
    #expect(standaloneModel.query.isEmpty)
    #expect(standaloneHost.semanticTree.node(forKey: countKey)?.label == "matches:4")

    // 2. NavigationStack hosts title, search, and top toolbar items, plus bottomBar strip.
    let navModel = SearchToolbarHostModel()
    let navHost = await SerenaAppHost.start(
      root: NavSearchToolbarView(model: navModel),
      width: 640,
      height: 320
    )
    _ = try await navHost.commitAndRender(at: 0.0)
    let searchFieldCount = navHost.semanticTree.nodes.values.count { $0.role == .textField }
    #expect(searchFieldCount == 1)
    #expect(navHost.semanticTree.node(forKey: "toolbar.topBar") == nil)
    #expect(navHost.semanticTree.node(forKey: "toolbar.bottomBar") != nil)
    #expect(navHost.semanticTree.node(forKey: "tb-menu-btn") != nil)
    #expect(navHost.semanticTree.node(forKey: "tb-refresh-btn") != nil)
    #expect(navHost.semanticTree.node(forKey: "tb-edit-btn") != nil)
    #expect(navHost.semanticTree.node(forKey: "tb-done-btn") == nil)

    // Conditional ToolbarContentBuilder branches update live.
    navModel.showExtra = false
    navModel.isEditing = true
    _ = try await navHost.commitAndRender(at: 0.016)
    #expect(navHost.semanticTree.node(forKey: "tb-refresh-btn") == nil)
    #expect(navHost.semanticTree.node(forKey: "tb-edit-btn") == nil)
    #expect(await navHost.invokeSemanticAction(.press, on: "tb-done-btn") == true)
    #expect(await navHost.invokeSemanticAction(.press, on: "tb-bottom-export") == true)
    #expect(navModel.log == ["done", "export"])

    // 3. Standalone .toolbar outside NavigationStack renders top + bottom toolbar strips.
    let stModel = SearchToolbarHostModel()
    let stHost = await SerenaAppHost.start(
      root: StandaloneToolbarView(model: stModel),
      width: 480,
      height: 240
    )
    _ = try await stHost.commitAndRender(at: 0.0)
    #expect(stHost.semanticTree.node(forKey: "toolbar.topBar")?.role == .toolbar)
    #expect(stHost.semanticTree.node(forKey: "toolbar.bottomBar")?.role == .toolbar)
    #expect(await stHost.invokeSemanticAction(.press, on: "st-left") == true)
    #expect(await stHost.invokeSemanticAction(.press, on: "st-right") == true)
    #expect(await stHost.invokeSemanticAction(.press, on: "st-bottom") == true)
    #expect(stModel.log == ["left", "right", "bottom"])
  }

  @Test("Toolbar on pushed NavigationStack destination preserves @Environment(Model) and dismiss")
  @AppActor
  func pushedDestinationToolbarPreservesCapturedEnvironmentAndDismiss() async throws {
    let destModel = DestToolbarEnvModel(tag: "v42")
    let host = await SerenaAppHost.start(
      root: DestToolbarHostView(destModel: destModel),
      width: 560,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "dest-tb-root") != nil)

    // Push destination onto NavigationStack.
    #expect(await host.invokeSemanticAction(.press, on: "dest-tb-push") == true)
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "dest-tb-detail") != nil)
    #expect(host.semanticTree.node(forKey: "dest-tb-save")?.label == "Save v42")
    #expect(host.semanticTree.node(forKey: "dest-tb-pop")?.label == "Pop v42")

    // Action button mutates destination-scoped @Environment(DestToolbarEnvModel.self).
    #expect(await host.invokeSemanticAction(.press, on: "dest-tb-save") == true)
    #expect(destModel.saveCount == 1)

    // Toolbar button reading @Environment(\.dismiss) pops destination back to root.
    #expect(await host.invokeSemanticAction(.press, on: "dest-tb-pop") == true)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(host.semanticTree.node(forKey: "dest-tb-root") != nil)
    #expect(host.semanticTree.node(forKey: "dest-tb-detail") == nil)
  }
}
