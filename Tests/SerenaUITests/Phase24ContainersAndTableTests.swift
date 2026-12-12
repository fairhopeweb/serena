import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Phase 24 Wave A: TabView, Structural Containers, Menu, & Table")
struct Phase24ContainersAndTableTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("TabView renders tabs with badges, switches via click & keyboard skipping disabled tabs")
  @AppActor
  func tabViewBadgesClickAndKeyboard() async throws {
    let model = TabHostModel()
    let host = await SerenaAppHost.start(
      root: BoundTabDemoView(model: model),
      width: 420,
      height: 240
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "tab-page-inbox")?.label == "InboxPage")
    #expect(host.semanticTree.node(forKey: "tab-page-updates") == nil)
    let inboxTab = try #require(host.semanticTree.node(forKey: "tab-inbox"))
    #expect(inboxTab.role == .tab && inboxTab.states.contains(.selected))
    let allLabels = host.semanticTree.nodes.values.compactMap(\.label)
    #expect(allLabels.contains("3"))
    #expect(allLabels.contains("NEW"))

    model.inboxCount = 0
    _ = await host.commit(at: 0.016)
    let updatedLabels = host.semanticTree.nodes.values.compactMap(\.label)
    #expect(!updatedLabels.contains("3"))
    #expect(!updatedLabels.contains("0"))

    #expect(await host.invokeSemanticAction(.focus, on: "tab-inbox") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowRight, isDown: true, timestamp: 0.032)),
      at: 0.032
    )
    #expect(model.selected == .updates)
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "tab-page-updates")?.label == "UpdatesPage")

    let unboundHost = await SerenaAppHost.start(
      root: UnboundTabDemoView(),
      width: 360,
      height: 200
    )
    _ = await unboundHost.commit(at: 0.0)
    #expect(unboundHost.semanticTree.node(forKey: "unbound-home") != nil)
    #expect(await unboundHost.invokeSemanticAction(.press, on: "u-tab-1") == true)
    _ = await unboundHost.commit(at: 0.016)
    #expect(unboundHost.semanticTree.node(forKey: "unbound-files") != nil)
  }

  @Test("Form styles grouped sections and DisclosureGroup expands/collapses via click and keys")
  @AppActor
  func formAndDisclosureGroupInteraction() async throws {
    let model = StructuralHostModel()
    let host = await SerenaAppHost.start(
      root: FormAndDisclosureView(model: model),
      width: 380,
      height: 260
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "form-row-1")?.label == "Account Row")
    #expect(host.semanticTree.node(forKey: "form-footer")?.label == "Settings apply immediately.")
    #expect(host.semanticTree.node(forKey: "disclosure-secret") == nil)

    let toggleNode = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Advanced" }
    )
    #expect(await host.invokeSemanticAction(.press, on: toggleNode.id) == true)
    #expect(model.isExpanded == true)
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "disclosure-secret")?.label == "Hidden Secret")

    #expect(await host.invokeSemanticAction(.focus, on: toggleNode.id) == true)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowLeft, isDown: true, timestamp: 0.032)),
      at: 0.032
    )
    #expect(model.isExpanded == false)
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "disclosure-secret") == nil)

    try await host.dispatch(
      .key(KeyEvent(code: .arrowRight, isDown: true, timestamp: 0.064)),
      at: 0.064
    )
    #expect(model.isExpanded == true)
  }

  @Test("OutlineGroup expands multi-level hierarchy and retains per-row state across rebuilds")
  @AppActor
  func outlineGroupHierarchyAndStateRetention() async throws {
    let tree = [
      TreeItem(
        id: "src",
        name: "Sources",
        children: [
          TreeItem(
            id: "ui",
            name: "SerenaUI",
            children: [TreeItem(id: "view", name: "View.swift", children: nil)]
          )
        ]
      )
    ]
    let model = StructuralHostModel()
    let host = await SerenaAppHost.start(
      root: OutlineDemoView(model: model, items: tree),
      width: 320,
      height: 260
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "outline-label-src")?.label == "Sources")
    #expect(host.semanticTree.node(forKey: "outline-label-ui") == nil)

    #expect(await host.invokeSemanticAction(.press, on: "outline.row.src") == true)
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "outline-label-ui")?.label == "SerenaUI")
    #expect(host.semanticTree.node(forKey: "outline-label-view") == nil)

    #expect(await host.invokeSemanticAction(.press, on: "outline.row.ui") == true)
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "outline-label-view")?.label == "View.swift")

    model.parentTick += 1
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "outline-label-view")?.label == "View.swift")
  }

  @Test("ContentUnavailableView renders custom actions and .search / .search(text:) presets")
  @AppActor
  func contentUnavailablePresets() async throws {
    let host = await SerenaAppHost.start(
      root: VStack(spacing: 8) {
        ContentUnavailableView.search
        ContentUnavailableView.search(text: "serena")
        ContentUnavailableView {
          Text("No Bookmarks").id("empty-title")
        } description: {
          Text("Add items to see them here.").id("empty-desc")
        } actions: {
          Button("Reload") {}.id("empty-action")
        }
      },
      width: 400,
      height: 360
    )

    _ = await host.commit(at: 0.0)
    let labels = host.semanticTree.nodes.values.compactMap(\.label)
    #expect(labels.contains("No Results"))
    #expect(labels.contains("No Results for \"serena\""))
    #expect(host.semanticTree.node(forKey: "empty-title")?.label == "No Bookmarks")
    #expect(host.semanticTree.node(forKey: "empty-desc")?.label == "Add items to see them here.")
    #expect(host.semanticTree.node(forKey: "empty-action")?.role == .button)
  }

  @Test("Menu opens anchored via AnchorGeometry, activates items via pointer/keys, and dismisses")
  @AppActor
  func menuAnchorPlacementSelectionAndDismissal() async throws {
    let model = StructuralHostModel()
    let host = await SerenaAppHost.start(
      root: MenuDemoView(model: model),
      width: 400,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "actions-menu.menu") == nil)

    #expect(await host.invokeSemanticAction(.press, on: "actions-menu") == true)
    _ = try await host.commitAndRender(at: 0.016)
    let panelRect = try #require(host.layoutRect(forKey: "actions-menu.menu"))
    let triggerRect = try #require(host.layoutRect(forKey: "actions-menu"))
    #expect(panelRect.y >= triggerRect.y + triggerRect.height)
    #expect(host.semanticTree.node(forKey: "menu-item-copy")?.role == .menuItem)

    let copyRect = try #require(host.layoutRect(forKey: "menu-item-copy"))
    let copyPoint = SIMD2<Float>(copyRect.x + 12, copyRect.y + copyRect.height * 0.5)
    let pickAtCopy = await host.pick(at: copyPoint)
    #expect(pickAtCopy.hits.map(\.key).contains("menu-item-copy"))
    try await host.dispatch(
      .pointer(PointerEvent(position: copyPoint, button: .primary, phase: .down, timestamp: 0.03)),
      at: 0.03
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: copyPoint, button: .primary, phase: .up, timestamp: 0.04)),
      at: 0.04
    )
    #expect(model.menuResult == "copied")
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.semanticTree.node(forKey: "actions-menu.menu") == nil)

    model.menuOpenTriggerY = 260
    _ = try await host.commitAndRender(at: 0.06)
    #expect(await host.invokeSemanticAction(.press, on: "actions-menu") == true)
    _ = try await host.commitAndRender(at: 0.07)
    let flippedPanel = try #require(host.layoutRect(forKey: "actions-menu.menu"))
    let bottomTrigger = try #require(host.layoutRect(forKey: "actions-menu"))
    #expect(flippedPanel.y + flippedPanel.height <= bottomTrigger.y + 1.0)

    let outsideEvent = PointerEvent(
      position: SIMD2<Float>(350, 20),
      button: .primary,
      phase: .down,
      timestamp: 0.08
    )
    try await host.dispatch(.pointer(outsideEvent), at: 0.08)
    _ = try await host.commitAndRender(at: 0.09)
    #expect(host.semanticTree.node(forKey: "actions-menu.menu") == nil)

    #expect(await host.invokeSemanticAction(.press, on: "actions-menu") == true)
    _ = try await host.commitAndRender(at: 0.13)
    #expect(await host.invokeSemanticAction(.focus, on: "actions-menu") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.14)),
      at: 0.14
    )
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.15)),
      at: 0.15
    )
    try await host.dispatch(.key(KeyEvent(code: .enter, isDown: true, timestamp: 0.16)), at: 0.16)
    #expect(model.menuResult == "deleted")
  }

  @Test("Menu portals outside clipToBounds containers and dismisses on unfocused global Escape")
  @AppActor
  func menuPortalUnclippedAndUnfocusedGlobalEscape() async throws {
    let model = StructuralHostModel()
    let host = await SerenaAppHost.start(
      root: ClippedMenuDemoView(model: model),
      width: 400,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.press, on: "clipped-menu") == true)
    _ = try await host.commitAndRender(at: 0.016)

    let hostClipBox = try #require(host.layoutRect(forKey: "clipped-host-box"))
    let secondRect = try #require(host.layoutRect(forKey: "clipped-menu-second"))
    // Portal places the menu panel outside the 140x48 clipToBounds ancestor so it is unclipped.
    #expect(secondRect.y > hostClipBox.y + hostClipBox.height)
    let secondPoint = SIMD2<Float>(secondRect.x + 12, secondRect.y + secondRect.height * 0.5)
    let pickAtSecond = await host.pick(at: secondPoint)
    #expect(pickAtSecond.hits.map(\.key).contains("clipped-menu-second"))

    let downSecond = PointerEvent(
      position: secondPoint, button: .primary, phase: .down, timestamp: 0.03
    )
    let upSecond = PointerEvent(
      position: secondPoint, button: .primary, phase: .up, timestamp: 0.04
    )
    try await host.dispatch(.pointer(downSecond), at: 0.03)
    try await host.dispatch(.pointer(upSecond), at: 0.04)
    #expect(model.menuResult == "second")
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.semanticTree.node(forKey: "clipped-menu.menu") == nil)

    // Re-open without focusing the trigger, verify unfocused global Escape closes the menu.
    #expect(await host.invokeSemanticAction(.press, on: "clipped-menu") == true)
    _ = try await host.commitAndRender(at: 0.06)
    if let focused = host.focusedNodeID {
      _ = await host.invokeSemanticAction(.blur, on: focused)
    }
    #expect(host.focusedNodeID == nil)
    #expect(host.semanticTree.node(forKey: "clipped-menu.menu") != nil)

    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.07)), at: 0.07)
    _ = try await host.commitAndRender(at: 0.08)
    #expect(host.semanticTree.node(forKey: "clipped-menu.menu") == nil)
  }
}

