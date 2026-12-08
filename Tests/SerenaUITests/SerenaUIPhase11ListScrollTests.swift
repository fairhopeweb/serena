import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRef
import SerenaRuntime
import SerenaUI
import Testing

// MARK: - Test Models & Views

@AppActor
private final class ProxyCapture {
  var proxy: ScrollViewProxy?
}

@AppActor
@Observable
private final class SelectionListModel {
  var selected: Set<String> = []
  var singleSelected: String?
  var activated: [String] = []
}

@AppActor
@Observable
private final class IndicatorToggleModel {
  var visibility = ScrollIndicatorVisibility.visible
  var tallContent = true
}

private struct ListItem: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
}

private struct MillionRowListView: View {
  let controller: ListController
  let capture: ProxyCapture

  var body: some View {
    ScrollViewReader { proxy in
      capture.proxy = proxy
      return List(count: 1_000_000, controller: controller) { index in
        Text("Row #\(index)").id("row-\(index)")
      }
      .frame(width: 320, height: 400)
      .id("million-list")
    }
  }
}

private struct StickySectionsGPUView: View {
  var body: some View {
    ScrollView(indicators: .hidden) {
      Section {
        Box()
          .frame(width: 160, height: 130)
          .background(Color(red: 0, green: 1, blue: 0, alpha: 1))
          .id("body-a")
      } header: {
        Box()
          .frame(width: 160, height: 30)
          .background(Color(red: 1, green: 0, blue: 0, alpha: 1))
          .id("header-a")
      }
      Section {
        Box()
          .frame(width: 160, height: 130)
          .background(Color(red: 1, green: 1, blue: 0, alpha: 1))
          .id("body-b")
      } header: {
        Box()
          .frame(width: 160, height: 30)
          .background(Color(red: 0, green: 0, blue: 1, alpha: 1))
          .id("header-b")
      }
    }
    .frame(width: 160, height: 100)
    .id("sticky-scroller")
  }
}

private struct SelectableListView: View {
  let items: [ListItem]
  let controller: ListController
  @Bindable var model: SelectionListModel

  var body: some View {
    List(
      items,
      controller: controller,
      selection: $model.selected,
      estimatedRowHeight: 32.0,
      onActivate: { model.activated.append($0) }
    ) { item in
      Text(item.title).id("cell-\(item.id)")
    }
    .frame(width: 280, height: 160)
    .id("selectable-list")
  }
}

private struct SingleSelectListView: View {
  let items: [ListItem]
  @Bindable var model: SelectionListModel

  var body: some View {
    List(items, selection: $model.singleSelected, estimatedRowHeight: 32.0) { item in
      Text(item.title).id("single-\(item.id)")
    }
    .frame(width: 260, height: 160)
    .id("single-list")
  }
}

private struct ScrollViewTestView: View {
  let position: ScrollPosition
  let model: IndicatorToggleModel
  let onOffsetYChange: @AppActor (Float, Float) -> Void

  var body: some View {
    ScrollView(clipFade: SIMD4(8, 0, 8, 0)) {
      ForEach(0..<(model.tallContent ? 8 : 1), id: \.self) { idx in
        Box()
          .frame(width: 240, height: 100)
          .background(
            idx.isMultiple(of: 2)
              ? Color(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
              : Color(red: 0.15, green: 0.35, blue: 0.7, alpha: 1)
          )
          .id("page-\(idx)")
      }
    }
    .frame(width: 240, height: 200)
    .id("sv2")
    .scrollIndicators(model.visibility)
    .scrollTargetBehavior(.paging(pageExtent: 200))
    .scrollPosition(position)
    .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }, action: onOffsetYChange)
  }
}

// MARK: - Helpers

private func countDescriptorNodes(_ node: NodeDescriptor) -> Int {
  1 + node.children.reduce(0) { $0 + countDescriptorNodes($1) }
}

private func hasScrollIndicator(_ node: NodeDescriptor) -> Bool {
  if node.label == "scroll-indicator" { return true }
  return node.children.contains(where: hasScrollIndicator)
}

private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findDescriptor(child, key: key) { return match }
  }
  return nil
}

// MARK: - Test Suite

