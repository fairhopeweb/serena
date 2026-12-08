import SerenaA11y
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRef
import SerenaRuntime
import SerenaUI
import Testing

@Suite("SerenaKit Overlay & Primitive Edge Cases")
struct SerenaKitEdgeCaseTests {
  @Test("SplitPaneGeometry, ProgressBar, and Scrollbar sanitize NaN and out-of-range inputs")
  func clampingAndSanitizationEdgeCases() {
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
    #expect(ProgressBar(value: -0.5).clampedValue == 0.0)
    #expect(ProgressBar(value: 2.5).clampedValue == 1.0)
    #expect(ProgressBar(value: .nan).clampedValue == 0.0)

    let zeroTrack = Scrollbar.thumbMetrics(trackLength: -10, thumbRatio: .nan, progress: .nan)
    #expect(zeroTrack.offset == 0.0 && zeroTrack.length == 0.0)
  }

  @Test("ModalDialog.handleKey handles Escape and ContextMenu shifts inside viewport")
  @AppActor
  func modalEscapeAndContextMenuViewportClamp() async throws {
    var dismissed = false
    let dialog = ModalDialog(
      isPresented: true,
      title: "Escape Test",
      onDismiss: { dismissed = true },
      content: { Text("Body") }
    )
    #expect(dialog.handleKey(KeyEvent(code: .enter, isDown: true)) == false)
    #expect(dialog.handleKey(KeyEvent(code: .escape, isDown: false)) == false)
    #expect(dialog.handleKey(KeyEvent(code: .escape, isDown: true)) == true)
    #expect(dismissed == true)

    var clicked = false
    let ctxRoot = ZStack(alignment: .topLeading) {
      Box().frame(width: .percent(1.0), height: .percent(1.0))
      ContextMenu(
        items: [
          MenuItem(id: "copy", title: "Copy") { clicked = true },
          MenuItem(id: "paste", title: "Paste"),
        ],
        position: SIMD2(390, 290),
        viewport: LayoutRect(x: 0, y: 0, width: 400, height: 300),
        width: 180
      )
      .id("ctx-menu")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))

    let host = await SerenaAppHost.start(root: ctxRoot, width: 400, height: 300)
    _ = try await host.commitAndRender(at: 0.0)
    let rect = try #require(host.layoutRect(forKey: "ctx-menu"))
    #expect(rect.x >= 0 && rect.x + rect.width <= 400.5)
    #expect(rect.y >= 0 && rect.y + rect.height <= 300.5)
    #expect(await host.invokeSemanticAction(.press, on: "context-menu.item.copy") == true)
    #expect(clicked == true)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 400 && meta.height == 300)
  }

  @Test(
    "Vertical SplitPane, horizontal ScrollFade, all Badge variants, and textTable render cleanly")
  @AppActor
  func verticalSplitAndBadgeVariantsRender() async throws {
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
      SplitPane(orientation: .vertical, ratio: 0.45, keyPrefix: "vsplit") {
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

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 440 && meta.height == 300)
  }
}
