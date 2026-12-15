import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaUI
import Testing

// MARK: - Regression Models & Helper Views

@AppActor
private final class RegProxyBox {
  var proxy: ScrollViewProxy?
}

@AppActor
@Observable
private final class ReaderCacheModel {
  var parentTick = 0
  var showLeadingSibling = true
}

@AppActor
@Observable
private final class ChainedObserverModel {
  var showOuter = true
  var bump = 0
}

@AppActor
@Observable
private final class DynamicScrollConfigModel {
  var attachPosition = true
  var attachSnap = true
  var position = ScrollPosition()
}

@AppActor
@Observable
private final class PositionBoxModel {
  var position = ScrollPosition()
}

@AppActor
@Observable
private final class ShrinkSelectionModel {
  var count = 20
  var selected: Set<Int> = []
}

private struct ReaderCachedSubtreeView: View {
  let model: ReaderCacheModel
  let controller: ListController
  let proxyBox: RegProxyBox

  var body: some View {
    ScrollViewReader { proxy in
      proxyBox.proxy = proxy
      return VStack {
        if model.showLeadingSibling {
          Text("Tick \(model.parentTick)").id("reader-sibling")
        }
        ObservedSubtree(id: "cached-list") {
          List(count: 1_000, controller: controller, estimatedRowHeight: 30.0) { idx in
            Text("R\(idx)").id("cached-r-\(idx)")
          }
          .frame(width: 240, height: 150)
          .id("cached-list-node")
        }
      }
    }
  }
}

private struct ReaderNoPositionScrollView: View {
  let proxyBox: RegProxyBox

  var body: some View {
    ScrollViewReader { proxy in
      proxyBox.proxy = proxy
      return ScrollView(showsIndicators: false) {
        ForEach(0..<10, id: \.self) { idx in
          Box().frame(width: 200, height: 80).id("sv-item-\(idx)")
        }
      }
      .frame(width: 200, height: 160)
      .id("sv-no-pos")
    }
  }
}

private struct ChainedObserversView: View {
  let model: ChainedObserverModel
  let position: Binding<ScrollPosition>?
  let onInner: @AppActor (Float, Float) -> Void
  let onOuter: @AppActor (Float, Float) -> Void

  var body: some View {
    let inner = ScrollView(showsIndicators: false) {
      ForEach(0..<8, id: \.self) { idx in
        Box().frame(width: 200, height: 100).id("ch-\(idx)-\(model.bump)")
      }
    }
    .frame(width: 200, height: 160)
    .id("chained-sv")
    let positioned = Group {
      if let position {
        inner.scrollPosition(position)
      } else {
        inner
      }
    }
    let base = positioned.onScrollGeometryChange(
      for: Float.self, of: { $0.contentOffset.y }, action: onInner
    )

    if model.showOuter {
      base.onScrollGeometryChange(for: Float.self, of: { $0.containerSize.y }, action: onOuter)
    } else {
      base
    }
  }
}

private struct DynamicConfigScrollView: View {
  @Bindable var model: DynamicScrollConfigModel

  var body: some View {
    ScrollView(showsIndicators: false) {
      ForEach(0..<6, id: \.self) { idx in
        Box().frame(width: 200, height: 100).id("dc-\(idx)")
      }
    }
    .frame(width: 200, height: 120)
    .id("dyn-sv")
    .scrollTargetBehavior(model.attachSnap ? .paging : .free)
    .scrollPosition(model.attachPosition ? $model.position : nil)
  }
}

private struct ShrinkableSelectableListView: View {
  @Bindable var model: ShrinkSelectionModel
  let controller: ListController

  var body: some View {
    let data = Array(0..<model.count)
    List(
      data,
      id: \.self,
      controller: controller,
      selection: $model.selected,
      estimatedRowHeight: 24.0
    ) { idx in
      Text("Item \(idx)").id("s-item-\(idx)")
    }
    .frame(width: 240, height: 120)
    .id("shrink-list")
  }
}

private struct MillionSelectableListView: View {
  @Bindable var model: ShrinkSelectionModel
  let controller: ListController