@Suite("SerenaUI Phase 11 Wave B2a ScrollView, Sticky Section, 1M List, & Lazy Stacks")
struct SerenaUIPhase11ListScrollTests {
  @Test("1M-row variable-height List: <=35 nodes, O(log N) jump <1ms, anchor-stable, 0-commit")
  @AppActor
  func millionRowVariableHeightList() async throws {
    let controller = ListController(
      count: 1_000_000,
      estimatedRowHeight: 40.0,
      viewportExtent: 400.0,
      overscan: 4
    )
    controller.reportMeasuredHeight(at: 0, height: 80.0)
    controller.reportMeasuredHeight(at: 2, height: 60.0)
    controller.reportMeasuredHeight(at: 750_000, height: 96.0)

    let capture = ProxyCapture()
    let host = await SerenaAppHost.start(
      root: MillionRowListView(controller: controller, capture: capture),
      width: 320,
      height: 400
    )

    _ = await host.commit(at: 0.0)
    let initialNodeCount = countDescriptorNodes(host.lowerDescriptor())
    #expect(initialNodeCount <= 35)
    #expect(controller.materializedRange.count <= 20)

    // ScrollViewReader jumps directly to unmaterialized row 750_000 in O(log N) (< 1 ms).
    let proxy = try #require(capture.proxy)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      proxy.scrollTo(750_000, anchor: .center)
    }
    #expect(elapsed < .milliseconds(1))
    #expect(controller.materializedRange.contains(750_000))
    let expectedOffset = controller.resolveTargetOffset(rowIndex: 750_000, anchor: .center)
    #expect(abs(controller.scrollOffset - expectedOffset) < 1e-6)

    _ = await host.commit(at: 0.016)
    let jumpedNodeCount = countDescriptorNodes(host.lowerDescriptor())
    #expect(jumpedNodeCount <= 35)
    #expect(host.semanticTree.node(forKey: "row-750000")?.label == "Row #750000")

    // Anchor-stable height measurement above viewport keeps zero scroll jump.
    let anchorRow = controller.index.rowIndex(atOffset: controller.scrollOffset)
    let visualYBefore = controller.index.offset(of: anchorRow) - controller.scrollOffset
    let delta = controller.reportMeasuredHeight(at: anchorRow - 2, height: 140.0)
    #expect(abs(delta - 100.0) < 1e-6)
    let visualYAfter = controller.index.offset(of: anchorRow) - controller.scrollOffset
    #expect(abs(visualYAfter - visualYBefore) < 1e-6)

    // Intra-window scrolling returns needsWindowCommit == false (0 @AppActor commits).
    let baseOffset = controller.scrollOffset
    let rangeBefore = controller.materializedRange
    let windowCommitsBefore = controller.windowCommitCount
    for step in [10.0, 20.0, 35.0] {
      let next = baseOffset + step
      #expect(controller.needsWindowCommit(forScrollOffset: next) == false)
      #expect(controller.updateScrollOffset(next) == false)
    }
    #expect(controller.materializedRange == rangeBefore)
    #expect(controller.windowCommitCount == windowCommitsBefore)

