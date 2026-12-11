import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class SheetDemoModel {
  var isSheetOpen = true
  var backgroundClicks = 0
  var confirmClicks = 0
  var dismissCount = 0
}

private struct SheetDemoView: View {
  @Bindable var model: SheetDemoModel

  var body: some View {
    let handleDismiss: @AppActor () -> Void = {
      model.dismissCount += 1
    }
    VStack(alignment: .leading, spacing: 12) {
      Button("Background Action") {
        model.backgroundClicks += 1
      }
      .id("bg-button")
    }
    .padding(24)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .id("deploy-host")
    .sheet(isPresented: $model.isSheetOpen, onDismiss: handleDismiss) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Confirm Deployment")
          .role(.heading)
        Text("All checks passed on macOS and Linux.")
          .id("modal-body-text")
        HStack(alignment: .center, spacing: 8) {
          Button("Close") {
            model.isSheetOpen = false
          }
          .id("deploy-modal.close")
          Button("Confirm") {
            model.confirmClicks += 1
          }
          .id("modal-confirm-btn")
        }
      }
      .frame(width: 320)
    }
  }
}

@AppActor
@Observable
private final class ChromeDemoModel {
  var selectedTab = "overview"
  var splitRatio: Float = 0.35
  var expandedAccordion: Set<String> = ["sec-1"]
  var selectedMenuItem: String?
  var hoveredMenuItem: String?
  var menuDismissed = false
  var isPopoverPresented = true
  var toasts = [
    ToastItem(id: "t1", title: "Build Passed", message: "0 warnings", severity: .success),
    ToastItem(id: "t2", title: "Heads Up", message: "Cache warmed", severity: .warning),
    ToastItem(id: "t3", title: "Alert", message: "Retry queued", severity: .error),
  ]
}

private struct ChromeDemoView: View {
  @Bindable var model: ChromeDemoModel
  @Environment(\.theme) private var theme

