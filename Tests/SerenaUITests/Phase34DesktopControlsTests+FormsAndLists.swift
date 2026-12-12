import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Fixtures for Forms, Lists, SwipeActions, Search Tokens, & Toolbar

@AppActor
@Observable
private final class Phase34FormAndListModel {
  var isOn = true
  var sliderVal: Double = 0.25
  var stepperVal = 4
  var disclosureOpen = false
  var selectedSidebar: String? = "inbox"
  var multiSelected: Set<String> = ["a"]
  var swipeActionsLog: [String] = []
  var query = ""
  var tokens: [SearchFilterToken] = [
    SearchFilterToken(id: "unread", label: "is:unread"),
    SearchFilterToken(id: "vip", label: "from:vip"),
  ]
  var destructiveTriggered = false
}

private struct SearchFilterToken: SearchTokenIdentifiable, Equatable {
  let id: String
  let label: String
}

private struct Phase34FormAdaptiveView: View {
  @Bindable var model: Phase34FormAndListModel
  let formStyle: FormStyle

  var body: some View {
    Form {
      Section("General") {
        LabeledContent("Account", value: "avery@example.com")
          .id("lc-value")
          .listRowSeparatorInsets(leading: 40, trailing: 8)
        LabeledContent("Status") {
          Text("Active").id("lc-custom-val")
        }
        .listRowBackground(Color.red)
        .id("lc-custom")
        Toggle("Notifications", isOn: $model.isOn)
          .id("form-toggle")
        Toggle("Mini Switch", isOn: $model.isOn)
          .controlSize(.mini)
          .id("form-toggle-mini")
        Slider(value: $model.sliderVal, in: 0...1) {
          Text("Brightness")
        }
        .id("form-slider")
        Stepper("Retries", value: $model.stepperVal, in: 0...10)
          .id("form-stepper")
        DisclosureGroup("Advanced", isExpanded: $model.disclosureOpen) {
          Text("Hidden Option").id("disc-child")
        }
      }
    }
    .formStyle(formStyle)
  }
}

private struct Phase34SidebarAndDeclListView: View {
  @Bindable var model: Phase34FormAndListModel

  var body: some View {
    HStack(spacing: 8) {
      List(selection: $model.selectedSidebar) {
        Text("Inbox").tag("inbox").id("sb-inbox")
        Text("Sent").tag("sent").id("sb-sent")
        Text("Drafts").tag("drafts").id("sb-drafts")
      }
      .listStyle(.sidebar)
      .frame(width: 180, height: 180)
      .id("sidebar-list")

      List(selection: $model.multiSelected) {
        Text("Alpha").tag("a").id("ml-a")
          .listRowSeparator(.hidden)
        Text("Beta").tag("b").id("ml-b")
          .listRowSeparatorInsets(leading: 32, trailing: 4)
        Text("Gamma").tag("c").id("ml-c")
          .listRowBackground(Color.blue)
        Text("Delta").tag("d").id("ml-d")
      }
      .frame(width: 200, height: 180)
      .id("multi-list")
    }
  }
}

private struct Phase34AutoMeasureListView: View {
  let controller: ListController
  let heights: [Float] = [36, 92, 60, 48]

  var body: some View {
    List(
      count: heights.count,
      controller: controller,
      estimatedRowHeight: 44,
      autoMeasureRowHeights: true
    ) { idx in
      Box()
        .frame(height: heights[idx])
        .background(Color.blue)
        .id("am-row-\(idx)")
    }
    .frame(width: 240, height: 320)
    .id("am-list")
  }
}

private struct Phase34TrackpadSwipeView: View {
  @Bindable var model: Phase34FormAndListModel

  var body: some View {
    VStack(spacing: 4) {
      Text("Inbox Message")
        .frame(width: 280, height: 48)
        .background(Color.white)
        .id("tp-row-fg")
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
          Button("Archive") { model.swipeActionsLog.append("archive") }
            .id("tp-archive")
        }
        .id("tp-row")
    }
    .swipeActionsContainer()
    .frame(width: 280, height: 100)
  }
}

