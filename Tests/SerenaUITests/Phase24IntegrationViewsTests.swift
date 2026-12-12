import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

// MARK: - Exit Gate 1: MasterDetailSplit

private struct WorkspaceDoc: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let author: String
  let summary: String
}

@AppActor
@Observable
private final class MasterDetailModel {
  let docs: [WorkspaceDoc] = [
    WorkspaceDoc(id: "d1", title: "Architecture", author: "Ada", summary: "Two-actor rendering."),
    WorkspaceDoc(id: "d2", title: "Layout Engine", author: "Grace", summary: "Flex & CSS Grid."),
    WorkspaceDoc(id: "d3", title: "Presentations", author: "Alan", summary: "Anchored chrome."),
  ]
  var selectedID: String? = "d1"
  var showInspector = false
}

private struct MasterDetailInspectorContent: View {
  let doc: WorkspaceDoc?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Metadata").fontWeight(.semiBold).id("md-insp-heading")
      Text("Author: \(doc?.author ?? "None")").id("md-insp-author")
      Button("Hide Inspector") { dismiss() }.id("md-insp-hide")
    }
    .padding(12)
  }
}

private struct MasterDetailSplit: View {
  @Bindable var model: MasterDetailModel

  var body: some View {
    let selectedDoc = model.docs.first { $0.id == model.selectedID }
    NavigationSplitView {
      List(model.docs, selection: $model.selectedID) { doc in
        Text(doc.title).id("md-row-\(doc.id)")
      }
    } detail: {
      NavigationStack {
        VStack(alignment: .leading, spacing: 8) {
          if let doc = selectedDoc {
            Text(doc.summary).id("md-detail-summary")
          } else {
            Text("No document selected").id("md-detail-empty")
          }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(selectedDoc?.title ?? "Workspace")
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            Button("Inspector") { model.showInspector.toggle() }.id("md-toggle-inspector")
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .inspector(isPresented: $model.showInspector) {
        MasterDetailInspectorContent(doc: selectedDoc)
          .inspectorColumnWidth(min: 180, ideal: 220, max: 280)
      }
    }
  }
}

// MARK: - Exit Gate 2: SearchableTable

private struct ServiceEntry: Identifiable, Sendable {
  let id: Int
  let name: String
  let region: String
  let latencyMs: Int
}

@AppActor
@Observable
private final class SearchableTableModel {
  let allRows: [ServiceEntry] = [
    ServiceEntry(id: 1, name: "Gateway", region: "us-east", latencyMs: 42),
    ServiceEntry(id: 2, name: "Auth API", region: "eu-west", latencyMs: 18),
    ServiceEntry(id: 3, name: "Billing", region: "us-west", latencyMs: 95),
    ServiceEntry(id: 4, name: "Auth Worker", region: "us-east", latencyMs: 27),
  ]
  var query = ""
  var sortOrder: [KeyPathComparator<ServiceEntry>] = []
  var selectedID: Int?
}

private struct SearchableTable: View {
  @Bindable var model: SearchableTableModel

  var body: some View {
    let needle = model.query.lowercased()
    let filtered = model.allRows.filter { row in
      needle.isEmpty
        || row.name.lowercased().contains(needle)
        || row.region.lowercased().contains(needle)
    }
    NavigationStack {
      Table(filtered, selection: $model.selectedID, sortOrder: $model.sortOrder) {
        TableColumn("Service", value: \.name)
        TableColumn("Region", value: \.region)
        TableColumn("Latency", value: \.latencyMs) { row in
          Text("\(row.latencyMs)ms")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Services")
      .searchable(text: $model.query, prompt: "Filter services")
    }
    .frame(width: 680, height: 360)
  }
}

// MARK: - Exit Gate 3: PopoverToolbar

@AppActor
@Observable
private final class PopoverToolbarModel {
  var showFilterPopover = false
  var showComposeSheet = false
  var onlyPinned = false
  var sheetDismissCount = 0
  var draftsCreated = 0
}

private struct FilterPopoverContent: View {
  @Bindable var model: PopoverToolbarModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Filter Options").id("pt-pop-title")
      Button("Toggle Pinned") { model.onlyPinned.toggle() }.id("pt-pop-toggle")
      Button("Done") { dismiss() }.id("pt-pop-done")
    }
    .frame(width: 190, height: 96)
  }
}

private struct ComposeSheetContent: View {
  @Bindable var model: PopoverToolbarModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("New Draft").id("pt-sheet-title")
      HStack(alignment: .center, spacing: 8) {
        Button("Create") {
          model.draftsCreated += 1
          dismiss()
        }
        .id("pt-sheet-create")
        Button("Cancel") { dismiss() }.id("pt-sheet-cancel")
      }
    }
  }
}

