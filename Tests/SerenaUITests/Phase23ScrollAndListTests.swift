import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

// MARK: - Fixtures

@AppActor
@Observable
private final class ScrollPosBindingModel {
  var position = ScrollPosition()
  var bodyEvaluations = 0
}

private struct BoundScrollView: View {
  @Bindable var model: ScrollPosBindingModel
  let behavior: ScrollTargetBehavior
  let edgeStyle: ScrollEdgeEffectStyle
  let edgeSet: Edge.Set
  let axisLock: Axis.Set?

  var body: some View {
    let _ = { model.bodyEvaluations += 1 }()
    let base = ScrollView(.vertical, showsIndicators: false) {
      ForEach(0..<10, id: \.self) { idx in
        Box()
          .frame(width: 240, height: 100)
          .background(
            idx.isMultiple(of: 2)
              ? Color(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
              : Color(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)
          )
          .id("row-\(idx)")
      }
    }
    .frame(width: 240, height: 200)
    .id("bound-sv")
    .scrollTargetBehavior(behavior)
    .scrollEdgeEffectStyle(edgeStyle, for: edgeSet)
    .scrollPosition($model.position)

    if let axisLock {
      base.scrollGestureAxisLock(axisLock)
    } else {
      base
    }
  }
}

@AppActor
@Observable
private final class DeclarativeListModel {
  var selected: String? = "alpha"
  var items = ["Gamma", "Delta"]
}

private struct DeclarativeListView: View {
  @Bindable var model: DeclarativeListModel

  var body: some View {
    List(selection: $model.selected) {
      Section("Group A") {
        Text("Alpha").tag("alpha").id("row-alpha")
        Text("Beta").tag("beta").id("row-beta")
      }
      ForEach(model.items, id: \.self) { item in
        Text(item).id("row-\(item.lowercased())")
      }
    }
    .frame(width: 260, height: 220)
    .id("decl-list")
  }
}

private struct GridSampleItem: Identifiable, Hashable, Sendable {
  let id: String
  let label: String
}

private func findDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findDescriptor(child, key: key) { return match }
  }
  return nil
}

private func countDescriptors(_ node: NodeDescriptor) -> Int {
  1 + node.children.reduce(0) { $0 + countDescriptors($1) }
}

// MARK: - Wave 23B Suite