    // Scrolling past overscan triggers a window commit cleanly.
    let farOffset = baseOffset + 240.0
    #expect(controller.needsWindowCommit(forScrollOffset: farOffset) == true)
    #expect(controller.updateScrollOffset(farOffset) == true)
    #expect(controller.windowCommitCount == windowCommitsBefore + 1)
  }

  @Test("GPU Sticky Section header pins at 120 Hz and pushes out smoothly with 0 @AppActor commits")
  @AppActor
  func gpuStickySectionHeadersZeroAppCommits() async throws {
    let host = await SerenaAppHost.start(
      root: StickySectionsGPUView(),
      width: 160,
      height: 100,
      theme: .dark,
      preferNativeWebGPU: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.session.commitCount == 1)

    let scrollerID = try #require(host.nodeID(forKey: "sticky-scroller"))
    let fb0 = await host.pipeline.framebuffer()
    let px0 = fb0.pixel(x: 80, y: 15)
    #expect(px0.r > 220 && px0.g < 30 && px0.b < 30)
    #expect(await host.pick(at: SIMD2(80, 15)).key == "header-a")

    // Dispatch 5 @RenderActor scroll steps with ZERO @AppActor commits!
    let deltas: [Double] = [30, 30, 40, 30, 15]
    let expectedTops: [Float] = [0, 0, 0, 0, -15]
    for (step, delta) in deltas.enumerated() {
      await host.pipeline.scroll(nodeID: scrollerID, delta: SIMD2(0, delta))
      _ = try await host.renderFrame(at: Double(step + 1) / 120.0)
      #expect(host.session.commitCount == 1)

      let topPick = await host.pick(at: SIMD2(80, 5))
      #expect(topPick.key == "header-a")
      if let rect = topPick.rect {
        #expect(abs(rect.y - expectedTops[step]) < 0.5)
      }
      let topPx = await host.pipeline.framebuffer().pixel(x: 80, y: 5)
      #expect(topPx.r > 220 && topPx.g < 30 && topPx.b < 30)
    }

    // At cumulative scroll=145: header-a pushed halfway out (y=-15..15), header-b rises below.
    let fbPush = await host.pipeline.framebuffer()
    let belowPush = fbPush.pixel(x: 80, y: 25)
    #expect(belowPush.b > 220 && belowPush.r < 30)

    // Scroll to 170: header-b is now pinned at viewport top with still 0 extra @AppActor commits.
    await host.pipeline.scroll(nodeID: scrollerID, delta: SIMD2(0, 25))
    _ = try await host.renderFrame(at: 6.0 / 120.0)
    #expect(host.session.commitCount == 1)
    let pickB = await host.pick(at: SIMD2(80, 15))
    #expect(pickB.key == "header-b")
    #expect(abs((pickB.rect?.y ?? -999) - 0.0) < 0.5)
    let pxB = await host.pipeline.framebuffer().pixel(x: 80, y: 15)
    #expect(pxB.b > 220 && pxB.r < 30)
  }

  @Test("List selection and full keyboard + pointer navigation update multi & single bindings")
  @AppActor
  func listSelectionAndKeyboardNavigation() async throws {
    let items = (0..<24).map { ListItem(id: "item-\($0)", title: "Item \($0)") }
    let ctrl = ListController(count: items.count, estimatedRowHeight: 32.0, viewportExtent: 160.0)
    let model = SelectionListModel()
    let host = await SerenaAppHost.start(
      root: SelectableListView(items: items, controller: ctrl, model: model),
      width: 280,
      height: 160
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "selectable-list"))

    func sendKey(_ code: KeyCode, _ mods: KeyModifiers = [], _ t: Double) async throws {
      try await host.dispatch(.key(KeyEvent(code: code, modifiers: mods, timestamp: t)), at: t)
    }
    func click(_ pt: SIMD2<Float>, _ mods: KeyModifiers = [], _ t: Double) async throws {
      let ev = PointerEvent(
        position: pt,
        button: .primary,
        phase: .down,
        modifiers: mods,
        timestamp: t
      )
      try await host.dispatch(.pointer(ev), at: t)
    }

    try await sendKey(.arrowDown, [], 0.05)
    #expect(model.selected == ["item-0"])
    try await sendKey(.arrowDown, [], 0.10)
    #expect(model.selected == ["item-1"])
    try await sendKey(.arrowDown, .shift, 0.15)
    try await sendKey(.arrowDown, .shift, 0.20)
    #expect(model.selected == ["item-1", "item-2", "item-3"])
    try await sendKey(.arrowUp, [], 0.25)
    #expect(model.selected == ["item-2"])
    try await sendKey(.pageDown, [], 0.30)
    #expect(model.selected == ["item-7"])
    try await sendKey(.home, [], 0.35)
    #expect(model.selected == ["item-0"])
    try await sendKey(.end, [], 0.40)
    #expect(model.selected == ["item-23"])
    try await sendKey(.a, .meta, 0.45)
    #expect(model.selected.count == items.count)
    try await sendKey(.enter, [], 0.50)
    #expect(model.activated == ["item-23"])

    // Pointer click + Shift+click + Cmd+click on materialized rows.
    ctrl.scrollTo(rowIndex: 0, anchor: .top)
    _ = try await host.commitAndRender(at: 0.55)
    let row1Rect = try #require(host.layoutRect(forKey: "cell-item-1"))
    let row3Rect = try #require(host.layoutRect(forKey: "cell-item-3"))
    let pt1 = SIMD2(row1Rect.x + 10, row1Rect.y + 10)
    let pt3 = SIMD2(row3Rect.x + 10, row3Rect.y + 10)
    try await click(pt1, [], 0.60)
    #expect(model.selected == ["item-1"])
    try await click(pt3, .shift, 0.65)
    #expect(model.selected == ["item-1", "item-2", "item-3"])
    try await click(pt1, .meta, 0.70)
    #expect(model.selected == ["item-2", "item-3"])

    // Single-selection Binding<ID?> smoke check.
    let singleHost = await SerenaAppHost.start(
      root: SingleSelectListView(items: items, model: model),
      width: 260,
      height: 160
    )
    _ = try await singleHost.commitAndRender(at: 0.0)
    #expect(await singleHost.invokeSemanticAction(.focus, on: "single-list"))
    try await singleHost.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
    try await singleHost.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.2)), at: 0.2)
    #expect(model.singleSelected == "item-1")
  }
}

