import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

private struct FeedRows: SpliceableCollection {
  let first: Int
  let endIndex: Int
  let listVersion: UInt64
  let edits: [ListSplice]?
  var startIndex: Int { 0 }
  var listIdentity: AnyHashable { "thread" }
  subscript(index: Int) -> Int { first + index }

  func listIndex(for key: AnyHashable) -> Int? {
    guard let value = key.base as? Int, (first..<(first + endIndex)).contains(value) else {
      return nil
    }
    return value - first
  }

  func listSplices(since version: UInt64) -> [ListSplice]? {
    version + 1 == listVersion ? edits : nil
  }
}

@AppActor @Observable
private final class FeedModel {
  var rows: FeedRows
  var height: Float = 40
  var width: Float = 240
  @ObservationIgnored var builds = 0

  init(count: Int) {
    rows = FeedRows(first: 0, endIndex: count, listVersion: 0, edits: nil)
  }

  func prepend(_ amount: Int) {
    rows = FeedRows(
      first: rows.first - amount, endIndex: rows.count + amount, listVersion: rows.listVersion + 1,
      edits: [ListSplice(removing: 0..<max(0, -amount), inserting: max(0, amount))]
    )
  }
}

private struct FeedButton: View {
  let key: Int
  @State private var taps = 0

  var body: some View {
    Button("taps \(taps)") { taps += 1 }.frame(height: 40).id("key-\(key)")
  }
}

private struct Feed: View {
  let model: FeedModel
  let controller: ListController

  var body: some View {
    List(model.rows, id: \.self, controller: controller, autoMeasureRowHeights: true) { key in
      model.builds += 1
      return ObservedSubtree(id: "cached-\(key)") { FeedButton(key: key) }
    }
    .frame(width: model.width, height: 160)
    .defaultScrollAnchor(.bottom, for: .initialOffset)
  }
}

private struct GrowingStack: View {
  let model: FeedModel
  let controller: ListController

  var body: some View {
    let rows = model.rows
    LazyVStack(rows, id: \.self, controller: controller, autoMeasureRowHeights: true) { key in
      Box().frame(height: key == rows.endIndex - 2 ? model.height : 32).id("row-\(key)")
    }
    .frame(width: model.width, height: 180)
    .defaultScrollAnchor(.bottom)
    .id("stack")
  }
}

@Suite("List splicing, row keys, measurement and prepaint anchors")
struct ListSplicingTests {
  @Test("A measured row, its state and cached observations survive head edits")
  @AppActor
  func versionedSplices() async throws {
    let small = try await readWhileEditing(count: 200)
    let large = try await readWhileEditing(count: 20_000)
    #expect(small > 0)
    #expect(Double(large) / Double(small) <= 1.05)
  }

  @AppActor
  private func readWhileEditing(count: Int) async throws -> Int {
    let model = FeedModel(count: count)
    let list = ListController(count: count, estimatedRowHeight: 35, viewportExtent: 600)
    let key = count / 2
    list.scrollTo(id: key, offset: 9)
    list.seedMeasuredHeights([1: 50])
    let host = await SerenaAppHost.start(
      root: Feed(model: model, controller: list), width: 240, height: 160
    )
    _ = await host.commit(at: 0)
    let id = try #require(host.nodeID(forKey: "key-\(key)"))
    let row = try #require(host.layoutRect(for: id))
    #expect(row.y == -9)
    #expect(!host.needsCommit)
    #expect(host.invokeSemanticAction(.press, on: id))
    _ = await host.commit(at: 1)
    let evaluations = host.evaluationCount(forSubtree: "cached-\(key)")
    let offset = list.scrollOffset
    model.prepend(50)
    _ = await host.commit(at: 2)
    #expect(list.scrollOffset == offset + 50 * 35)
    #expect(list.exportMeasuredHeights()[51] == 50)
    #expect(host.nodeID(forKey: "key-\(key)") == id)
    #expect(host.layoutRect(for: id)?.y == -9)
    #expect(host.semanticTree.node(forKey: "key-\(key)")?.label == "taps 1")
    #expect(host.evaluationCount(forSubtree: "cached-\(key)") == evaluations)
    model.prepend(-1)
    _ = await host.commit(at: 3)
    #expect(list.scrollOffset == offset + 49 * 35)
    #expect(list.exportMeasuredHeights()[50] == 50)
    #expect(host.layoutRect(for: id)?.y == -9)
    #expect(host.evaluationCount(forSubtree: "cached-\(key)") == evaluations)
    #expect(list.scrollTo(id: key, offset: 5) != nil)
    _ = await host.commit(at: 4)
    #expect(host.layoutRect(for: id)?.y == -5)
    model.width = 180
    _ = await host.commit(at: 5)
    #expect(!list.isRowMeasured(at: 50))
    #expect(list.index.height(at: 50) == 50)
    #expect(list.isRowMeasured(at: key + 49))
    #expect(host.layoutRect(for: id)?.y == -5)
    return model.builds
  }

