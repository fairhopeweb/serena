import Observation
import SerenaA11y
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class EdgeOverlayModel {
  var isSheetPresented = true
  var contextActionCount = 0
  var splitRatio: Float = 0.45
}

@Suite("SerenaKit Overlay & Primitive Edge Cases")
struct SerenaKitEdgeCaseTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("SplitPaneGeometry, Tabs navigation, ProgressView, and Scrollbar sanitize edge inputs")
  @AppActor
  func clampingAndSanitizationEdgeCases() async throws {
    #expect(SplitPaneGeometry.clampRatio(.nan, min: 0.2, max: 0.8) == 0.5)
    #expect(SplitPaneGeometry.clampRatio(0.01, min: 0.25, max: 0.75) == 0.25)
    #expect(SplitPaneGeometry.clampRatio(0.99, min: 0.75, max: 0.25) == 0.75)
    #expect(
      SplitPaneGeometry.updatedRatio(
        current: 0.5,
        delta: .nan,
        containerExtent: 400
      ) == 0.5
    )

    let emptyTabs: [TabItem] = []
    #expect(Tabs.nextSelectableID(in: emptyTabs, from: "a", step: 1) == nil)
    let allDisabled = [TabItem(id: "a", title: "A", isDisabled: true)]
    #expect(Tabs.nextSelectableID(in: allDisabled, from: "a", step: 1) == nil)
    let mixedTabs = [
      TabItem(id: "a", title: "A"),
      TabItem(id: "b", title: "B", isDisabled: true),
      TabItem(id: "c", title: "C"),
    ]
    #expect(Tabs.nextSelectableID(in: mixedTabs, from: "a", step: 1) == "c")
    #expect(Tabs.nextSelectableID(in: mixedTabs, from: "a", step: -1) == "c")

    let progressRoot = VStack(alignment: .leading, spacing: 6) {
      ProgressView(value: -0.5).id("pv-neg")
      ProgressView(value: 2.5).id("pv-high")
      ProgressView(value: Double.nan).id("pv-nan")
    }
    .padding(12)
    let host = await SerenaAppHost.start(root: progressRoot, width: 260, height: 120)
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "pv-neg")?.value == "0%")
    #expect(host.semanticTree.node(forKey: "pv-high")?.value == "100%")
    #expect(host.semanticTree.node(forKey: "pv-nan")?.value == "0%")

    let zeroTrack = Scrollbar.thumbMetrics(trackLength: -10, thumbRatio: .nan, progress: .nan)
    #expect(zeroTrack.offset == 0.0 && zeroTrack.length == 0.0)
  }

  @Test(".sheet Escape dismissal and .contextMenu viewport clamping interact cleanly")
  @AppActor
  func sheetEscapeAndContextMenuViewportClamp() async throws {
    let model = EdgeOverlayModel()
    let sheetBinding = Binding(
      get: { model.isSheetPresented },
      set: { model.isSheetPresented = $0 }
    )
    let root = VStack(alignment: .leading, spacing: 8) {
      Box()
        .frame(width: 80, height: 40)
        .background(.blue)
        .id("ctx-target")
        .contextMenu {
          Button("Copy") { model.contextActionCount += 1 }
            .id("ctx-copy")
          Button("Paste") {}
            .id("ctx-paste")
        }
    }
    .padding(top: 240, leading: 310, bottom: 0, trailing: 0)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .sheet(isPresented: sheetBinding) {
      Text("Escape Test Body")
        .id("escape-sheet-body")
    }

    let host = await SerenaAppHost.start(root: root, width: 400, height: 300)
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.semanticTree.node(forKey: "escape-sheet-body") != nil)

    // Non-Escape keys keep the sheet open; Escape dismisses it.
    try await host.dispatch(.key(KeyEvent(code: .enter, isDown: true, timestamp: 0.02)), at: 0.02)
    #expect(model.isSheetPresented == true)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.04)), at: 0.04)
    #expect(model.isSheetPresented == false)
    _ = try await host.commitAndRender(at: 0.06)

    // Opening .contextMenu near bottom-right clamps menu inside viewport and invokes items.
    #expect(await host.invokeSemanticAction(.showContextMenu, on: "ctx-target") == true)
    _ = try await host.commitAndRender(at: 0.08)
    let menuRect = try #require(host.layoutRect(forKey: "ctx-target.contextMenu"))
    #expect(menuRect.x >= 0 && menuRect.x + menuRect.width <= 400.5)
    #expect(menuRect.y >= 0 && menuRect.y + menuRect.height <= 300.5)
    #expect(await host.invokeSemanticAction(.press, on: "ctx-copy") == true)
    #expect(model.contextActionCount == 1)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 400 && meta.height == 300)
  }

  @Test(
    "Vertical SplitPane, horizontal ScrollFade, all Badge variants, and textTable render cleanly")
  @AppActor
  func verticalSplitAndBadgeVariantsRender() async throws {
    let model = EdgeOverlayModel()
    let columns = [
      VirtualizedTableColumn(id: "k", title: "Key", width: 80),
      VirtualizedTableColumn(id: "v", title: "Value", width: .auto),
    ]
    let root = VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 6) {
        ForEach(BadgeVariant.allCases, id: \.self) { variant in
          Badge("v\(variant.rawValue)", variant: variant)
        }
      }
      SplitPane(
        orientation: .vertical,
        ratio: Binding(get: { model.splitRatio }, set: { model.splitRatio = $0 }),
        keyPrefix: "vsplit"
      ) {
        ScrollFade(orientation: .horizontal, showStartFade: true, showEndFade: true) {
          HStack(spacing: 8) {
            Text("Alpha")
            Text("Beta")
            Text("Gamma")
          }
          .padding(8)
        }
      } second: {
        VirtualizedTable.textTable(
          columns: columns,
          rowCount: 100,
          viewportHeight: 110,
          keyPrefix: "mini-table"
        ) { row, col in
          "\(col.id)-\(row)"
        }
      }
      .alignSelf(.stretch)
      .frame(height: 220)
    }
    .padding(12)
    .frame(width: .percent(1.0), height: .percent(1.0))

    let host = await SerenaAppHost.start(root: root, width: 440, height: 300)
    _ = try await host.commitAndRender(at: 0.0)
    let topRect = try #require(host.layoutRect(forKey: "vsplit.first"))
    let botRect = try #require(host.layoutRect(forKey: "vsplit.second"))
    #expect(topRect.height > 40 && botRect.height > topRect.height)
    #expect(host.semanticTree.node(forKey: "mini-table.row.0") != nil)

    // Keyboard Up/Down on vertical SplitPane adjusts ratio binding cleanly.
    #expect(await host.invokeSemanticAction(.focus, on: "vsplit.handle") == true)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.05)),
      at: 0.05
    )
    #expect(abs(model.splitRatio - 0.50) < 0.001)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowUp, isDown: true, timestamp: 0.06)),
      at: 0.06
    )
    #expect(abs(model.splitRatio - 0.45) < 0.001)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 440 && meta.height == 300)
  }
}