extension SerenaUIPhase11ListScrollTests {
  @Test("ScrollView: position, indicators, paging snap, clipFade, and geometry dedup")
  @AppActor
  func scrollView2PositionIndicatorsSnapAndGeometry() async throws {
    let position = ScrollPosition()
    let model = IndicatorToggleModel()
    var recordedOffsets: [(Float, Float)] = []

    let host = await SerenaAppHost.start(
      root: ScrollViewTestView(
        position: position,
        model: model,
        onOffsetYChange: { old, new in recordedOffsets.append((old, new)) }
      ),
      width: 240,
      height: 200
    )

    _ = try await host.commitAndRender(at: 0.0)
    await host.syncScrollState()

    // Indicators visible + clipFade set + initial geometry observed exactly once.
    let descVisible = host.lowerDescriptor()
    #expect(hasScrollIndicator(descVisible))
    let sv2Desc = try #require(findDescriptor(descVisible, key: "sv2"))
    #expect(sv2Desc.visual.clipFade == SIMD4(8, 0, 8, 0))
    #expect(recordedOffsets.count == 1)
    #expect(recordedOffsets[0].0 == 0 && recordedOffsets[0].1 == 0)

    // Repeated sync at unchanged offset deduplicates cleanly.
    await host.syncScrollState()
    #expect(recordedOffsets.count == 1)

    // Programmatic scrollTo(y: 120) bumps commandRevision & updates live ScrollGeometry.
    let revBefore = position.commandRevision
    position.scrollTo(y: 120)
    #expect(position.commandRevision == revBefore + 1)
    await host.syncScrollState()
    let geom120 = try #require(await host.scrollGeometry(forKey: "sv2"))
    #expect(abs(geom120.contentOffset.y - 120) < 0.5)
    #expect(recordedOffsets.count == 2)
    #expect(abs(recordedOffsets[1].0 - 0) < 0.5 && abs(recordedOffsets[1].1 - 120) < 0.5)

    // Programmatic scrollTo(edge: .bottom) & .top.
    position.scrollTo(edge: .bottom)
    await host.syncScrollState()
    let geomBottom = try #require(await host.scrollGeometry(forKey: "sv2"))
    #expect(abs(geomBottom.contentOffset.y - 600) < 1.0)

    position.scrollTo(edge: .top)
    await host.syncScrollState()
    let geomTop = try #require(await host.scrollGeometry(forKey: "sv2"))
    #expect(abs(geomTop.contentOffset.y - 0) < 0.5)

    // .scrollTargetBehavior(.paging(pageExtent: 200)) snaps smoothly to page multiple.
    let proj = SIMD2<Double>(0, 260)
    let vel = SIMD2<Double>(0, 200)
    let snapped = try #require(
      await host.applyScrollSnap(forKey: "sv2", projectedOffset: proj, velocity: vel)
    )
    #expect(abs(snapped.y - 200) < 0.5)
    for step in 1...60 {
      _ = try await host.renderFrame(at: 0.1 + Double(step) / 60.0)
    }
    let geomSnapped = try #require(await host.scrollGeometry(forKey: "sv2"))
    #expect(abs(geomSnapped.contentOffset.y - 200) < 1.0)

    // .scrollIndicators(.hidden) removes indicator; .automatic hides when content <= viewport.
    model.visibility = .hidden
    _ = await host.commit(at: 2.0)
    #expect(hasScrollIndicator(host.lowerDescriptor()) == false)

    model.visibility = .automatic
    model.tallContent = false
    _ = await host.commit(at: 2.1)
    #expect(hasScrollIndicator(host.lowerDescriptor()) == false)