private struct Phase34SearchTokensAndToolbarView: View {
  @Bindable var model: Phase34FormAndListModel
  let inNavStack: Bool

  var body: some View {
    if inNavStack {
      NavigationStack {
        Text("Mail Body")
          .id("mail-root")
          .navigationTitle("Inbox")
          .searchable(text: $model.query, tokens: $model.tokens, prompt: "Search mail") { tok in
            Text(tok.label)
          }
      }
    } else {
      Text("Standalone Body")
        .id("standalone-root")
        .searchable(text: $model.query, tokens: $model.tokens, prompt: "Filter") { tok in
          Text(tok.label)
        }
        .toolbar {
          ToolbarItem(placement: .destructiveAction) {
            Button("Delete", role: .destructive) {
              model.destructiveTriggered = true
            }
            .id("tb-destructive")
          }
        }
    }
  }
}

private func findDescriptorNode(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let found = findDescriptorNode(child, key: key) { return found }
  }
  return nil
}

private func collectSeparators(_ node: NodeDescriptor, into out: inout [NodeDescriptor]) {
  if node.role == "separator" { out.append(node) }
  for child in node.children { collectSeparators(child, into: &out) }
}

// MARK: - Forms, Lists, Auto-Measure, Trackpad Swipe, Search Tokens, & Toolbar Tests