  @Test("Bottom-anchored measured stack lays out streaming rows in flow on every frame")
  @AppActor
  func measuredStack() async throws {
    let model = FeedModel(count: 20_000)
    let list = ListController(
      count: 20_000, estimatedRowHeight: 50, spacing: 3, viewportExtent: 600
    )
    let host = await SerenaAppHost.start(
      root: GrowingStack(model: model, controller: list), width: 240, height: 180
    )
    for frame in 0...20 {
      model.height = Float(frame) * 2 + 40
      _ = await host.commit(at: Double(frame))
      let live = try #require(host.layoutRect(forKey: "row-19998"))
      let last = try #require(host.layoutRect(forKey: "row-19999"))
      #expect(live.height == model.height)
      #expect(live.y + live.height + 3 == last.y)
      #expect(last.y + last.height == 180)
      #expect(list.scrollOffset == list.maxScrollOffset)
      #expect(!host.needsCommit)
    }
  }

  @Test("Raw collection diffs preserve suffix measurements and mark fallback discards offset")
  @AppActor
  func rawCollection() async throws {
    let model = FeedModel(count: 200)
    let controller = ListController(count: 200, estimatedRowHeight: 40)
    controller.seedMeasuredHeights([4: 56])
    controller.scrollTo(id: -1, offset: 15, fallbackBefore: [-2, 100])
    let host = await SerenaAppHost.start(
      root: RawFeed(model: model, controller: controller), width: 240, height: 160
    )
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "raw-100")?.y == 0)
    model.prepend(2)
    _ = await host.commit(at: 1)
    #expect(host.layoutRect(forKey: "raw-100")?.y == 0)
    #expect(controller.exportMeasuredHeights() == [6: 56])
    let target = try #require(controller.scrollTo(id: 100, offset: 12))
    #expect(target == 4_108)
    _ = await host.commit(at: 2)
    #expect(host.layoutRect(forKey: "raw-100")?.y == -12)
  }

  @Test("Running-mean compensation includes estimates and rejects malformed edits")
  @AppActor
  func measurements() {
    let list = ListController(
      count: 20_000, estimate: .runningMean(fallback: 40), viewportExtent: 200
    )
    list.seedMeasuredHeights([1: 40, 2: 60])
    list.scrollTo(rowIndex: 10_000, offset: 7)
    list.applySplice(removing: 0..<2, inserting: 52)
    #expect(list.scrollOffset - list.index.offset(of: 10_050) == 7)
    #expect(list.exportMeasuredHeights() == [52: 60])
    list.reportMeasuredHeight(at: 12_000, height: 30)
    #expect(list.scrollOffset - list.index.offset(of: 10_050) == 7)
    list.invalidateMeasurements()
    #expect(list.exportMeasuredHeights().isEmpty)
    #expect(list.index.height(at: 52) == 60)
    list.applySplice(removing: -4..<0, inserting: 1)
    list.applySplice(removing: 0..<1, inserting: Int.max)
    #expect(list.count == 20_050)
  }
}

private struct RawFeed: View {
  let model: FeedModel
  let controller: ListController