extension Phase24ContainersAndTableTests {
  @Test("Declarative Table sorts via clickable headers, selects rows, and virtualizes 1M rows")
  @AppActor
  func declarativeTableSortSelectionAndMillionRowVirtualization() async throws {
    let model = TableHostModel()
    let host = await SerenaAppHost.start(
      root: DeclarativeTableDemoView(model: model),
      width: 360,
      height: 220
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.press, on: "table.col.0") == true)
    #expect(model.sortOrder.count == 1 && model.sortOrder[0].order == .forward)
    _ = try await host.commitAndRender(at: 0.016)
    let alphaRect = try #require(host.layoutRect(forKey: "table.row.2"))
    let charlieRect = try #require(host.layoutRect(forKey: "table.row.1"))
    #expect(alphaRect.y < charlieRect.y)

    #expect(await host.invokeSemanticAction(.press, on: "table.col.0") == true)
    #expect(model.sortOrder[0].order == .reverse)
    _ = try await host.commitAndRender(at: 0.032)
    let alphaRev = try #require(host.layoutRect(forKey: "table.row.2"))
    let charlieRev = try #require(host.layoutRect(forKey: "table.row.1"))
    #expect(charlieRev.y < alphaRev.y)

    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(charlieRev.x + 12, charlieRev.y + charlieRev.height * 0.5),
          button: .primary,
          phase: .down,
          timestamp: 0.048
        )
      ),
      at: 0.048
    )
    #expect(model.selectedIDs == [1])
    let bravoRect = try #require(host.layoutRect(forKey: "table.row.3"))
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(bravoRect.x + 12, bravoRect.y + bravoRect.height * 0.5),
          button: .primary,
          phase: .down,
          modifiers: .meta,
          timestamp: 0.064
        )
      ),
      at: 0.064
    )
    #expect(model.selectedIDs == [1, 3])

    let controller = ListController(count: 1_000_000, estimatedRowHeight: 34, viewportExtent: 200)
    let millionHost = await SerenaAppHost.start(
      root: Table(VirtualMillionRows(), controller: controller, rowHeight: 34) {
        TableColumn("Service", value: \.name)
        TableColumn("Latency") { row in Text("\(row.latencyMs)") }.width(80)
      }
      .frame(width: 400, height: 240),
      width: 400,
      height: 240
    )
    _ = await millionHost.commit(at: 0.0)
    let materializedRowNodes = millionHost.semanticTree.nodes.values.filter {
      $0.key?.hasPrefix("table.row.") == true
    }
    #expect(materializedRowNodes.count > 0 && materializedRowNodes.count < 40)
    #expect(controller.count == 1_000_000)
  }

  @Test("KeyPathComparator and Table maintain strict weak ordering for NaN, +/-inf, and nil")
  @AppActor
  func keyPathComparatorAndTableFloatDoubleNaNOrdering() async throws {
    let model = MetricTableModel()
    let floatFwd = KeyPathComparator(\MetricRow.scoreF, order: .forward)
    let floatRev = KeyPathComparator(\MetricRow.scoreF, order: .reverse)
    let doubleFwd = KeyPathComparator(\MetricRow.scoreD, order: .forward)
    let optFwd = KeyPathComparator(\MetricRow.optionalD, order: .forward)
    let optRev = KeyPathComparator(\MetricRow.optionalD, order: .reverse)

    // Verify strict weak ordering antisymmetry across all pairs including duplicates and NaNs.
    for a in model.rows {
      #expect(floatFwd.compare(a, a) == 0)
      #expect(optFwd.compare(a, a) == 0)
      for b in model.rows {
        #expect(floatFwd.compare(a, b) == -floatFwd.compare(b, a))
        #expect(floatRev.compare(a, b) == -floatRev.compare(b, a))
        #expect(optFwd.compare(a, b) == -optFwd.compare(b, a))
      }
    }

    let sortedFloatFwd = model.rows.sorted(using: [floatFwd]).map(\.id)
    #expect(sortedFloatFwd.first == "negInf")
    #expect(sortedFloatFwd.suffix(2).allSatisfy { $0.hasPrefix("nan") })

    let sortedFloatRev = model.rows.sorted(using: [floatRev]).map(\.id)
    #expect(sortedFloatRev.prefix(2).allSatisfy { $0.hasPrefix("nan") })
    #expect(sortedFloatRev.last == "negInf")

    let sortedDoubleFwd = model.rows.sorted(using: [doubleFwd]).map(\.id)
    #expect(sortedDoubleFwd.first == "negInf")
    #expect(sortedDoubleFwd.suffix(2).allSatisfy { $0.hasPrefix("nan") })

    let sortedOptFwd = model.rows.sorted(using: [optFwd]).map(\.id)
    #expect(sortedOptFwd.first == "negInf")
    #expect(sortedOptFwd.last == "nilRow")
    let sortedOptRev = model.rows.sorted(using: [optRev]).map(\.id)
    #expect(sortedOptRev.first == "nilRow")
    #expect(sortedOptRev.last == "negInf")

    // Live Float & Double Table sorts cleanly forward & reverse without trapping on NaN.
    let host = await SerenaAppHost.start(
      root: FloatTableDemoView(model: model),
      width: 320,
      height: 320
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.press, on: "table.col.0") == true)
    _ = try await host.commitAndRender(at: 0.016)
    let negInfFwd = try #require(host.layoutRect(forKey: "table.row.negInf"))
    let posInfFwd = try #require(host.layoutRect(forKey: "table.row.posInf"))
    let nan1Fwd = try #require(host.layoutRect(forKey: "table.row.nan1"))
    #expect(negInfFwd.y < posInfFwd.y && posInfFwd.y < nan1Fwd.y)

    #expect(await host.invokeSemanticAction(.press, on: "table.col.1") == true)
    #expect(await host.invokeSemanticAction(.press, on: "table.col.1") == true)
    _ = try await host.commitAndRender(at: 0.032)
    let negInfRev = try #require(host.layoutRect(forKey: "table.row.negInf"))
    let posInfRev = try #require(host.layoutRect(forKey: "table.row.posInf"))
    let nan1Rev = try #require(host.layoutRect(forKey: "table.row.nan1"))
    #expect(nan1Rev.y < posInfRev.y && posInfRev.y < negInfRev.y)
  }
}