  var body: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 10) {
        headerRow
        SplitPane(
          orientation: .horizontal,
          ratio: $model.splitRatio,
          minRatio: 0.2,
          maxRatio: 0.8,
          keyPrefix: "demo-split"
        ) {
          leftPane
        } second: {
          rightPane
        }
        .alignSelf(.stretch)
        .frame(height: 240)
        .id("demo-split")
      }
      .padding(12)
      .frame(width: .percent(1.0), height: .percent(1.0))
      .background(theme.palette.canvas)

      ToastStack(
        items: model.toasts,
        position: .bottomTrailing,
        width: 240
      ) { dismissedID in
        model.toasts.removeAll { $0.id == dismissedID }
      }
      .id("demo-toasts")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
  }

  @AppActor
  private var headerRow: some View {
    HStack(alignment: .center, spacing: 8) {
      Tabs(
        items: [
          TabItem(id: "overview", title: "Overview", badge: "3"),
          TabItem(id: "diff", title: "Diff"),
          TabItem(id: "locked", title: "Locked", isDisabled: true),
        ],
        selection: $model.selectedTab,
        keyPrefix: "demo-tabs"
      )
      .id("demo-tabs")
      Spacer()
      Button("Info") {
        model.isPopoverPresented.toggle()
      }
      .id("popover-trigger")
      .help("Run live preview")
      .popover(isPresented: $model.isPopoverPresented, arrowEdge: .bottom) {
        Text("Anchored panel")
          .id("demo-popover-text")
      }
      IconGlyphView(.spark, size: 22).id("spark-icon")
      Badge("Ready", variant: .success).id("ready-badge")
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private var leftPane: some View {
    Card(title: "Details", subtitle: "Status") {
      VStack(alignment: .leading, spacing: 8) {
        ProgressView(value: 0.72)
          .accessibilityLabel("Sync Progress")
          .id("sync-progress")
        Accordion(
          items: [
            AccordionItem(id: "sec-1", title: "Section One", bodyText: "First body"),
            AccordionItem(id: "sec-2", title: "Section Two", bodyText: "Second body"),
          ],
          expandedIDs: $model.expandedAccordion,
          keyPrefix: "demo-acc"
        )
        .alignSelf(.stretch)
      }
    }
  }

  @AppActor
  private var rightPane: some View {
    HStack(alignment: .top, spacing: 8) {
      ScrollFade(orientation: .vertical, showStartFade: true, showEndFade: true) {
        VStack(alignment: .leading, spacing: 6) {
          DropdownMenu(
            items: [
              MenuItem(id: "open", title: "Open", shortcut: "Cmd+O") {
                model.selectedMenuItem = "open"
              },
              MenuItem(id: "disabled", title: "Unavailable", isDisabled: true) {
                model.selectedMenuItem = "disabled"
              },
              .separator(id: "s1"),
              MenuItem(id: "delete", title: "Delete", isDestructive: true) {
                model.selectedMenuItem = "delete"
              },
            ],
            highlightedItemID: model.hoveredMenuItem,
            keyPrefix: "demo-menu",
            onHoverItem: { hovered in
              model.hoveredMenuItem = hovered
            },
            onDismiss: {
              model.menuDismissed = true
            }
          )
          .id("demo-menu")
        }
        .padding(8)
      }
      .alignSelf(.stretch)
      .flexGrow(1)
      Scrollbar(
        progress: 0.5,
        thumbRatio: 0.3,
        orientation: .vertical,
        trackLength: 160,
        isActive: true
      )
      .id("demo-scrollbar")
    }
  }
}

@Suite("SerenaKit Overlays, AnchorGeometry, Navigation & Chrome")
struct SerenaKitTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("AnchorGeometry.resolve flips on edge collisions and shifts within viewport bounds")
  func anchorGeometryFlipAndShift() {
    let vp = LayoutRect(x: 0, y: 0, width: 400, height: 300)
    let size = SIMD2<Float>(120, 80)
    func resolve(_ anchor: LayoutRect, _ placement: AnchorPlacement) -> ResolvedAnchorRect {
      AnchorGeometry.resolve(
        anchor: anchor,
        contentSize: size,
        viewport: vp,
        placement: placement,
        offset: 6,
        margin: 8
      )
    }

    let flippedTop = resolve(LayoutRect(x: 100, y: 250, width: 80, height: 30), .bottomStart)
    #expect(flippedTop.resolvedEdge == .top && flippedTop.didFlip && !flippedTop.didShift)
    #expect(abs(flippedTop.rect.y - 164) < 0.01)

    let flippedBottom = resolve(LayoutRect(x: 100, y: 20, width: 80, height: 24), .topCenter)
    #expect(flippedBottom.resolvedEdge == .bottom && flippedBottom.didFlip)
    #expect(abs(flippedBottom.rect.y - 50) < 0.01)

    let flippedLeading = resolve(LayoutRect(x: 340, y: 100, width: 40, height: 30), .trailingStart)
    #expect(flippedLeading.resolvedEdge == .leading && flippedLeading.didFlip)
    #expect(abs(flippedLeading.rect.x - 214) < 0.01)

    let flippedTrailing = resolve(LayoutRect(x: 20, y: 100, width: 40, height: 30), .leadingStart)
    #expect(flippedTrailing.resolvedEdge == .trailing && flippedTrailing.didFlip)
    #expect(abs(flippedTrailing.rect.x - 66) < 0.01)

    let shifted = resolve(LayoutRect(x: 330, y: 40, width: 50, height: 24), .bottomStart)
    #expect(shifted.resolvedEdge == .bottom && !shifted.didFlip && shifted.didShift)
    #expect(abs(shifted.rect.x - 272) < 0.01)
    #expect(shifted.rect.x + shifted.rect.width <= vp.width - 8 + 0.01)
  }

  @Test("AnchorGeometry.resolve safely sanitizes zero, negative, and non-finite inputs")
  func anchorGeometryNonFiniteSafety() {
    let weirdAnchor = LayoutRect(x: .nan, y: .infinity, width: -40, height: -.infinity)
    let weirdSize = SIMD2<Float>(-.nan, -20)
    let viewport = LayoutRect(x: 10, y: 20, width: 200, height: 150)

    let resolved = AnchorGeometry.resolve(
      anchor: weirdAnchor,
      contentSize: weirdSize,
      viewport: viewport,
      placement: .bottomCenter,
      offset: .nan,
      margin: -5
    )
    #expect(resolved.rect.x.isFinite)
    #expect(resolved.rect.y.isFinite)
    #expect(resolved.rect.width == 0)
    #expect(resolved.rect.height == 0)
    #expect(resolved.rect.x >= 10 && resolved.rect.x <= 210)
    #expect(resolved.rect.y >= 20 && resolved.rect.y <= 170)

    let zeroVP = AnchorGeometry.resolve(
      anchor: .zero,
      contentSize: SIMD2(100, 100),
      viewport: .zero
    )
    #expect(zeroVP.rect.x == 0 && zeroVP.rect.y == 0)
  }

  @Test(".sheet traps Tab focus inside modal, blocks background clicks, and dismisses on backdrop")
  @AppActor
  func sheetFocusTrappingAndDismiss() async throws {
    let model = SheetDemoModel()
    let host = await SerenaAppHost.start(
      root: SheetDemoView(model: model),
      width: 520,
      height: 360
    )

    _ = try await host.commitAndRender(at: 0.0)
    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 520 && meta.height == 360)

    let modalNode = try #require(host.semanticTree.node(forKey: "deploy-host.sheet"))
    #expect(modalNode.role == .dialog)
    #expect(modalNode.states.contains(.modal))

    let bgID = try #require(host.nodeID(forKey: "bg-button"))
    let closeID = try #require(host.nodeID(forKey: "deploy-modal.close"))
    let confirmID = try #require(host.nodeID(forKey: "modal-confirm-btn"))
    let allowedInModal: Set<SemanticNodeID> = [
      SemanticNodeID(closeID.rawValue),
      SemanticNodeID(confirmID.rawValue),
    ]

    for step in 0..<5 {
      let t = 0.05 + Double(step) * 0.02
      try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: t)), at: t)
      let focused = try #require(host.focusedNodeID)
      #expect(allowedInModal.contains(focused))
      #expect(focused != SemanticNodeID(bgID.rawValue))
    }

    #expect(await host.invokeSemanticAction(.press, on: "bg-button") == false)
    #expect(model.backgroundClicks == 0)

    #expect(await host.invokeSemanticAction(.press, on: "modal-confirm-btn") == true)
    #expect(model.confirmClicks == 1)

    let backdrop = PointerEvent(
      position: SIMD2(12, 12), button: .primary, phase: .down, timestamp: 0.3
    )
    let backdropUp = PointerEvent(
      position: SIMD2(12, 12), button: .primary, phase: .up, timestamp: 0.31
    )
    try await host.dispatch(.pointer(backdrop), at: 0.3)
    try await host.dispatch(.pointer(backdropUp), at: 0.31)
    _ = try await host.commitAndRender(at: 0.35)
    #expect(model.dismissCount == 1)
    #expect(model.isSheetOpen == false)

    #expect(await host.invokeSemanticAction(.press, on: "bg-button") == true)
    #expect(model.backgroundClicks == 1)
  }

  @Test("Binding-based Tabs, SplitPane drag/keys, and Accordion update state cleanly")
  @AppActor
  func tabsSplitPaneAndAccordionInteraction() async throws {
    let model = ChromeDemoModel()
    model.isPopoverPresented = false
    let host = await SerenaAppHost.start(
      root: ChromeDemoView(model: model),
      width: 680,
      height: 440,
      theme: .dark
    )

    _ = try await host.commitAndRender(at: 0.0)
    let initialPNG = try await host.capturePNG()
    let meta = try PNGCodec.validate(initialPNG)
    #expect(meta.width == 680 && meta.height == 440)

    let tabList = try #require(host.semanticTree.node(forKey: "demo-tabs"))
    #expect(tabList.role == .tabList)
    let diffTab = try #require(host.semanticTree.node(forKey: "demo-tabs.tab.diff"))
    #expect(diffTab.role == .tab)
    #expect(await host.invokeSemanticAction(.press, on: "demo-tabs.tab.diff") == true)
    #expect(model.selectedTab == "diff")
    #expect(await host.invokeSemanticAction(.press, on: "demo-tabs.tab.locked") == false)

    #expect(await host.invokeSemanticAction(.focus, on: "demo-tabs.tab.diff") == true)
    try await host.dispatch(.key(KeyEvent(code: .arrowRight, timestamp: 0.02)), at: 0.02)
    #expect(model.selectedTab == "overview")
    try await host.dispatch(.key(KeyEvent(code: .arrowLeft, timestamp: 0.03)), at: 0.03)
    #expect(model.selectedTab == "diff")

    let firstRect = try #require(host.layoutRect(forKey: "demo-split.first"))
    let secondRect = try #require(host.layoutRect(forKey: "demo-split.second"))
    #expect(firstRect.width > 100 && secondRect.width > firstRect.width)

    let handleRect = try #require(host.layoutRect(forKey: "demo-split.handle"))
    let beforeDragRatio = model.splitRatio
    try await Self.dragHorizontally(host, from: handleRect, deltaX: 120)
    #expect(model.splitRatio > beforeDragRatio + 0.12)

    #expect(await host.invokeSemanticAction(.press, on: "demo-acc.header.sec-2") == true)
    #expect(model.expandedAccordion.contains("sec-2"))
    #expect(await host.invokeSemanticAction(.press, on: "demo-acc.header.sec-2") == true)
    #expect(!model.expandedAccordion.contains("sec-2"))

    _ = try await host.commitAndRender(at: 0.08)
    let afterPNG = try await host.capturePNG()
    _ = try PNGCodec.validate(afterPNG)
    #expect(afterPNG != initialPNG)
  }

  @AppActor
  private static func dragHorizontally<V: View>(
    _ host: SerenaAppHost<V>,
    from rect: LayoutRect,
    deltaX: Float,
    startTime: Double = 0.04
  ) async throws {
    let start = SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
    let end = SIMD2(start.x + deltaX, start.y)
    try await host.dispatch(
      .pointer(PointerEvent(position: start, button: .primary, phase: .down, timestamp: startTime)),
      at: startTime
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: end, button: .primary, phase: .moved, timestamp: startTime + 0.01)
      ),
      at: startTime + 0.01
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: end, button: .primary, phase: .up, timestamp: startTime + 0.02)
      ),
      at: startTime + 0.02
    )
  }

  @Test("DropdownMenu, auto-anchored .popover/.help, Scrollbar, and ToastStack interact cleanly")
  @AppActor
  func dropdownMenuPopoverHelpScrollbarAndToastStack() async throws {
    let model = ChromeDemoModel()
    let host = await SerenaAppHost.start(
      root: ChromeDemoView(model: model),
      width: 680,
      height: 440,
      theme: .dark
    )

    _ = try await host.commitAndRender(at: 0.0)
    // Auto-anchored .popover renders inside viewport bounds.
    let popoverNode = try #require(host.semanticTree.node(forKey: "popover-trigger.popover"))
    #expect(popoverNode.role == .dialog)
    #expect(popoverNode.bounds.width > 0 && popoverNode.bounds.height > 0)
    // Dismiss popover via Escape before interacting with background controls.
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.02)), at: 0.02)
    #expect(model.isPopoverPresented == false)
    _ = try await host.commitAndRender(at: 0.04)

    let menuNode = try #require(host.semanticTree.node(forKey: "demo-menu"))
    #expect(menuNode.role == .menu)
    let disabledItem = try #require(host.semanticTree.node(forKey: "demo-menu.item.disabled"))
    #expect(disabledItem.role == .menuItem)
    #expect(disabledItem.states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.press, on: "demo-menu.item.disabled") == false)
    #expect(await host.invokeSemanticAction(.press, on: "demo-menu.item.open") == true)
    #expect(model.selectedMenuItem == "open")
    #expect(model.menuDismissed == true)

    let navItems = [
      MenuItem(id: "a", title: "A"),
      MenuItem(id: "b", title: "B", isDisabled: true),
      .separator(id: "s"),
      MenuItem(id: "c", title: "C"),
    ]
    #expect(MenuNavigation.nextSelectableID(in: navItems, from: "a", step: 1) == "c")
    #expect(MenuNavigation.nextSelectableID(in: navItems, from: "c", step: -1) == "a")

    // Hovering trigger surfaces .help tooltip cleanly with accessibilityHint.
    let triggerNode = try #require(host.semanticTree.node(forKey: "popover-trigger"))
    #expect(triggerNode.description == "Run live preview")
    let triggerCenter = SIMD2(
      triggerNode.bounds.x + triggerNode.bounds.width * 0.5,
      triggerNode.bounds.y + triggerNode.bounds.height * 0.5
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: triggerCenter, phase: .moved, timestamp: 0.1)),
      at: 0.1
    )
    _ = try await host.commitAndRender(at: 0.12)
    let tooltipNode = try #require(host.semanticTree.node(forKey: "popover-trigger.help"))
    #expect(tooltipNode.label == "Run live preview")
    #expect(tooltipNode.bounds.width > 0 && tooltipNode.bounds.height > 0)

    #expect(await host.invokeSemanticAction(.press, on: "toast.dismiss.t1") == true)
    #expect(model.toasts.count == 2)

    let metrics = Scrollbar.thumbMetrics(
      trackLength: 200,
      thumbRatio: 0.25,
      progress: 1.5,
      minThumbLength: 20
    )
    #expect(metrics.clampedProgress == 1.0)
    #expect(abs(metrics.length - 50) < 0.01)
    #expect(abs(metrics.offset - 150) < 0.01)
  }

  @Test("BuiltInIcon rasterizes every built-in vector SVG icon via SerenaImage.SVGRasterizer")
  func builtInIconsSVGRasterization() throws {
    for icon in BuiltInIcon.allCases {
      let fb = try icon.rasterize(size: 32, colorHex: "#38BDF8")
      #expect(fb.width == 32)
      #expect(fb.height == 32)
      #expect(fb.bytes.count == 32 * 32 * 4)

      var nonZeroAlphaPixels = 0
      for y in 0..<fb.height {
        for x in 0..<fb.width where fb.pixel(x: x, y: y).a > 0 {
          nonZeroAlphaPixels += 1
        }
      }
      #expect(nonZeroAlphaPixels > 12, "Icon \(icon.rawValue) should rasterize visible pixels")
    }

    let glyphView = IconGlyphView(
      .gitBranch,
      size: 24,
      tint: .srgb(red: 0.2, green: 0.6, blue: 1.0)
    )
    let tintedFB = try glyphView.rasterizedFramebuffer(pixelSize: 24, theme: .dark)
    #expect(tintedFB.width == 24 && tintedFB.height == 24)
  }

  @Test("SplitPane drag threshold matches DragMachine.defaultThreshold (4.0) without click jump")
  @AppActor
  func splitPaneDragThresholdAlignment() async throws {
    var ctrl = SplitPaneDragController()
    let wobbleSeq = [
      PointerEvent(position: SIMD2(200, 100), button: .primary, phase: .down),
      PointerEvent(position: SIMD2(202.5, 100), button: .primary, phase: .moved),
      PointerEvent(position: SIMD2(202.5, 100), button: .primary, phase: .up),
    ]
    for event in wobbleSeq {
      let next = ctrl.handlePointer(
        event, currentRatio: 0.35, containerExtent: 500, orientation: .horizontal
      )
      #expect(next == nil)
    }

    let model = ChromeDemoModel()
    model.isPopoverPresented = false
    model.splitRatio = 0.35
    let host = await SerenaAppHost.start(
      root: ChromeDemoView(model: model), width: 680, height: 440, theme: .dark
    )
    _ = try await host.commitAndRender(at: 0.0)
    let handleRect = try #require(host.layoutRect(forKey: "demo-split.handle"))

    try await Self.dragHorizontally(host, from: handleRect, deltaX: 2.5, startTime: 0.02)
    #expect(abs(model.splitRatio - 0.50) < 0.001)

    model.splitRatio = 0.30
    _ = try await host.commitAndRender(at: 0.1)
    let movedHandleRect = try #require(host.layoutRect(forKey: "demo-split.handle"))
    try await Self.dragHorizontally(host, from: movedHandleRect, deltaX: 20.0, startTime: 0.12)
    #expect(model.splitRatio > 0.31 && model.splitRatio < 0.45)

    #expect(await host.invokeSemanticAction(.press, on: "demo-split.handle") == true)
    #expect(abs(model.splitRatio - 0.50) < 0.001)
  }
}