    model.tallContent = true
    _ = await host.commit(at: 2.2)
    #expect(hasScrollIndicator(host.lowerDescriptor()) == true)
  }

  @Test("LazyVStack & LazyHStack realize O(1) nodes on 10,000 items & render Metal GPU PNG")
  @AppActor
  func lazyVStackAndHStackO1AndMetalGPU() async throws {
    let items = (0..<10_000).map { ListItem(id: "i-\($0)", title: "Item \($0)") }

    // 1. LazyVStack (10,000 items)
    let vCtrl = ListController(count: items.count, estimatedRowHeight: 36.0, viewportExtent: 240.0)
    let vHost = await SerenaAppHost.start(
      root: LazyVStack(items, controller: vCtrl, estimatedItemHeight: 36.0) { item in
        Box().background(Color(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)).id("v-\(item.id)")
      }
      .frame(width: 240, height: 240),
      width: 240,
      height: 240,
      preferNativeWebGPU: true
    )
    _ = try await vHost.commitAndRender(at: 0.0)
    #expect(countDescriptorNodes(vHost.lowerDescriptor()) <= 35)
    vCtrl.scrollTo(rowIndex: 5_000, anchor: .top)
    _ = try await vHost.commitAndRender(at: 0.016)
    #expect(countDescriptorNodes(vHost.lowerDescriptor()) <= 35)
    #expect(vHost.nodeID(forKey: "v-i-5000") != nil)
    let vPNG = try await vHost.capturePNG()
    #expect(vPNG.prefix(4).elementsEqual([0x89, 0x50, 0x4E, 0x47]))
    let decodedV = try PNGCodec.decode(vPNG)
    #expect(decodedV.width == 240 && decodedV.height == 240)

    // 2. LazyHStack (10,000 items)
    let hCtrl = ListController(count: items.count, estimatedRowHeight: 60.0, viewportExtent: 240.0)
    let hHost = await SerenaAppHost.start(
      root: LazyHStack(items, controller: hCtrl, estimatedItemWidth: 60.0) { item in
        Box().background(Color(red: 0.9, green: 0.4, blue: 0.2, alpha: 1)).id("h-\(item.id)")
      }
      .frame(width: 240, height: 80),
      width: 240,
      height: 80,
      preferNativeWebGPU: true
    )
    _ = try await hHost.commitAndRender(at: 0.0)
    #expect(countDescriptorNodes(hHost.lowerDescriptor()) <= 35)
    hCtrl.scrollTo(rowIndex: 5_000, anchor: .leading)
    _ = try await hHost.commitAndRender(at: 0.016)
    #expect(hHost.nodeID(forKey: "h-i-5000") != nil)
    let hPNG = try await hHost.capturePNG()
    #expect(hPNG.prefix(4).elementsEqual([0x89, 0x50, 0x4E, 0x47]))
  }

  @Test("LazyVGrid realizes O(1) nodes on 10,000 items & renders valid Metal GPU PNG")
  @AppActor
  func lazyVGridO1AndMetalGPU() async throws {
    let items = (0..<10_000).map { ListItem(id: "i-\($0)", title: "Item \($0)") }
    let gCtrl = ListController(
      count: 2_500,
      estimatedRowHeight: 60.0,
      spacing: 8.0,
      viewportExtent: 240.0,
      overscan: 2
    )
    let gHost = await SerenaAppHost.start(
      root: LazyVGrid(
        columns: [.flexible(), .flexible(), .flexible(), .flexible()],
        items,
        controller: gCtrl,
        estimatedRowHeight: 60.0,
        spacing: 8
      ) { item in
        Box().background(Color(red: 0, green: 0.85, blue: 0.1, alpha: 1)).id("g-\(item.id)")
      }
      .frame(width: 320, height: 240),
      width: 320,
      height: 240,
      preferNativeWebGPU: true
    )
    _ = try await gHost.commitAndRender(at: 0.0)
    #expect(countDescriptorNodes(gHost.lowerDescriptor()) <= 60)
    let gPNG = try await gHost.capturePNG()
    #expect(gPNG.prefix(4).elementsEqual([0x89, 0x50, 0x4E, 0x47]))
    let decodedG = try PNGCodec.decode(gPNG)
    #expect(decodedG.width == 320 && decodedG.height == 240)
    let samplePx = decodedG.pixel(x: 20, y: 20)
    #expect(samplePx.g > 200 && samplePx.r < 30)
  }
}