@Suite("SerenaUI Phase 23 Wave 23B ScrollView, Value ScrollPosition, & Declarative List/Grids")
struct Phase23ScrollAndListTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Value-type ScrollPosition equality, hashing, viewID unboxing, & scrollTo mutations")
  func valueTypeScrollPositionSemantics() {
    let empty = ScrollPosition()
    #expect(empty == ScrollPosition(idType: String.self, edge: nil))
    #expect(empty.id == nil && empty.point == nil && empty.edge == nil)
    #expect(!empty.isPositionedByUser)

    var p1 = ScrollPosition(x: 12, y: 48)
    let p2 = ScrollPosition(point: SIMD2(12, 48))
    #expect(p1 == p2)
    #expect(Set([p1, p2]).count == 1)

    p1.scrollTo(id: "item-42", anchor: .center)
    #expect(p1.viewID(type: String.self) == "item-42")
    #expect(p1.viewID(type: Int.self) == nil)
    #expect(p1.anchor == .center)
    #expect(p1.point == nil && p1.edge == nil && !p1.isPositionedByUser)

    p1.scrollTo(x: 20, y: 90)
    #expect(p1.point == SIMD2(20, 90))
    #expect(p1.id == nil && p1.edge == nil)

    p1.scrollTo(x: 35)
    #expect(p1.point == SIMD2(35, 90))
    p1.scrollTo(y: 120)
    #expect(p1.point == SIMD2(35, 120))

    p1.scrollTo(edge: .bottom)
    #expect(p1.edge == .bottom && p1.point == nil && p1.id == nil)
    #expect(ScrollPosition(edge: .bottom) == p1 || p1.anchor == .center)
  }

  @Test("Bidirectional .scrollPosition writeback, repeated scrollTo(.top), & zero commit loops")
  @AppActor
  func bidirectionalScrollPositionAndRepeatedEdgeJump() async throws {
    let model = ScrollPosBindingModel()
    let host = await SerenaAppHost.start(
      root: BoundScrollView(
        model: model,
        behavior: .free,
        edgeStyle: .automatic,
        edgeSet: .all,
        axisLock: nil
      ),
      width: 240,
      height: 200
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(!model.position.isPositionedByUser)
    #expect(!host.needsCommit)

    // Programmatic jump to id "row-4" (y = 400).
    model.position.scrollTo(id: "row-4", anchor: .top)
    _ = try await host.commitAndRender(at: 0.05)
    let gId = try #require(await host.scrollGeometry(forKey: "bound-sv"))
    #expect(abs(gId.contentOffset.y - 400) < 1.0)
    #expect(!model.position.isPositionedByUser)

    // Programmatic scrollTo(edge: .top) jumps to 0.
    model.position.scrollTo(edge: .top)
    _ = try await host.commitAndRender(at: 0.10)
    let gTop1 = try #require(await host.scrollGeometry(forKey: "bound-sv"))
    #expect(abs(gTop1.contentOffset.y) < 0.5)
    #expect(model.position.edge == .top)

    // User scrolls down via discrete wheel/pointer -> writes back isPositionedByUser == true.
    let pt = SIMD2<Float>(120, 100)
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 180), phase: .began, isPrecise: true)),
      at: 0.20
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: SIMD2(0, 180), phase: .changed, isPrecise: true)),
      at: 0.21
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: pt, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.22
    )
    #expect(model.position.isPositionedByUser)
    #expect((model.position.point?.y ?? 0) > 100)

    // Let inertial momentum settle, commit once, then verify ZERO infinite commit loop.
    var settleTime = 0.25
    for _ in 1...180 {
      settleTime += 1.0 / 60.0
      _ = try await host.presentCurrentFrame(at: settleTime)
      if !(await host.hasActiveAnimations) && !host.needsCommit { break }
    }
    if host.needsCommit {
      settleTime += 1.0 / 60.0
      _ = try await host.commitAndRender(at: settleTime)
    }
    let evalsAfterCommit = model.bodyEvaluations
    #expect(!host.needsCommit)
    for frame in 1...10 {
      _ = try await host.presentCurrentFrame(at: settleTime + Double(frame) / 60.0)
    }
    #expect(model.bodyEvaluations == evalsAfterCommit)
    #expect(!host.needsCommit)

    // Repeating scrollTo(edge: .top) after user scroll jumps cleanly back to 0!
    model.position.scrollTo(edge: .top)
    _ = try await host.commitAndRender(at: settleTime + 0.5)
    let gTop2 = try #require(await host.scrollGeometry(forKey: "bound-sv"))
    #expect(abs(gTop2.contentOffset.y) < 0.5)
    #expect(!model.position.isPositionedByUser)
  }

  @Test("ScrollView(.horizontal), scrollEdgeEffectStyle -> clipFade, paging snap, & axis lock")
  @AppActor
  func scrollViewHorizontalEdgeEffectsPagingAndAxisLock() async throws {
    // 1. Horizontal ScrollView + soft horizontal edge effect + horizontal gesture axis lock.
    let hHost = await SerenaAppHost.start(
      root: ScrollView(.horizontal, showsIndicators: false) {
        ForEach(0..<6, id: \.self) { idx in
          Box().frame(width: 120, height: 80).id("hcell-\(idx)")
        }
      }
      .frame(width: 240, height: 80)
      .id("horiz-sv")
      .scrollEdgeEffectStyle(.soft, for: .horizontal)
      .scrollGestureAxisLock(.horizontal),
      width: 240,
      height: 80
    )
    _ = try await hHost.commitAndRender(at: 0.0)
    let hDesc = try #require(findDescriptor(hHost.lowerDescriptor(), key: "horiz-sv"))
    #expect(hDesc.scrollAxisLock == .horizontal)
    #expect(hDesc.visual.clipFade == SIMD4(0, 16, 0, 16))

    let hID = try #require(hHost.nodeID(forKey: "horiz-sv"))
    await hHost.pipeline.scroll(nodeID: hID, delta: SIMD2(120, 50))
    let hGeom = try #require(await hHost.scrollGeometry(forKey: "horiz-sv"))
    #expect(abs(hGeom.contentOffset.x - 120) < 1.0)
    #expect(abs(hGeom.contentOffset.y) < 0.5)

    // 2. Vertical soft edge effect vs .none/.hard + automatic paging snap on scroll end.
    let model = ScrollPosBindingModel()
    let pHost = await SerenaAppHost.start(
      root: BoundScrollView(
        model: model,
        behavior: .paging,
        edgeStyle: .soft,
        edgeSet: .vertical,
        axisLock: .vertical
      ),
      width: 240,
      height: 200
    )
    _ = try await pHost.commitAndRender(at: 0.0)
    let pDesc = try #require(findDescriptor(pHost.lowerDescriptor(), key: "bound-sv"))
    #expect(pDesc.visual.clipFade == SIMD4(16, 0, 16, 0))
    #expect(pDesc.scrollAxisLock == .vertical)

    // Discrete scroll +140pt on 200pt viewport auto-snaps via ScrollTargetBehavior.paging to 200pt!
    try await pHost.dispatch(
      .scroll(
        ScrollEvent(
          position: SIMD2(120, 100), delta: SIMD2(0, 140), phase: .discrete, isPrecise: false
        )
      ),
      at: 0.10
    )
    for frame in 1...90 {
      _ = try await pHost.presentCurrentFrame(at: 0.10 + Double(frame) / 60.0)
    }
    let snappedGeom = try #require(await pHost.scrollGeometry(forKey: "bound-sv"))
    #expect(abs(snappedGeom.contentOffset.y - 200) < 1.0)

    // 3. .hard and .none clear fade width to 0.
    let hardHost = await SerenaAppHost.start(
      root: ScrollView {
        Box().frame(width: 200, height: 400)
      }
      .clipFade(top: 12, bottom: 12)
      .scrollEdgeEffectStyle(.hard, for: .all)
      .frame(width: 200, height: 150)
      .id("hard-sv"),
      width: 200,
      height: 150
    )
    _ = await hardHost.commit(at: 0.0)
    let hardDesc = try #require(findDescriptor(hardHost.lowerDescriptor(), key: "hard-sv"))
    #expect(hardDesc.visual.clipFade == .zero)
  }

  @Test("Declarative @ViewBuilder List with Section, ForEach, dividers, and .tag selection")
  @AppActor
  func declarativeListSectionForEachAndSelection() async throws {
    let model = DeclarativeListModel()
    let host = await SerenaAppHost.start(
      root: DeclarativeListView(model: model),
      width: 260,
      height: 220
    )
    _ = try await host.commitAndRender(at: 0.0)

    let listNode = try #require(host.semanticTree.node(forKey: "decl-list"))
    #expect(listNode.role == .list)
    let alphaNode = try #require(host.semanticTree.node(forKey: "row-alpha"))
    let betaNode = try #require(host.semanticTree.node(forKey: "row-beta"))
    let gammaNode = try #require(host.semanticTree.node(forKey: "row-gamma"))
    #expect(alphaNode.role == .listItem && alphaNode.states.contains(.selected))
    #expect(betaNode.role == .listItem && !betaNode.states.contains(.selected))
    #expect(gammaNode.role == .listItem && gammaNode.setSize == 4)

    // Clicking Beta updates Binding<String?> selection to "beta".
    let betaRect = try #require(host.layoutRect(forKey: "row-beta"))
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(betaRect.x + 12, betaRect.y + betaRect.height * 0.5),
          button: .primary,
          phase: .down,
          timestamp: 0.1
        )
      ),
      at: 0.1
    )
    #expect(model.selected == "beta")
    _ = try await host.commitAndRender(at: 0.12)
    #expect(host.semanticTree.node(forKey: "row-beta")?.states.contains(.selected) == true)
    #expect(host.semanticTree.node(forKey: "row-alpha")?.states.contains(.selected) == false)
  }
}