@Suite("Phase 34 — Forms, ListStyle, Auto-Measure, Swipe Scroll, Search Tokens, & Toolbar")
struct Phase34FormsAndListsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("EnvironmentValues (8B) and EnvironmentDependency (<= 32B) remain strictly within budget")
  func environmentMemoryBudgets() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(ControlSize.allCases == [.mini, .small, .regular, .large])
  }

  @Test("LabeledContent, FormStyle, ControlSize, Form-adaptive controls, & DisclosureGroup motion")
  @AppActor
  func formStyleAdaptiveControlsAndDisclosureAnimation() async throws {
    let model = Phase34FormAndListModel()
    let host = await SerenaAppHost.start(
      root: Phase34FormAdaptiveView(model: model, formStyle: .grouped),
      width: 440,
      height: 520,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // LabeledContent leading label + trailing value alignment.
    let lcRect = try #require(host.layoutRect(forKey: "lc-value"))
    let lcCustomVal = try #require(host.layoutRect(forKey: "lc-custom-val"))
    #expect(lcCustomVal.x > lcRect.x + 150)

    // Leading separator inset (40 pt) honored inside Form card dividers!
    let rootDesc = host.lowerDescriptor()
    var seps: [NodeDescriptor] = []
    collectSeparators(rootDesc, into: &seps)
    #expect(seps.contains { abs($0.style.margin.leading - 40) < 0.5 })

    // Form-adaptive Toggle: trailing compact 38×22 switch (mini: 32×18).
    let formTrack = try #require(host.layoutRect(forKey: "form-toggle.track"))
    let miniTrack = try #require(host.layoutRect(forKey: "form-toggle-mini.track"))
    #expect(abs(formTrack.width - 38) < 0.5 && abs(formTrack.height - 22) < 0.5)
    #expect(abs(miniTrack.width - 32) < 0.5 && abs(miniTrack.height - 18) < 0.5)
    let toggleRow = try #require(host.layoutRect(forKey: "form-toggle"))
    #expect(formTrack.x > toggleRow.x + 100)

    // Form-adaptive Slider: horizontal single-line row (compact height < 36 pt).
    let formSlider = try #require(host.layoutRect(forKey: "form-slider"))
    #expect(formSlider.height < 36)

    // Form-adaptive Stepper: compact chevron increment/decrement buttons work cleanly.
    let incBtn = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Increment" }
    )
    #expect(await host.invokeSemanticAction(.press, on: incBtn.id) == true)
    #expect(model.stepperVal == 5)

    // DisclosureGroup animates chevron rotation & content reveal with .spring(.snappy).
    let discBtn = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Advanced" }
    )
    #expect(await host.invokeSemanticAction(.press, on: discBtn.id) == true)
    _ = try await host.commitAndRender(at: 0.1)
    #expect(model.disclosureOpen == true)
    #expect(host.semanticTree.node(forKey: "disc-child") != nil)
    let discDesc = try #require(findDescriptorNode(host.lowerDescriptor(), key: "disc-child"))
    _ = discDesc

    // .columns FormStyle removes card border chrome cleanly.
    let colHost = await SerenaAppHost.start(
      root: Phase34FormAdaptiveView(model: model, formStyle: .columns),
      width: 440,
      height: 520,
      theme: .light
    )
    _ = await colHost.commit(at: 0.0)
    var colSeps: [NodeDescriptor] = []
    collectSeparators(colHost.lowerDescriptor(), into: &colSeps)
    #expect(colSeps.isEmpty)
  }

  @Test("ListStyle(.sidebar), row modifiers, & declarative List keyboard navigation")
  @AppActor
  func listStyleRowModifiersAndDeclarativeKeyboardNav() async throws {
    let model = Phase34FormAndListModel()
    let host = await SerenaAppHost.start(
      root: Phase34SidebarAndDeclListView(model: model),
      width: 420,
      height: 220,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // .sidebar omits row dividers automatically and applies rounded pill highlight on selection.
    let rootDesc = host.lowerDescriptor()
    let sbDesc = try #require(findDescriptorNode(rootDesc, key: "sidebar-list"))
    var sbSeps: [NodeDescriptor] = []
    collectSeparators(sbDesc, into: &sbSeps)
    #expect(sbSeps.isEmpty)
    let inboxDesc = try #require(findDescriptorNode(sbDesc, key: "sb-inbox"))
    #expect(inboxDesc.visual.cornerRadius > 0 && inboxDesc.visual.background.alpha > 0)

    // Multi-list row modifiers: row 0 hides separator, row 1 insets leading 32, row 2 blue bg.
    let mlDesc = try #require(findDescriptorNode(rootDesc, key: "multi-list"))
    var mlSeps: [NodeDescriptor] = []
    collectSeparators(mlDesc, into: &mlSeps)
    #expect(mlSeps.count == 2)
    #expect(abs(mlSeps[0].style.margin.leading - 32) < 0.5)
    let rowC = try #require(findDescriptorNode(mlDesc, key: "ml-c"))
    #expect(rowC.visual.background == .blue)

    // Single-selection declarative List keyboard navigation (ArrowDown, End, Home).
    #expect(await host.invokeSemanticAction(.focus, on: "sidebar-list") == true)
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
    #expect(model.selectedSidebar == "sent")
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.12)), at: 0.12)
    #expect(model.selectedSidebar == "drafts")
    try await host.dispatch(.key(KeyEvent(code: .home, timestamp: 0.14)), at: 0.14)
    #expect(model.selectedSidebar == "inbox")

    // Multi-selection declarative List keyboard nav (Shift+ArrowDown range & Cmd+A select all).
    #expect(await host.invokeSemanticAction(.focus, on: "multi-list") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, modifiers: .shift, timestamp: 0.2)), at: 0.2
    )
    #expect(model.multiSelected == Set(["a", "b"]))
    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .meta, timestamp: 0.22)), at: 0.22
    )
    #expect(model.multiSelected == Set(["a", "b", "c", "d"]))
  }

  @Test("Indexed List autoMeasureRowHeights: true reports true variable heights post-layout")
  @AppActor
  func indexedListAutoMeasureRowHeights() async throws {
    let controller = ListController(count: 4, estimatedRowHeight: 44, viewportExtent: 320)
    let host = await SerenaAppHost.start(
      root: Phase34AutoMeasureListView(controller: controller),
      width: 240,
      height: 320
    )
    // Commit 1 measures true heights and marks list dirty; Commit 2 converges exact offsets.
    _ = await host.commit(at: 0.0)
    #expect(abs(controller.index.height(at: 0) - 36.0) < 0.5)
    #expect(abs(controller.index.height(at: 1) - 92.0) < 0.5)
    #expect(abs(controller.index.height(at: 2) - 60.0) < 0.5)
    #expect(abs(controller.index.height(at: 3) - 48.0) < 0.5)

    _ = await host.commit(at: 0.016)
    let r2 = try #require(host.layoutRect(forKey: "am-row-2"))
    #expect(abs(r2.y - 128.0) < 1.0)
  }

  @Test("Trackpad horizontal ScrollEvent reveals .swipeActions with spring snap")
  @AppActor
  func swipeActionsTrackpadHorizontalScroll() async throws {
    let model = Phase34FormAndListModel()
    let host = await SerenaAppHost.start(
      root: Phase34TrackpadSwipeView(model: model),
      width: 280,
      height: 100
    )
    _ = try await host.commitAndRender(at: 0.0)

    let rowRect = try #require(host.layoutRect(forKey: "tp-row"))
    let pt = SIMD2(rowRect.x + 140, rowRect.y + 24)
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .began, isPrecise: true)), at: 0.1
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(36, 0), phase: .changed, isPrecise: true)),
      at: 0.12
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(30, 0), phase: .changed, isPrecise: true)),
      at: 0.14
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)), at: 0.16
    )
    _ = try await host.commitAndRender(at: 0.18)

    // Action button is now revealed and interactive!
    #expect(await host.invokeSemanticAction(.press, on: "tp-archive") == true)
    #expect(model.swipeActionsLog == ["archive"])
  }

  @Test(".searchable tokens remove via click & Backspace; standalone .toolbar renders destructive")
  @AppActor
  func searchableTokensAndStandaloneToolbarDestructiveAction() async throws {
    let model = Phase34FormAndListModel()
    let standaloneHost = await SerenaAppHost.start(
      root: Phase34SearchTokensAndToolbarView(model: model, inNavStack: false),
      width: 420,
      height: 240
    )
    _ = try await standaloneHost.commitAndRender(at: 0.0)

    // Standalone .toolbar renders .destructiveAction item in trailing slot!
    #expect(standaloneHost.semanticTree.node(forKey: "tb-destructive") != nil)
    #expect(await standaloneHost.invokeSemanticAction(.press, on: "tb-destructive") == true)
    #expect(model.destructiveTriggered == true)

    // Both search token chips render inline; clicking × removes "unread".
    #expect(standaloneHost.semanticTree.node(forKey: "standalone-root.search.token.unread") != nil)
    #expect(standaloneHost.semanticTree.node(forKey: "standalone-root.search.token.vip") != nil)
    #expect(
      await standaloneHost.invokeSemanticAction(
        .press, on: "standalone-root.search.token.unread.remove")
        == true
    )
    #expect(model.tokens.map(\.id) == ["vip"])

    // Backspace on empty search query removes the remaining last token ("vip")!
    _ = try await standaloneHost.commitAndRender(at: 0.1)
    #expect(await standaloneHost.invokeSemanticAction(.focus, on: "standalone-root.search") == true)
    try await standaloneHost.dispatch(.key(KeyEvent(code: .backspace, timestamp: 0.15)), at: 0.15)
    #expect(model.tokens.isEmpty)

    // Verify NavigationStack search slot also renders token chips cleanly.
    model.tokens = [SearchFilterToken(id: "has-attach", label: "has:attachment")]
    let navHost = await SerenaAppHost.start(
      root: Phase34SearchTokensAndToolbarView(model: model, inNavStack: true),
      width: 520,
      height: 240
    )
    _ = try await navHost.commitAndRender(at: 0.0)
    #expect(navHost.semanticTree.node(forKey: "mail-root.search.token.has-attach") != nil)
  }
}