private struct PopoverToolbar: View {
  @Bindable var model: PopoverToolbarModel

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 8) {
        Text("pinned:\(model.onlyPinned)|drafts:\(model.draftsCreated)").id("pt-status")
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Inbox")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Filter") { model.showFilterPopover.toggle() }
            .id("pt-filter-btn")
            .popover(isPresented: $model.showFilterPopover) {
              FilterPopoverContent(model: model)
            }
        }
        ToolbarSpacer()
        ToolbarItem(placement: .primaryAction) {
          Button("Compose") { model.showComposeSheet = true }
            .id("pt-compose-btn")
        }
      }
      .sheet(
        isPresented: $model.showComposeSheet,
        onDismiss: { model.sheetDismissCount += 1 }
      ) {
        ComposeSheetContent(model: model)
      }
    }
    .frame(width: 680, height: 380)
  }
}

// MARK: - Nested Presentation Fixtures

@AppActor
@Observable
private final class NestedPresentationModel {
  var tick = 0
  var showSheet = false
  var showInnerAlert = false
  var confirmed = false
}

private struct NestedPresentationView: View {
  @Bindable var model: NestedPresentationModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("tick:\(model.tick)").id("nested-tick")
      ObservedSubtree(id: "nested-sub") {
        Button("Open Sheet") { model.showSheet = true }
          .id("nested-open")
          .sheet(isPresented: $model.showSheet) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Outer Sheet").id("nested-sheet-title")
              Button("Delete") { model.showInnerAlert = true }.id("nested-sheet-del")
            }
            .id("nested-sheet-body")
            .alert("Really Delete?", isPresented: $model.showInnerAlert) {
              Button("Yes", role: .destructive) { model.confirmed = true }
                .id("nested-alert-yes")
            }
          }
      }
    }
    .frame(width: 500, height: 340)
  }
}

// MARK: - NavigationStack + ObservedSubtree Lazy @State Retention Fixtures (Blocker 3)

@AppActor
@Observable
private final class NavRetainedStore {
  static var allocations: Int = 0
  var count: Int = 0

  init() {
    Self.allocations += 1
  }
}

@AppActor
@Observable
private final class NavObservedRootModel {
  var outerTick = 0
}

private struct NavObservedLazyStateLeaf: View {
  @State private var store = NavRetainedStore()

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("store:\(store.count)").id("nav-obs-count")
      Button("Inc") { store.count += 1 }.id("nav-obs-inc")
    }
  }
}

private struct NavObservedRootView: View {
  let model: NavObservedRootModel

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 6) {
        Text("tick:\(model.outerTick)").id("nav-obs-tick")
        ObservedSubtree(id: "nav-obs-sub") {
          NavObservedLazyStateLeaf()
        }
        NavigationLink("Push") {
          Text("Pushed Screen").id("nav-obs-pushed")
        }
        .id("nav-obs-push")
      }
      .navigationTitle("Root")
    }
    .frame(width: 480, height: 300)
  }
}

// MARK: - Integration Tests

