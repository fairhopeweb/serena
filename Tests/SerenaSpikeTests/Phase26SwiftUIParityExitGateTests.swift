import SerenaA11y
import SerenaHostSPI
import SerenaImage
import SerenaUI
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 26 SwiftUI Parity Exit-Gate")
struct Phase26SwiftUIParityExitGateTests {
  private static func assertValidPNG(_ bytes: [UInt8]) {
    let magic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    #expect(bytes.count > 100)
    #expect(Array(bytes.prefix(8)) == magic)
  }

  @Test("1. Counter: lazy @State + VStack + Text + Button + .padding() + .regularMaterial")
  @AppActor
  func counterExitGate() async throws {
    let host = await SerenaAppHost.start(
      root: ParityCounterView(),
      width: 320,
      height: 220
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "counter-label")?.label == "Count: 0")

    #expect(await host.invokeSemanticAction(.press, on: "counter-inc") == true)
    #expect(await host.invokeSemanticAction(.press, on: "counter-inc") == true)
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "counter-label")?.label == "Count: 2")

    #expect(await host.invokeSemanticAction(.press, on: "counter-reset") == true)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(host.semanticTree.node(forKey: "counter-label")?.label == "Count: 0")

    Self.assertValidPNG(try await host.capturePNG())
  }

  @Test("2. SettingsForm: Form + Section + Toggle + Picker + Slider + Stepper + TextField")
  @AppActor
  func settingsFormExitGate() async throws {
    let model = ParitySettingsModel()
    let host = await SerenaAppHost.start(
      root: ParitySettingsFormView(model: model),
      width: 520,
      height: 480
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.press, on: "settings-toggle") == true)
    #expect(model.notificationsEnabled == false)

    #expect(await host.invokeSemanticAction(.increment, on: "settings-slider") == true)
    #expect(model.fontScale == 16.0)

    #expect(await host.invokeSemanticAction(.increment, on: "settings-stepper") == true)
    #expect(model.retryCount == 4)

    #expect(
      await host.invokeSemanticAction(.setValue, on: "settings-textfield", value: "Grace") == true
    )
    #expect(model.displayName == "Grace")

    let pickerDark = try #require(
      host.semanticTree.nodes(withRole: .tab).first { $0.label == "Dark" }
    )
    #expect(await host.invokeSemanticAction(.press, on: pickerDark.id) == true)
    #expect(model.appearance == "Dark")

    #expect(await host.invokeSemanticAction(.press, on: "settings-save") == true)
    #expect(model.saveCount == 1)

    _ = try await host.commitAndRender(at: 0.05)
    Self.assertValidPNG(try await host.capturePNG())
  }

  @Test("3. MasterDetailSplit: NavigationSplitView + List + NavigationStack + .inspector + Grid")
  @AppActor
  func masterDetailSplitExitGate() async throws {
    let model = ParityMasterDetailModel()
    let host = await SerenaAppHost.start(
      root: ParityMasterDetailSplitView(model: model),
      width: 780,
      height: 460
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "detail-heading")?.label == "Alpha Edge")

    let regionKey = try #require(host.layoutRect(forKey: "grid-k-region"))
    let latencyKey = try #require(host.layoutRect(forKey: "grid-k-latency"))
    let regionVal = try #require(host.layoutRect(forKey: "grid-v-region"))
    let latencyVal = try #require(host.layoutRect(forKey: "grid-v-latency"))
    #expect(abs(regionKey.x - latencyKey.x) < 1.0)
    #expect(abs(regionVal.x - latencyVal.x) < 1.0)

    // Select second row in sidebar List via pointer click.
    let betaRect = try #require(host.layoutRect(forKey: "master-row-beta"))
    let betaCenter = SIMD2(betaRect.x + betaRect.width * 0.5, betaRect.y + betaRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: betaCenter, button: .primary, phase: .down, timestamp: 0.02)),
      at: 0.02
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: betaCenter, button: .primary, phase: .up, timestamp: 0.03)),
      at: 0.03
    )
    _ = try await host.commitAndRender(at: 0.04)
    #expect(model.selectedID == "beta")
    #expect(host.semanticTree.node(forKey: "detail-heading")?.label == "Beta Core")

    // Toggle trailing .inspector pane and push route in NavigationStack.
    #expect(await host.invokeSemanticAction(.press, on: "toggle-inspector-btn") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "inspector-title")?.label == "Inspector: Beta Core")

    #expect(await host.invokeSemanticAction(.press, on: "detail-push-link") == true)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(host.semanticTree.node(forKey: "pushed-route-label")?.label == "Route: beta")
    Self.assertValidPNG(try await host.capturePNG())
  }

  @Test("4. SearchableTable: NavigationStack + Table + .searchable(text:) + ViewThatFits")
  @AppActor
  func searchableTableExitGate() async throws {
    let model = ParitySearchableTableModel()
    let host = await SerenaAppHost.start(
      root: ParitySearchableTableView(model: model),
      width: 620,
      height: 420
    )

    _ = try await host.commitAndRender(at: 0.0)
    _ = try await host.commitAndRender(at: 0.02)

    // ViewThatFits picks the compact fallback when wide candidate (900pt) exceeds 620pt width.
    #expect(host.semanticTree.node(forKey: "vtf-compact")?.label == "Services: 3")
    #expect(host.semanticTree.node(forKey: "vtf-wide") == nil)

    // Filter rows via .searchable(text:) search field inside NavigationStack bar.
    let searchField = try #require(
      host.semanticTree.nodes(withRole: .textField).first { $0.label == "Filter services" }
    )
    #expect(await host.invokeSemanticAction(.setValue, on: searchField.id, value: "GPU") == true)
    _ = try await host.commitAndRender(at: 0.05)
    #expect(model.query == "GPU")
    #expect(model.filteredRows.count == 1)
    #expect(host.semanticTree.node(forKey: "vtf-compact")?.label == "Services: 1")

    Self.assertValidPNG(try await host.capturePNG())
  }

  @Test("5. PopoverToolbar: toolbar, popover, sheet, dismiss, TimelineView, and AsyncImage")
  @AppActor
  func popoverToolbarExitGate() async throws {
    let model = ParityPopoverToolbarModel()
    let startDate = Date.now
    let svg =
      "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24'>"
      + "<rect width='24' height='24' fill='#38bdf8'/></svg>"
    let loader = AsyncImageLoader { _ in Array(svg.utf8) }
    let cache = ImageCache(maxBytes: 2 * 1_024 * 1_024)
    let url = URL(string: "https://serena.test/icon.svg")

    let root = ParityPopoverToolbarView(model: model, startDate: startDate, imageURL: url)
      .environment(\.asyncImageLoader, loader)
      .environment(\.imageCache, cache)

    let host = await SerenaAppHost.start(root: root, width: 640, height: 420)
    _ = try await host.commitAndRender(at: 0.0)
    let initialTimelineLabel = try #require(
      host.semanticTree.node(forKey: "timeline-readout")?.label
    )

    // Open auto-anchored .popover from ToolbarItem and dismiss via @Environment(\.dismiss).
    #expect(await host.invokeSemanticAction(.press, on: "toolbar-info-btn") == true)
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "toolbar-popover-title") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "toolbar-popover-dismiss") == true)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(model.showPopover == false)

    // Open .sheet from ToolbarItem and dismiss via @Environment(\.dismiss).
    #expect(await host.invokeSemanticAction(.press, on: "toolbar-sheet-btn") == true)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "toolbar-sheet-title") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "toolbar-sheet-done") == true)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(model.showSheet == false)

    // Wait briefly for AsyncImage off-actor decode + TimelineView periodic tick to advance.
    var loaded = false
    var timelineAdvanced = false
    for step in 0..<25 {
      try await Task.sleep(for: .milliseconds(20))
      _ = try await host.commitAndRender(at: 0.1 + Double(step) * 0.02)
      if host.semanticTree.node(forKey: "async-image-success") != nil {
        loaded = true
      }
      if let label = host.semanticTree.node(forKey: "timeline-readout")?.label,
        label != initialTimelineLabel
      {
        timelineAdvanced = true
      }
      if loaded && timelineAdvanced {
        break
      }
    }
    #expect(loaded == true)
    #expect(timelineAdvanced == true)
    Self.assertValidPNG(try await host.capturePNG())
  }
}