  var body: some View {
    List(Array(model.rows), id: \.self, controller: controller) { key in
      Box().id("raw-\(key)")
    }
    .frame(width: 240, height: 160)
    .defaultScrollAnchor(.bottom, for: .initialOffset)
  }
}

private struct SwappingList: View {
  let a: ListController
  let b: ListController
  let model: FeedModel

  var body: some View {
    List(count: 100, controller: model.rows.count == 100 ? a : b) { key in
      Box().id("swap-\(key)")
    }
    .frame(width: 240, height: 160)
    .id("swap")
  }
}

extension ListSplicingTests {
  @Test("Controller swaps at a stable node position apply each scroll position")
  @AppActor
  func swap() async throws {
    let a = ListController(count: 100, initialScrollOffset: 100)
    let b = ListController(count: 100, initialScrollOffset: 900)
    let model = FeedModel(count: 100)
    let host = await SerenaAppHost.start(
      root: SwappingList(a: a, b: b, model: model), width: 240, height: 160
    )
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "swap"))
    #expect(await host.pipeline.scrollOffset(for: id)?.y == 100)
    model.prepend(1)
    _ = try await host.commitAndRender(at: 1)
    #expect(await host.pipeline.scrollOffset(for: id)?.y == 900)
    model.prepend(-1)
    _ = try await host.commitAndRender(at: 2)
    #expect(await host.pipeline.scrollOffset(for: id)?.y == 100)
  }

  @Test("Declarative List honors its bottom anchor and disables wheel input")
  @AppActor
  func declarativeBehavior() async throws {
    let host = await SerenaAppHost.start(
      root: List {
        ForEach(0..<20, id: \.self) { index in
          Box().frame(height: 40).id("item-\(index)")
        }
      }
      .frame(width: 240, height: 160)
      .id("static-list")
      .defaultScrollAnchor(.bottom)
      .scrollDisabled(true),
      width: 240, height: 160
    )
    _ = try await host.commitAndRender(at: 0)
    let id = try #require(host.nodeID(forKey: "static-list"))
    let opening = try #require(await host.pipeline.scrollOffset(for: id)?.y)
    #expect(opening > 600)
    try await host.dispatch(
      .scroll(ScrollEvent(position: SIMD2(80, 80), delta: SIMD2(0, -100), phase: .discrete)),
      at: 0.1
    )
    _ = try await host.presentCurrentFrame(at: 0.2)
    #expect(await host.pipeline.scrollOffset(for: id)?.y == opening)
  }

  @Test("A folded row reserves its reported intrinsic height in a measured list")
  @AppActor
  func foldedRow() async throws {
    let list = ListController(count: 2, estimatedRowHeight: 44)
    let host = await SerenaAppHost.start(
      root: List(count: 2, controller: list, autoMeasureRowHeights: true) { row in
        if row == 0 {
          Box().frame(height: 20).reportedIntrinsicHeight(75)
        } else {
          Box().frame(height: 30).id("after")
        }
      }
      .frame(width: 240, height: 160),
      width: 240, height: 160
    )
    _ = await host.commit(at: 0)
    #expect(list.exportMeasuredHeights() == [0: 75, 1: 30])
    #expect(host.layoutRect(forKey: "after")?.y == 75)
  }
}

