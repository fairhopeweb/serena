import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaKit
import SerenaLayout
import SerenaRef
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class ModalDemoModel {
  var isModalOpen = true
  var backgroundClicks = 0
  var confirmClicks = 0
  var dismissCount = 0
}

private struct ModalDemoView: View {
  let model: ModalDemoModel

  var body: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 12) {
        Button("Background Action") {
          model.backgroundClicks += 1
        }
        .id("bg-button")
      }
      .padding(24)
      .frame(width: .percent(1.0), height: .percent(1.0))

      ModalDialog(
        isPresented: model.isModalOpen,
        title: "Confirm Deployment",
        subtitle: "Promote build #42 to production?",
        width: 320,
        keyPrefix: "deploy-modal",
        onDismiss: {
          model.dismissCount += 1
          model.isModalOpen = false
        }
      ) {
        Text("All checks passed on macOS and Linux.")
          .id("modal-body-text")
      } footer: {
        Button("Confirm") {
          model.confirmClicks += 1
        }
        .id("modal-confirm-btn")
      }
      .id("deploy-modal")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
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
  var toasts = [
    ToastItem(id: "t1", title: "Build Passed", message: "0 warnings", severity: .success),
    ToastItem(id: "t2", title: "Heads Up", message: "Cache warmed", severity: .warning),
    ToastItem(id: "t3", title: "Alert", message: "Retry queued", severity: .error),
  ]
  var hoverState: HoverDelayMachine.State = .idle
}

private struct ChromeDemoView: View {
  let model: ChromeDemoModel
  @Environment(\.theme) private var theme

  var body: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .center, spacing: 8) {
          Tabs(
            items: [
              TabItem(id: "overview", title: "Overview", badge: "3"),
              TabItem(id: "diff", title: "Diff"),
              TabItem(id: "locked", title: "Locked", isDisabled: true),
            ],
            selectedID: model.selectedTab,
            keyPrefix: "demo-tabs"
          ) { nextID in
            model.selectedTab = nextID
          }
          .id("demo-tabs")
          Spacer()
          IconGlyphView(.spark, size: 22).id("spark-icon")
          Badge("Ready", variant: .success).id("ready-badge")
        }
        .alignSelf(.stretch)

        SplitPane(
          orientation: .horizontal,
          ratio: model.splitRatio,
          minRatio: 0.2,
          maxRatio: 0.8,
          keyPrefix: "demo-split",
          onRatioChange: { updated in
            model.splitRatio = updated
          }
        ) {
          Card(title: "Details", subtitle: "Status") {
            VStack(alignment: .leading, spacing: 8) {
              ProgressBar(value: 0.72, label: "Sync Progress").id("sync-progress")
              Accordion(
                items: [
                  AccordionItem(id: "sec-1", title: "Section One", bodyText: "First body"),
                  AccordionItem(id: "sec-2", title: "Section Two", bodyText: "Second body"),
                ],
                expandedIDs: model.expandedAccordion,
                keyPrefix: "demo-acc"
              ) { toggled in
                if model.expandedAccordion.contains(toggled) {
                  model.expandedAccordion.remove(toggled)
                } else {
                  model.expandedAccordion.insert(toggled)
                }
              }
              .alignSelf(.stretch)
            }
          }
        } second: {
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
        .alignSelf(.stretch)
        .frame(height: 240)
        .id("demo-split")
      }
      .padding(12)
      .frame(width: .percent(1.0), height: .percent(1.0))
      .background(theme.palette.canvas)

      Popover(
        isPresented: true,
        anchor: LayoutRect(x: 40, y: 36, width: 80, height: 24),
        contentSize: SIMD2(160, 48),
        placement: .bottomStart,
        label: "Info Popover"
      ) {
        Text("Anchored panel")
      }
      .id("demo-popover")

      Tooltip(
        "Run live preview",
        hoverState: model.hoverState,
        targetNodeID: NodeID(99),
        anchorRect: LayoutRect(x: 240, y: 120, width: 60, height: 24)
      )
      .id("demo-tooltip")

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
}