@Suite("Phase 24 Exit Gate Integration Views (MasterDetailSplit, SearchableTable, PopoverToolbar)")
struct Phase24IntegrationViewsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("MasterDetailSplit wires NavigationSplitView, List, NavigationStack, and Inspector")
  @AppActor
  func masterDetailSplitEndToEnd() async throws {
    let model = MasterDetailModel()
    let host = await SerenaAppHost.start(
      root: MasterDetailSplit(model: model),
      width: 900,
      height: 460
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Architecture")
    #expect(host.semanticTree.node(forKey: "md-detail-summary")?.label == "Two-actor rendering.")
    #expect(host.semanticTree.node(forKey: "md-insp-author") == nil)

    // Select second document in sidebar List -> detail title & summary update.
    let rowRect = try #require(host.layoutRect(forKey: "md-row-d2"))
    let rowPt = SIMD2<Float>(rowRect.x + 12, rowRect.y + rowRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: rowPt, button: .primary, phase: .down, timestamp: 0.02)),
      at: 0.02
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: rowPt, button: .primary, phase: .up, timestamp: 0.03)),
      at: 0.03
    )
    _ = try await host.commitAndRender(at: 0.04)
    #expect(model.selectedID == "d2")
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Layout Engine")
    #expect(host.semanticTree.node(forKey: "md-detail-summary")?.label == "Flex & CSS Grid.")

    // Open trailing inspector via NavigationStack toolbar button.
    #expect(await host.invokeSemanticAction(.press, on: "md-toggle-inspector") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "md-insp-author")?.label == "Author: Grace")
    let inspectorRect = try #require(host.layoutRect(forKey: "inspector.pane"))
    #expect(abs(inspectorRect.width - 220) <= 1.0)

    // Dismiss inspector via @Environment(\.dismiss).
    #expect(await host.invokeSemanticAction(.press, on: "md-insp-hide") == true)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(model.showInspector == false)
    #expect(host.semanticTree.node(forKey: "md-insp-author") == nil)
  }

  @Test("SearchableTable filters Table live from NavigationStack search bar and sorts")
  @AppActor
  func searchableTableLiveFilterAndSort() async throws {
    let model = SearchableTableModel()
    let host = await SerenaAppHost.start(
      root: SearchableTable(model: model),
      width: 680,
      height: 360
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Services")
    #expect(host.semanticTree.node(forKey: "table.row.1") != nil)
    #expect(host.semanticTree.node(forKey: "table.row.2") != nil)
    #expect(host.semanticTree.node(forKey: "table.row.3") != nil)
    #expect(host.semanticTree.node(forKey: "table.row.4") != nil)

    // Focus search field in navigation bar and type "auth" via real key events.
    #expect(await host.invokeSemanticAction(.focus, on: "searchable.field") == true)
    let letters: [(KeyCode, String)] = [(.a, "a"), (.u, "u"), (.t, "t"), (.h, "h")]
    for (idx, pair) in letters.enumerated() {
      let ts = 0.02 + Double(idx) * 0.01
      try await host.dispatch(
        .key(KeyEvent(code: pair.0, text: pair.1, isDown: true, timestamp: ts)),
        at: ts
      )
    }
    _ = try await host.commitAndRender(at: 0.08)
    #expect(model.query == "auth")
    // Only 2 rows (id 2: "Auth API" and id 4: "Auth Worker") remain.
    #expect(host.semanticTree.node(forKey: "table.row.1") == nil)
    #expect(host.semanticTree.node(forKey: "table.row.2") != nil)
    #expect(host.semanticTree.node(forKey: "table.row.3") == nil)
    #expect(host.semanticTree.node(forKey: "table.row.4") != nil)

    // Sort by Latency column (column 2): forward puts 18ms (id 2) above 27ms (id 4).
    #expect(await host.invokeSemanticAction(.press, on: "table.col.2") == true)
    _ = try await host.commitAndRender(at: 0.10)
    #expect(model.sortOrder.count == 1 && model.sortOrder[0].order == .forward)
    let authAPIFwd = try #require(host.layoutRect(forKey: "table.row.2"))
    let authWorkerFwd = try #require(host.layoutRect(forKey: "table.row.4"))
    #expect(authAPIFwd.y < authWorkerFwd.y)

    // Toggle Latency sort to reverse: puts 27ms (id 4) above 18ms (id 2).
    #expect(await host.invokeSemanticAction(.press, on: "table.col.2") == true)
    _ = try await host.commitAndRender(at: 0.12)
    #expect(model.sortOrder[0].order == .reverse)
    let authAPIRev = try #require(host.layoutRect(forKey: "table.row.2"))
    let authWorkerRev = try #require(host.layoutRect(forKey: "table.row.4"))
    #expect(authWorkerRev.y < authAPIRev.y)

    // Clear search restores all 4 rows.
    #expect(await host.invokeSemanticAction(.press, on: "searchable.field.clear") == true)
    _ = try await host.commitAndRender(at: 0.14)
    #expect(model.query.isEmpty)
    #expect(host.semanticTree.node(forKey: "table.row.1") != nil)
    #expect(host.semanticTree.node(forKey: "table.row.3") != nil)
  }

  @Test("PopoverToolbar auto-anchors popover to toolbar button, presents sheet, and wires dismiss")
  @AppActor
  func popoverToolbarEndToEnd() async throws {
    let model = PopoverToolbarModel()
    let host = await SerenaAppHost.start(
      root: PopoverToolbar(model: model),
      width: 680,
      height: 380
    )

    _ = try await host.commitAndRender(at: 0.0)
    let filterRect = try #require(host.layoutRect(forKey: "pt-filter-btn"))
    let composeRect = try #require(host.layoutRect(forKey: "pt-compose-btn"))
    #expect(composeRect.x > filterRect.x + filterRect.width)

    // Tap Filter button -> popover auto-anchors directly below Filter button, clamped in viewport.
    #expect(await host.invokeSemanticAction(.press, on: "pt-filter-btn") == true)
    _ = try await host.commitAndRender(at: 0.02)
    let popRect = try #require(host.layoutRect(forKey: "pt-filter-btn.popover"))
    #expect(popRect.y >= filterRect.y + filterRect.height)
    #expect(popRect.x >= 8 && popRect.x + popRect.width <= 680 - 8 + 1)

    // Interact inside popover & dismiss via @Environment(\.dismiss).
    #expect(await host.invokeSemanticAction(.press, on: "pt-pop-toggle") == true)
    #expect(await host.invokeSemanticAction(.press, on: "pt-pop-done") == true)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(model.onlyPinned == true)
    #expect(model.showFilterPopover == false)
    #expect(host.semanticTree.node(forKey: "pt-filter-btn.popover") == nil)

    // Tap Compose toolbar button -> presents sheet, creates draft, fires onDismiss.
    #expect(await host.invokeSemanticAction(.press, on: "pt-compose-btn") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "pt-sheet-title")?.label == "New Draft")
    #expect(await host.invokeSemanticAction(.press, on: "pt-filter-btn") == false)

    #expect(await host.invokeSemanticAction(.press, on: "pt-sheet-create") == true)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(model.showComposeSheet == false)
    #expect(model.draftsCreated == 1)
    #expect(model.sheetDismissCount == 1)
    #expect(host.semanticTree.node(forKey: "pt-status")?.label == "pinned:true|drafts:1")
  }

  @Test("Nested modal alert inside sheet dismisses LIFO and preserves ObservedSubtree cache")
  @AppActor
  func nestedPresentationsLIFOAndObservedSubtreeCaching() async throws {
    let model = NestedPresentationModel()
    let host = await SerenaAppHost.start(
      root: NestedPresentationView(model: model),
      width: 500,
      height: 340
    )
    _ = try await host.commitAndRender(at: 0.0)

    model.showSheet = true
    _ = try await host.commitAndRender(at: 0.02)
    let evalsAfterOpen = host.evaluationCount(forSubtree: "nested-sub")
    #expect(host.semanticTree.node(forKey: "nested-sheet-title") != nil)

    // Unrelated outer tick reuses ObservedSubtree while keeping sheet mounted & interactive.
    model.tick = 1
    _ = try await host.commitAndRender(at: 0.04)
    #expect(host.evaluationCount(forSubtree: "nested-sub") == evalsAfterOpen)
    #expect(host.semanticTree.node(forKey: "nested-sheet-title") != nil)

    // Open inner alert on top of sheet -> alert traps focus above sheet.
    #expect(await host.invokeSemanticAction(.press, on: "nested-sheet-del") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "nested-alert-yes") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "nested-sheet-del") == false)

    // First Escape dismisses ONLY inner alert; sheet remains open.
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.08)), at: 0.08)
    #expect(model.showInnerAlert == false)
    #expect(model.showSheet == true)
    _ = try await host.commitAndRender(at: 0.10)
    #expect(host.semanticTree.node(forKey: "nested-alert-yes") == nil)
    #expect(host.semanticTree.node(forKey: "nested-sheet-title") != nil)

    // Second Escape dismisses outer sheet.
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.12)), at: 0.12)
    #expect(model.showSheet == false)
    _ = try await host.commitAndRender(at: 0.14)
    #expect(host.semanticTree.node(forKey: "nested-sheet-title") == nil)
  }

  @Test("NavigationStack retains lazy @State inside ObservedSubtree across push/pop with 1 alloc")
  @AppActor
  func navigationStackRetainsObservedSubtreeLazyStateAcrossPushAndPop() async throws {
    NavRetainedStore.allocations = 0
    let model = NavObservedRootModel()
    let host = await SerenaAppHost.start(
      root: NavObservedRootView(model: model),
      width: 480,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(NavRetainedStore.allocations == 1)
    #expect(host.semanticTree.node(forKey: "nav-obs-count")?.label == "store:0")

    // Mutate lazy @State store inside ObservedSubtree, then force cached-reuse parent rebuild.
    #expect(await host.invokeSemanticAction(.press, on: "nav-obs-inc") == true)
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "nav-obs-count")?.label == "store:1")
    model.outerTick = 1
    _ = try await host.commitAndRender(at: 0.04)
    #expect(NavRetainedStore.allocations == 1)

    // Push destination onto NavigationStack and pop back via Back button.
    #expect(await host.invokeSemanticAction(.press, on: "nav-obs-push") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "nav-obs-pushed") != nil)

    #expect(await host.invokeSemanticAction(.press, on: "navigation.back") == true)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(host.semanticTree.node(forKey: "nav-obs-count")?.label == "store:1")
    #expect(NavRetainedStore.allocations == 1)
  }
}