extension Phase23ScrollAndListTests {
  @Test("Declarative LazyVStack (pinnedViews) and LazyHStack alignment & spacing")
  @AppActor
  func declarativeLazyVStackAndLazyHStack() async throws {
    let stackHost = await SerenaAppHost.start(
      root: VStack {
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
            Section {
              Box().frame(width: 140, height: 80)
            } header: {
              Text("Pinned").id("pinned-hdr")
            }
          }
        }
        .frame(width: 180, height: 100)
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .trailing, spacing: 6, pinnedViews: []) {
            Section {
              Box().frame(width: 140, height: 80)
            } header: {
              Text("Unpinned").id("unpinned-hdr")
            }
          }
        }
        .frame(width: 180, height: 100)
        LazyHStack(alignment: .bottom, spacing: 10) {
          Box().frame(width: 40, height: 20).id("lhs-0")
          Box().frame(width: 40, height: 50).id("lhs-1")
        }
        .frame(width: 180, height: 60)
      },
      width: 200,
      height: 280
    )
    _ = try await stackHost.commitAndRender(at: 0.0)
    let stackDesc = stackHost.lowerDescriptor()
    #expect(findDescriptor(stackDesc, key: "pinned-hdr")?.visual.stickyPin != nil)
    #expect(findDescriptor(stackDesc, key: "unpinned-hdr")?.visual.stickyPin == nil)
    let lhs0 = try #require(stackHost.layoutRect(forKey: "lhs-0"))
    let lhs1 = try #require(stackHost.layoutRect(forKey: "lhs-1"))
    #expect(lhs1.x > lhs0.x + lhs0.width)
    #expect(abs((lhs0.y + lhs0.height) - (lhs1.y + lhs1.height)) < 1.0)
  }

  @Test("Declarative LazyVGrid and declarative LazyHGrid (column-major) layout")
  @AppActor
  func declarativeVGridAndHGrid() async throws {
    let vGridHost = await SerenaAppHost.start(
      root: LazyVGrid(
        columns: [GridItem(.fixed(80), spacing: 10), GridItem(.flexible())],
        alignment: .leading,
        spacing: 8
      ) {
        Section {
          ForEach(0..<4, id: \.self) { idx in
            Box().frame(height: 30).id("vg-\(idx)")
          }
        } header: {
          Text("Grid Header").id("vg-hdr")
        }
      }
      .frame(width: 250, height: 160),
      width: 250,
      height: 160
    )
    _ = try await vGridHost.commitAndRender(at: 0.0)
    let vgHdr = try #require(vGridHost.layoutRect(forKey: "vg-hdr"))
    let vg0 = try #require(vGridHost.layoutRect(forKey: "vg-0"))
    let vg1 = try #require(vGridHost.layoutRect(forKey: "vg-1"))
    let vg2 = try #require(vGridHost.layoutRect(forKey: "vg-2"))
    #expect(vgHdr.width > 200)
    #expect(abs(vg0.width - 80) < 1.0)
    #expect(vg1.x > vg0.x + 80 && abs(vg1.y - vg0.y) < 1.0)
    #expect(vg2.y > vg0.y + 30 && abs(vg2.x - vg0.x) < 1.0)

    let hGridHost = await SerenaAppHost.start(
      root: LazyHGrid(
        rows: [GridItem(.fixed(40), spacing: 8), GridItem(.fixed(50))],
        alignment: .top,
        spacing: 12
      ) {
        ForEach(0..<4, id: \.self) { idx in
          Box().frame(width: 60).id("hg-\(idx)")
        }
      }
      .frame(width: 200, height: 120),
      width: 200,
      height: 120
    )
    _ = try await hGridHost.commitAndRender(at: 0.0)
    let hg0 = try #require(hGridHost.layoutRect(forKey: "hg-0"))
    let hg1 = try #require(hGridHost.layoutRect(forKey: "hg-1"))
    let hg2 = try #require(hGridHost.layoutRect(forKey: "hg-2"))
    let hg3 = try #require(hGridHost.layoutRect(forKey: "hg-3"))
    #expect(abs(hg0.x - hg1.x) < 1.0 && hg1.y > hg0.y + 40)
    #expect(hg2.x > hg0.x + 60 && abs(hg2.y - hg0.y) < 1.0)
    #expect(abs(hg3.x - hg2.x) < 1.0 && abs(hg3.y - hg1.y) < 1.0)
  }

  @Test("Indexed & collection virtualized LazyHGrid realizes O(1) nodes on 10,000 items")
  @AppActor
  func indexedAndCollectionLazyHGrid() async throws {
    let items = (0..<10_000).map { GridSampleItem(id: "hg-\($0)", label: "Cell \($0)") }
    let hCtrl = ListController(
      count: 5_000,
      estimatedRowHeight: 80.0,
      spacing: 8.0,
      viewportExtent: 240.0,
      overscan: 2
    )
    let indexedHHost = await SerenaAppHost.start(
      root: LazyHGrid(
        items,
        rows: [.fixed(40), .fixed(40)],
        controller: hCtrl,
        estimatedColumnWidth: 80.0,
        spacing: 8
      ) { item in
        Box().background(Color(red: 0.2, green: 0.7, blue: 0.4, alpha: 1)).id("vhg-\(item.id)")
      }
      .frame(width: 240, height: 100),
      width: 240,
      height: 100
    )
    _ = try await indexedHHost.commitAndRender(at: 0.0)
    #expect(countDescriptors(indexedHHost.lowerDescriptor()) <= 30)
    #expect(indexedHHost.nodeID(forKey: "vhg-hg-0") != nil)
    hCtrl.scrollTo(rowIndex: 2_500, anchor: .leading)
    _ = try await indexedHHost.commitAndRender(at: 0.016)
    #expect(countDescriptors(indexedHHost.lowerDescriptor()) <= 30)
    #expect(indexedHHost.nodeID(forKey: "vhg-hg-5000") != nil)

    let huge = Float.greatestFiniteMagnitude * 0.75
    let hugeHost = await SerenaAppHost.start(
      root: LazyVGrid(columns: [.fixed(huge), .fixed(huge), .flexible()], count: 3) { idx in
        Box().id("huge-grid-\(idx)")
      }
      .frame(width: 300, height: 120),
      width: 300,
      height: 120
    )
    _ = await hugeHost.commit(at: 0.0)
    let cell2 = try #require(findDescriptor(hugeHost.lowerDescriptor(), key: "huge-grid-2"))
    #expect((cell2.style.insets.left ?? 0).isFinite)
  }

  @Test("Nested ScrollView isolates outer scrollPosition, axisLock, and edgeEffect")
  @AppActor
  func nestedScrollViewIsolation() async throws {
    let outerModel = ScrollPosBindingModel()
    let outerBinding = Binding(get: { outerModel.position }, set: { outerModel.position = $0 })
    let host = await SerenaAppHost.start(
      root: ScrollView(.vertical, showsIndicators: false) {
        ScrollView(.horizontal, showsIndicators: false) {
          ForEach(0..<6, id: \.self) { idx in Box().frame(width: 100, height: 80).id("ih-\(idx)") }
        }
        .frame(width: 240, height: 80)
        .id("inner-horiz-sv")
        ForEach(0..<6, id: \.self) { idx in Box().frame(width: 240, height: 100).id("ov-\(idx)") }
      }
      .frame(width: 240, height: 200)
      .id("outer-vert-sv")
      .scrollPosition(outerBinding)
      .scrollGestureAxisLock(.vertical)
      .scrollEdgeEffectStyle(.soft, for: .vertical),
      width: 240,
      height: 200
    )
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()
    let outerDesc = try #require(findDescriptor(desc, key: "outer-vert-sv"))
    let innerDesc = try #require(findDescriptor(desc, key: "inner-horiz-sv"))
    #expect(
      outerDesc.scrollAxisLock == .vertical && outerDesc.visual.clipFade == SIMD4(16, 0, 16, 0))
    #expect(innerDesc.scrollAxisLock == .horizontal && innerDesc.visual.clipFade == .zero)

    let innerPt = SIMD2<Float>(80, 40)
    let scrollBegan = ScrollEvent(
      position: innerPt, delta: SIMD2(110, 0), phase: .began, isPrecise: true, hasNativePhases: true
    )
    let scrollEnded = ScrollEvent(
      position: innerPt, delta: .zero, phase: .ended, isPrecise: true, hasNativePhases: true
    )
    try await host.dispatch(.scroll(scrollBegan), at: 0.05)
    try await host.dispatch(.scroll(scrollEnded), at: 0.06)
    let innerGeom = try #require(await host.scrollGeometry(forKey: "inner-horiz-sv"))
    let outerGeomBefore = try #require(await host.scrollGeometry(forKey: "outer-vert-sv"))
    #expect(innerGeom.contentOffset.x > 50 && abs(outerGeomBefore.contentOffset.y) < 0.5)
    #expect(!outerModel.position.isPositionedByUser && outerModel.position.point == nil)

    let innerXBeforeJump = innerGeom.contentOffset.x
    outerModel.position.scrollTo(y: 180)
    _ = try await host.commitAndRender(at: 0.10)
    let outerGeomAfter = try #require(await host.scrollGeometry(forKey: "outer-vert-sv"))
    let innerGeomAfter = try #require(await host.scrollGeometry(forKey: "inner-horiz-sv"))
    #expect(abs(outerGeomAfter.contentOffset.y - 180) < 1.0)
    #expect(abs(innerGeomAfter.contentOffset.x - innerXBeforeJump) < 1.0)
  }
}