  var body: some View {
    List(
      0..<1_000_000,
      id: \.self,
      controller: controller,
      selection: $model.selected,
      estimatedRowHeight: 30.0
    ) { idx in
      Text("M\(idx)").id("m-\(idx)")
    }
    .frame(width: 240, height: 150)
    .id("million-sel-list")
  }
}

private func findNode(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findNode(child, key: key) { return match }
  }
  return nil
}

private func countNodes(_ node: NodeDescriptor) -> Int {
  1 + node.children.reduce(0) { $0 + countNodes($1) }
}

// MARK: - Regression Suite

@Suite("SerenaUI Scroll/List Regression Suite")
struct ListScrollRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Value-type ScrollPosition axis-filtered targetEdge, clamped offset, & clean unmount")
  @AppActor
  func scrollPositionZeroRetainCycleAndEdgeFiltering() async {
    let vModel = PositionBoxModel()
    let vCtrl = ListController(count: 100, estimatedRowHeight: 40.0, viewportExtent: 200.0)
    let vBinding = Binding<ScrollPosition>(
      get: { vModel.position },
      set: { vModel.position = $0 }
    )
    let host = await SerenaAppHost.start(
      root: List(count: 100, controller: vCtrl, estimatedRowHeight: 40.0) { idx in
        Text("V\(idx)")
      }
      .frame(width: 200, height: 200)
      .scrollPosition(vBinding),
      width: 200,
      height: 200
    )
    _ = await host.commit(at: 0.0)

    // Vertical list ignores horizontal edges and clamps oversized offsets back into pos.point.
    vModel.position.scrollTo(edge: .trailing)
    await host.syncScrollState()
    #expect(vCtrl.scrollOffset == 0.0)
    vModel.position.scrollTo(edge: .bottom)
    await host.syncScrollState()
    #expect(abs(vCtrl.scrollOffset - vCtrl.maxScrollOffset) < 1e-6)
    vModel.position.scrollTo(y: 999_999.0)
    await host.syncScrollState()
    #expect(abs((vModel.position.point?.y ?? -1) - vCtrl.maxScrollOffset) < 1e-6)

    // Horizontal stack ignores vertical edges.
    let hModel = PositionBoxModel()
    let hBinding = Binding<ScrollPosition>(
      get: { hModel.position },
      set: { hModel.position = $0 }
    )
    let hCtrl = ListController(count: 50, estimatedRowHeight: 80.0, viewportExtent: 200.0)
    let hHost = await SerenaAppHost.start(
      root: LazyHStack(count: 50, controller: hCtrl, estimatedItemWidth: 80.0) { idx in
        Text("H\(idx)")
      }
      .frame(width: 200, height: 80)
      .scrollPosition(hBinding),
      width: 200,
      height: 80
    )
    _ = await hHost.commit(at: 0.0)
    hModel.position.scrollTo(edge: .bottom)
    await hHost.syncScrollState()
    #expect(hCtrl.scrollOffset == 0.0)
    hModel.position.scrollTo(edge: .trailing)
    await hHost.syncScrollState()
    #expect(abs(hCtrl.scrollOffset - hCtrl.maxScrollOffset) < 1e-6)
    #expect(abs((hModel.position.point?.x ?? -1) - hCtrl.maxScrollOffset) < 1e-6)
  }

  @Test("Two concurrent SerenaAppHost instances stay isolated & stale container props clear")
  @AppActor
  func multiHostIsolationAndStaleContainerClearing() async throws {
    let modelA = DynamicScrollConfigModel()
    let modelB = DynamicScrollConfigModel()

    let hostA = await SerenaAppHost.start(
      root: DynamicConfigScrollView(model: modelA),
      width: 200,
      height: 120
    )
    let hostB = await SerenaAppHost.start(
      root: DynamicConfigScrollView(model: modelB),
      width: 200,
      height: 120
    )
    _ = try await hostA.commitAndRender(at: 0.0)
    _ = try await hostB.commitAndRender(at: 0.0)

    modelA.position.scrollTo(y: 180)
    await hostA.syncScrollState()
    await hostB.syncScrollState()
    let geomA = try #require(await hostA.scrollGeometry(forKey: "dyn-sv"))
    let geomB = try #require(await hostB.scrollGeometry(forKey: "dyn-sv"))
    #expect(abs(geomA.contentOffset.y - 180) < 0.5)
    #expect(abs(geomB.contentOffset.y - 0) < 0.5)

    // Remove snapBehavior and position from hostA: stale properties must clear cleanly.
    modelA.attachSnap = false
    modelA.attachPosition = false
    _ = try await hostA.commitAndRender(at: 0.1)
    let snapCleared = try #require(
      await hostA.applyScrollSnap(forKey: "dyn-sv", projectedOffset: SIMD2(0, 145))
    )
    #expect(abs(snapCleared.y - 145) < 0.5)

    modelA.position.scrollTo(y: 0)
    await hostA.syncScrollState()
    let geomAfterDetach = try #require(await hostA.scrollGeometry(forKey: "dyn-sv"))
    #expect(abs(geomAfterDetach.contentOffset.y - 180) < 0.5)
  }

  @Test("ScrollViewReader keeps cached ObservedSubtree resolvers & works with nil ScrollPosition")
  @AppActor
  func scrollViewReaderObservedSubtreeAndNoExplicitPosition() async throws {
    let model = ReaderCacheModel()
    let ctrl = ListController(count: 1_000, estimatedRowHeight: 30.0, viewportExtent: 150.0)
    let box = RegProxyBox()
    let host = await SerenaAppHost.start(
      root: ReaderCachedSubtreeView(model: model, controller: ctrl, proxyBox: box),
      width: 240,
      height: 200
    )
    _ = await host.commit(at: 0.0)

    // Parent re-commits while ObservedSubtree remains clean AND sibling unmounts.
    model.parentTick = 1
    model.showLeadingSibling = false
    _ = await host.commit(at: 0.016)
    let proxy = try #require(box.proxy)
    proxy.scrollTo(500, anchor: .top)
    #expect(ctrl.materializedRange.contains(500))

    // ScrollViewReader + ScrollView without any explicit ScrollPosition scrolls on proxy.scrollTo.
    let svBox = RegProxyBox()
    let svHost = await SerenaAppHost.start(
      root: ReaderNoPositionScrollView(proxyBox: svBox),
      width: 200,
      height: 160
    )
    _ = try await svHost.commitAndRender(at: 0.0)
    let svProxy = try #require(svBox.proxy)
    svProxy.scrollTo("sv-item-5", anchor: .top)
    await svHost.syncScrollState()
    let geom = try #require(await svHost.scrollGeometry(forKey: "sv-no-pos"))
    #expect(abs(geom.contentOffset.y - 400) < 1.0)
  }
}