extension ListSplicingTests {
  @Test("Initial bottom anchor covers a viewport of unexpectedly short rows")
  @AppActor
  func overestimatedRows() async throws {
    let list = ListController(count: 200, estimatedRowHeight: 100, viewportExtent: 200)
    let host = await SerenaAppHost.start(
      root: List(count: 200, controller: list, autoMeasureRowHeights: true) { index in
        Box().frame(height: 5).id("short-\(index)")
      }
      .frame(width: 240, height: 200)
      .defaultScrollAnchor(.bottom, for: .initialOffset),
      width: 240, height: 200
    )
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "short-199")?.y == 195)
    #expect(host.layoutRect(forKey: "short-160")?.y == 0)
    #expect(list.measuredRowCount >= 40)
    #expect(list.measuredRowCount < 100)
    #expect(!host.needsCommit)
  }

  @Test("A jump can target a key introduced with the upcoming order change")
  @AppActor
  func jumpWithNewKey() async throws {
    let model = FeedModel(count: 200)
    let list = ListController(count: 200, estimatedRowHeight: 40)
    let host = await SerenaAppHost.start(
      root: Feed(model: model, controller: list), width: 240, height: 160
    )
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "key-199")?.y == 120)
    model.prepend(10)
    list.scrollTo(id: -5, offset: 7)
    _ = await host.commit(at: 1)
    #expect(host.layoutRect(forKey: "key--5")?.y == -7)
    list.seedMeasuredHeights([100: 700])
    model.rows = FeedRows(
      first: -10, endIndex: 210, listVersion: 2,
      edits: [ListSplice(removing: 0..<5, inserting: 30)]
    )
    _ = await host.commit(at: 2)
    #expect(!list.isRowMeasured(at: 100))
    #expect(list.count == 210)
  }

  @Test("An explicit offset becomes a stable row position when the caller splices")
  @AppActor
  func manualOffset() {
    let list = ListController(count: 200, estimatedRowHeight: 40, viewportExtent: 200)
    list.updateScrollOffset(1_204)
    list.applySplice(removing: 3..<8, inserting: 1)
    #expect(list.scrollOffset == 1_044)
  }

  @Test("Center size anchor follows a resize while centered")
  @AppActor
  func centerAnchor() async {
    let list = ListController(count: 20, estimatedRowHeight: 40, viewportExtent: 200)
    let host = await SerenaAppHost.start(
      root: List(count: 20, controller: list) { _ in Box() }
        .frame(width: 240, height: 200).defaultScrollAnchor(.center),
      width: 240, height: 200
    )
    _ = await host.commit(at: 0)
    #expect(list.scrollOffset == 300)
    list.reportMeasuredHeight(at: 19, height: 140)
    #expect(list.scrollOffset == 350)
  }
}

extension ListSplicingTests {
  @Test("A retained text anchor tracks its stable key through insertion and removal")
  @AppActor
  func keyedTextSelection() async throws {
    let model = FeedModel(count: 240)
    let controller = ListController(count: 240, estimatedRowHeight: 24, viewportExtent: 110)
    func messages() -> some View {
      List(
        model.rows, id: \.self, controller: controller, estimatedRowHeight: 24,
        autoMeasureRowHeights: true, rowCopyText: { "row-\($0)" }
      ) { key in
        Text("row-\(key)").frame(height: 24).id("row-\(key)")
      }.textSelection(.enabled)
    }
    let host = await SerenaAppHost.start(root: messages(), width: 220, height: 110)
    try await host.commitAndRender(at: 0)
    let anchor = try #require(host.nodeID(forKey: "row-1"))
    let origin = try #require(host.layoutRect(for: anchor)).origin
    try await host.dispatch(
      .pointer(
        .init(
          position: origin + SIMD2(0.5, 8), button: .primary, phase: .down
        )))
    _ = controller.scrollTo(id: 125)
    try await host.commitAndRender(at: 0.2)
    model.prepend(7)
    host.root = messages()
    try await host.commitAndRender(at: 0.3)
    #expect(controller.pinnedTextRows(outside: controller.materializedRange) == [8])
    #expect(host.nodeID(forKey: "row-1") == anchor)
    let target = try #require(host.layoutRect(forKey: "row-126"))
    let end = SIMD2(target.x + target.width - 1, target.y + 8)
    for phase in [PointerPhase.moved, .up] {
      try await host.dispatch(.pointer(.init(position: end, button: .primary, phase: phase)))
    }
    let expected = (1...126).map { "row-\($0)" }.joined(separator: "\n")
    #expect(host.selectedReadOnlyText == expected)
    model.prepend(-9)
    host.root = messages()
    try await host.commitAndRender(at: 0.5)
    #expect(host.nodeID(forKey: "row-1") == nil)
    #expect(host.selectedReadOnlyText == nil)
    #expect(controller.selectionPins == nil)
  }
}