@Suite("SerenaKit Overlays, AnchorGeometry, Navigation & Chrome")
struct SerenaKitTests {
  @Test("AnchorGeometry.resolve flips on edge collisions and shifts within viewport bounds")
  func anchorGeometryFlipAndShift() {
    let viewport = LayoutRect(x: 0, y: 0, width: 400, height: 300)
    let size = SIMD2<Float>(120, 80)

    // Bottom collision flips to top.
    let bottomAnchor = LayoutRect(x: 100, y: 250, width: 80, height: 30)
    let flippedTop = AnchorGeometry.resolve(
      anchor: bottomAnchor,
      contentSize: size,
      viewport: viewport,
      placement: .bottomStart,
      offset: 6,
      margin: 8
    )
    #expect(flippedTop.resolvedEdge == .top)
    #expect(flippedTop.didFlip == true)
    #expect(flippedTop.didShift == false)
    #expect(abs(flippedTop.rect.y - 164) < 0.01)

    // Top collision flips to bottom.
    let topAnchor = LayoutRect(x: 100, y: 20, width: 80, height: 24)
    let flippedBottom = AnchorGeometry.resolve(
      anchor: topAnchor,
      contentSize: size,
      viewport: viewport,
      placement: .topCenter,
      offset: 6,
      margin: 8
    )
    #expect(flippedBottom.resolvedEdge == .bottom)
    #expect(flippedBottom.didFlip == true)
    #expect(abs(flippedBottom.rect.y - 50) < 0.01)

    // Trailing collision flips to leading.
    let rightAnchor = LayoutRect(x: 340, y: 100, width: 40, height: 30)
    let flippedLeading = AnchorGeometry.resolve(
      anchor: rightAnchor,
      contentSize: size,
      viewport: viewport,
      placement: .trailingStart,
      offset: 6,
      margin: 8
    )
    #expect(flippedLeading.resolvedEdge == .leading)
    #expect(flippedLeading.didFlip == true)
    #expect(abs(flippedLeading.rect.x - 214) < 0.01)

    // Leading collision flips to trailing.
    let leftAnchor = LayoutRect(x: 20, y: 100, width: 40, height: 30)
    let flippedTrailing = AnchorGeometry.resolve(
      anchor: leftAnchor,
      contentSize: size,
      viewport: viewport,
      placement: .leadingStart,
      offset: 6,
      margin: 8
    )
    #expect(flippedTrailing.resolvedEdge == .trailing)
    #expect(flippedTrailing.didFlip == true)
    #expect(abs(flippedTrailing.rect.x - 66) < 0.01)

    // Cross-axis right overflow shifts inside viewport without flipping.
    let nearRight = LayoutRect(x: 330, y: 40, width: 50, height: 24)
    let shifted = AnchorGeometry.resolve(
      anchor: nearRight,
      contentSize: size,
      viewport: viewport,
      placement: .bottomStart,
      offset: 6,
      margin: 8
    )
    #expect(shifted.resolvedEdge == .bottom)
    #expect(shifted.didFlip == false)
    #expect(shifted.didShift == true)
    #expect(abs(shifted.rect.x - 272) < 0.01)
    #expect(shifted.rect.x + shifted.rect.width <= viewport.width - 8 + 0.01)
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

  @Test(
    "ModalDialog traps Tab focus inside modal, blocks background clicks, and dismisses on backdrop")
  @AppActor
  func modalDialogFocusTrappingAndDismiss() async throws {
    let model = ModalDemoModel()
    let host = await SerenaAppHost.start(
      root: ModalDemoView(model: model),
      width: 520,
      height: 360
    )

    _ = try await host.commitAndRender(at: 0.0)
    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 520 && meta.height == 360)

    let modalNode = try #require(host.semanticTree.node(forKey: "deploy-modal"))
    #expect(modalNode.role == .dialog)
    #expect(modalNode.states.contains(.modal))

    let bgID = try #require(host.nodeID(forKey: "bg-button"))
    let closeID = try #require(host.nodeID(forKey: "deploy-modal.close"))
    let confirmID = try #require(host.nodeID(forKey: "modal-confirm-btn"))
    let allowedInModal: Set<SemanticNodeID> = [
      SemanticNodeID(closeID.rawValue),
      SemanticNodeID(confirmID.rawValue),
    ]

    // Repeated Tab presses must cycle strictly within modal controls, never focusing bg-button.
    for step in 0..<5 {
      let t = 0.05 + Double(step) * 0.02
      try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: t)), at: t)
      let focused = try #require(host.focusedNodeID)
      #expect(allowedInModal.contains(focused))
      #expect(focused != SemanticNodeID(bgID.rawValue))
    }

    // Semantic press on background button must be blocked by active modal trap.
    let bgInvoked = await host.invokeSemanticAction(.press, on: "bg-button")
    #expect(bgInvoked == false)
    #expect(model.backgroundClicks == 0)

    // Clicking inside the modal Confirm button works normally.
    let confirmInvoked = await host.invokeSemanticAction(.press, on: "modal-confirm-btn")
    #expect(confirmInvoked == true)
    #expect(model.confirmClicks == 1)

    // Clicking the backdrop outside the centered card dismisses the modal.
    let backdropClick = SIMD2<Float>(12, 12)
    try await host.dispatch(
      .pointer(
        PointerEvent(position: backdropClick, button: .primary, phase: .down, timestamp: 0.3)),
      at: 0.3
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: backdropClick, button: .primary, phase: .up, timestamp: 0.31)),
      at: 0.31
    )
    #expect(model.dismissCount == 1)
    #expect(model.isModalOpen == false)

    // After dismissal, background button is reachable again.
    _ = try await host.commitAndRender(at: 0.35)
    let bgInvokedAfter = await host.invokeSemanticAction(.press, on: "bg-button")
    #expect(bgInvokedAfter == true)
    #expect(model.backgroundClicks == 1)
  }

  @Test("Tabs, SplitPane, and Accordion render and update state cleanly")
  @AppActor
  func tabsSplitPaneAndAccordionInteraction() async throws {
    let model = ChromeDemoModel()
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

    let firstRect = try #require(host.layoutRect(forKey: "demo-split.first"))
    let secondRect = try #require(host.layoutRect(forKey: "demo-split.second"))
    #expect(firstRect.width > 100 && secondRect.width > firstRect.width)

    var dragCtrl = SplitPaneDragController()
    _ = dragCtrl.handlePointer(
      PointerEvent(position: SIMD2(200, 100), button: .primary, phase: .down),
      currentRatio: 0.35,
      containerExtent: 500,
      orientation: .horizontal
    )
    let draggedRatio = dragCtrl.handlePointer(
      PointerEvent(position: SIMD2(350, 100), button: .primary, phase: .moved),
      currentRatio: 0.35,
      containerExtent: 500,
      orientation: .horizontal,
      minRatio: 0.2,
      maxRatio: 0.8
    )
    #expect(abs((draggedRatio ?? 0) - 0.65) < 0.01)

    #expect(await host.invokeSemanticAction(.press, on: "demo-acc.header.sec-2") == true)
    #expect(model.expandedAccordion.contains("sec-2"))

    _ = try await host.commitAndRender(at: 0.05)
    let afterPNG = try await host.capturePNG()
    _ = try PNGCodec.validate(afterPNG)
    #expect(afterPNG != initialPNG)
  }

  @Test("DropdownMenu, Tooltip via HoverDelayMachine, Scrollbar, and ToastStack interact cleanly")
  @AppActor
  func dropdownMenuTooltipScrollbarAndToastStack() async throws {
    let model = ChromeDemoModel()
    let host = await SerenaAppHost.start(
      root: ChromeDemoView(model: model),
      width: 680,
      height: 440,
      theme: .dark
    )

    _ = try await host.commitAndRender(at: 0.0)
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

    var hoverSeq = AttemptSequence()
    let enterEffects = HoverDelayMachine.step(
      state: &model.hoverState,
      sequence: &hoverSeq,
      event: .enter(nodeID: NodeID(99), now: 1.0, delay: 0.25)
    )
    var scheduledAttempt: Attempt?
    enterEffects.forEachEffect { effect in
      if case .scheduleTimer(let attempt, _) = effect {
        scheduledAttempt = attempt
      }
    }
    let hiddenTooltip = try #require(host.semanticTree.node(forKey: "demo-tooltip"))
    #expect(hiddenTooltip.states.contains(.hidden))
    #expect(hiddenTooltip.bounds == .zero)
    let attempt = try #require(scheduledAttempt)
    _ = HoverDelayMachine.step(
      state: &model.hoverState,
      sequence: &hoverSeq,
      event: .due(attempt: attempt, now: 1.3)
    )
    _ = try await host.commitAndRender(at: 1.3)
    let visibleTooltip = try #require(host.semanticTree.node(forKey: "demo-tooltip"))
    #expect(!visibleTooltip.states.contains(.hidden))
    #expect(visibleTooltip.label == "Run live preview")
    #expect(visibleTooltip.bounds.width > 0 && visibleTooltip.bounds.height > 0)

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
}