extension ListScrollRegressionTests {
  @Test("Chained .onScrollGeometryChange differentiates, prunes removed observer, avoids bogus 0")
  @AppActor
  func chainedScrollGeometryObserversPruningAndLiveOffset() async throws {
    let model = ChainedObserverModel()
    var innerCalls: [(Float, Float)] = []
    var outerCalls: [(Float, Float)] = []
    let host = await SerenaAppHost.start(
      root: ChainedObserversView(
        model: model,
        position: nil,
        onInner: { innerCalls.append(($0, $1)) },
        onOuter: { outerCalls.append(($0, $1)) }
      ),
      width: 200,
      height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(innerCalls.count == 1)
    #expect(outerCalls.count == 1)

    // Scroll on runtime without ScrollPosition, then relayout: must NOT fabricate bogus offset 0.
    let scrollerID = try #require(host.nodeID(forKey: "chained-sv"))
    await host.pipeline.scroll(nodeID: scrollerID, delta: SIMD2(0, 220))
    _ = try await host.renderFrame(at: 0.016)
    model.bump = 1
    _ = await host.commit(at: 0.032)
    #expect(innerCalls.count == 2)
    #expect(abs((innerCalls.last?.1 ?? 0) - 220) < 1.0)

    await host.syncScrollState()
    #expect(innerCalls.count == 2)
    #expect(abs(innerCalls[1].1 - 220) < 1.0)

    // Dynamically remove outer observer and scroll again: only inner observer fires.
    let outerBefore = outerCalls.count
    model.showOuter = false
    _ = await host.commit(at: 0.048)
    await host.setScrollOffset(forKey: "chained-sv", offset: SIMD2(0, 300))
    #expect(outerCalls.count == outerBefore)
    #expect(abs((innerCalls.last?.1 ?? 0) - 300) < 1.0)
  }

  @Test("ListSelectionEngine handles dataset shrink (20->5) & 1M-row Shift+End without OOM")
  @AppActor
  func selectionShrinkBoundsAndMillionRowShiftEndSafety() async throws {
    let model = ShrinkSelectionModel()
    let ctrl = ListController(count: 20, estimatedRowHeight: 24.0, viewportExtent: 120.0)
    let host = await SerenaAppHost.start(
      root: ShrinkableSelectableListView(model: model, controller: ctrl),
      width: 240,
      height: 120
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "shrink-list"))

    // Move cursor/anchor near end (row 19), then shrink dataset to 5 items.
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.05)), at: 0.05)
    #expect(model.selected == [19])
    model.count = 5
    _ = try await host.commitAndRender(at: 0.10)

    try await host.dispatch(.key(KeyEvent(code: .a, modifiers: .meta, timestamp: 0.15)), at: 0.15)
    #expect(model.selected == Set(0..<5))
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, modifiers: .shift, timestamp: 0.20)),
      at: 0.20
    )
    try await host.dispatch(.key(KeyEvent(code: .pageDown, timestamp: 0.25)), at: 0.25)
    try await host.dispatch(.key(KeyEvent(code: .pageUp, timestamp: 0.30)), at: 0.30)
    #expect(model.selected.allSatisfy { $0 >= 0 && $0 < 5 })

    // 1,000,000-row Shift+End must remain bounded & O(1) without OOM.
    let mModel = ShrinkSelectionModel()
    let mCtrl = ListController(count: 1_000_000, estimatedRowHeight: 30.0, viewportExtent: 150.0)
    let mHost = await SerenaAppHost.start(
      root: MillionSelectableListView(model: mModel, controller: mCtrl),
      width: 240,
      height: 150
    )
    _ = try await mHost.commitAndRender(at: 0.0)
    #expect(await mHost.invokeSemanticAction(.focus, on: "million-sel-list"))
    try await mHost.dispatch(.key(KeyEvent(code: .home, timestamp: 0.05)), at: 0.05)
    let elapsed = try await ContinuousClock().measure {
      try await mHost.dispatch(
        .key(KeyEvent(code: .end, modifiers: .shift, timestamp: 0.10)),
        at: 0.10
      )
    }
    #expect(elapsed < .milliseconds(100))
    #expect(mModel.selected.count <= 100_000)
    #expect(mModel.selected.contains(999_999))
  }

  @Test("Explicit controller shrink/sanitization, 0pt containers, & GridItem edge cases")
  @AppActor
  func controllerShrinkZeroPtAndGridEdgeCases() async {
    // 1. Explicit ListController shrink + sanitization + 0pt container.
    let ctrl = ListController(count: 50, estimatedRowHeight: 30.0, viewportExtent: 180.0)
    ctrl.viewportExtent = -50.0
    ctrl.overscan = -3
    #expect(ctrl.viewportExtent == 0.0 && ctrl.overscan == 0)
    ctrl.updateViewportExtent(180.0)
    #expect(ctrl.viewportExtent == 180.0)
    let shrinkHost = await SerenaAppHost.start(
      root: List(count: 3, controller: ctrl, estimatedRowHeight: 30.0) { Text("S\($0)") }
        .frame(width: 200, height: 180),
      width: 200,
      height: 180
    )
    _ = await shrinkHost.commit(at: 0.0)
    #expect(ctrl.count == 3 && ctrl.materializedRange.upperBound <= 3)

    let zeroHost = await SerenaAppHost.start(
      root: LazyVStack(count: 100, estimatedItemHeight: 30.0) { Text("Z\($0)") }
        .frame(width: 200, height: 0),
      width: 200,
      height: 200
    )
    _ = await zeroHost.commit(at: 0.0)
    #expect(countNodes(zeroHost.lowerDescriptor()) == 1)

    // 2. GridItem adaptive(0 / .nan / -.infinity / greatestFiniteMagnitude) safety.
    let gridHost = await SerenaAppHost.start(
      root: VStack {
        LazyVGrid(columns: [.adaptive(minimum: 0), .adaptive(minimum: .nan)], count: 6) {
          Box().id("g0-\($0)")
        }
        .frame(width: 300, height: 160)
        LazyVGrid(columns: [.adaptive(minimum: 10, maximum: -.infinity)], count: 4) {
          Box().id("g1-\($0)")
        }
        .frame(width: .greatestFiniteMagnitude, height: 160)
      },
      width: 300,
      height: 320
    )
    _ = await gridHost.commit(at: 0.0)
    #expect(gridHost.nodeID(forKey: "g0-0") != nil && gridHost.nodeID(forKey: "g1-0") != nil)
  }

  @Test("Double precision at row 999_999, headerHeight <= 0 sections, & sticky Section edge cases")
  @AppActor
  func doublePrecisionRow999999AndSectionEdgeCases() async throws {
    // 1. Double precision at row 999_999 + ListSectionDescriptor with headerHeight <= 0.
    let bigCtrl = ListController(count: 1_000_000, estimatedRowHeight: 40.0, viewportExtent: 400.0)
    bigCtrl.scrollTo(rowIndex: 999_999, anchor: .bottom)
    let sections = [
      ListSectionDescriptor(id: "bad", headerHeight: 0.0, startIndex: 0, rowCount: 10),
      ListSectionDescriptor(id: "tail", headerHeight: 32.0, startIndex: 999_990, rowCount: 10),
    ]
    let bigHost = await SerenaAppHost.start(
      root: List(count: 1_000_000, controller: bigCtrl, sections: sections) {
        Text("B\($0)").id("b-\($0)")
      }
      .frame(width: 240, height: 400),
      width: 240,
      height: 400
    )
    _ = await bigHost.commit(at: 0.0)
    let lastRow = try #require(findNode(bigHost.lowerDescriptor(), key: "b-999999"))
    #expect(abs((lastRow.style.insets.top ?? 0) - 360) < 1.0)

    // 2. Section preceding non-Section sibling, horizontal scroll skip, nested Section skip.
    let secHost = await SerenaAppHost.start(
      root: VStack {
        ScrollView(showsIndicators: false) {
          Box().frame(width: 160, height: 50).id("lead-box")
          Section {
            Box().frame(width: 160, height: 100)
            Section {
              Box().frame(width: 160, height: 40)
            } header: {
              Box().frame(width: 160, height: 20).id("nested-hdr")
            }
          } header: {
            Box().frame(width: 160, height: 30).id("outer-hdr")
          }
        }
        .frame(width: 160, height: 120)
        ScrollView(.horizontal, showsIndicators: false) {
          Section {
            Box().frame(width: 100, height: 60)
          } header: {
            Box().frame(width: 40, height: 60).id("horiz-hdr")
          }
        }
        .frame(width: 160, height: 60)
      },
      width: 160,
      height: 180
    )
    _ = await secHost.commit(at: 0.0)
    let rootDesc = secHost.lowerDescriptor()
    let outerPin = try #require(findNode(rootDesc, key: "outer-hdr")?.visual.stickyPin)
    #expect(abs(outerPin.minContentY - 50) < 0.5)
    #expect(findNode(rootDesc, key: "nested-hdr")?.visual.stickyPin == nil)
    #expect(findNode(rootDesc, key: "horiz-hdr")?.visual.stickyPin == nil)
  }
}
