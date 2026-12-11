internal import SerenaCore
internal import SerenaLayout
internal import SerenaMotion
package import SerenaPerf
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

@AppActor
private final class BenchListTracker {
  var realizedInPass = 0
}

private struct BenchListView: View {
  let controller: ListController
  let tracker: BenchListTracker

  var body: some View {
    List(count: 1_000_000, controller: controller, estimatedRowHeight: 32.0, overscan: 3) { index in
      tracker.realizedInPass += 1
      return Box()
        .background(
          index % 2 == 0
            ? Color.srgb(red: 0.96, green: 0.97, blue: 0.99)
            : Color.srgb(red: 1.0, green: 1.0, blue: 1.0)
        )
        .cornerRadius(4)
        .id("bench-row-\(index)")
    }
    .frame(width: 480, height: 480)
    .id("bench-million-list")
  }
}

@AppActor
private final class BenchVariableListTracker {
  var realizedInPass = 0
}

private struct BenchVariableListView: View {
  let controller: ListController
  let tracker: BenchVariableListTracker

  var body: some View {
    List(count: 1_000_000, controller: controller) { index in
      tracker.realizedInPass += 1
      return Box()
        .background(
          index.isMultiple(of: 2)
            ? Color.srgb(red: 0.94, green: 0.96, blue: 0.99)
            : Color.srgb(red: 1.0, green: 1.0, blue: 1.0)
        )
        .cornerRadius(4)
        .id("bench-var-row-\(index)")
    }
    .frame(width: 16, height: 600)
    .id("bench-million-variable-list")
  }
}

@AppActor
private enum BenchVariableListWorkload {
  static let rowCount = 1_000_000
  static let jumpRows = [
    500_000, 750_000, 250_000, 900_000, 125_000, 625_000, 875_000, 350_000, 999_950, 0,
  ]

  static func populateScatteredHeights(into controller: ListController) {
    for sample in 0..<128 {
      let rowIndex: Int =
        if sample == 0 {
          0
        } else if sample == 127 {
          Self.rowCount - 1
        } else {
          (sample * 7_813) % Self.rowCount
        }
      controller.reportMeasuredHeight(at: rowIndex, height: Self.variableHeight(seed: sample))
    }
    for (idx, target) in Self.jumpRows.enumerated() {
      for delta in -1...2 {
        let row = target + delta
        if row >= 0 && row < Self.rowCount {
          let height = Self.variableHeight(seed: idx * 7 + delta + 13)
          controller.reportMeasuredHeight(at: row, height: height)
        }
      }
    }
    precondition(
      controller.measuredRowCount >= 128,
      "Expected >= 128 scattered measured heights, got \(controller.measuredRowCount)"
    )
  }

  static func verifyZeroCommitIntraWindowScroll(
    controller: ListController,
    host: SerenaAppHost<BenchVariableListView>
  ) async -> UInt64 {
    let interiorOffset = controller.resolveTargetOffset(rowIndex: 500_000, anchor: .top)
    controller.updateScrollOffset(interiorOffset)
    _ = await host.commit(at: 0.008)

    let baseOffset = controller.scrollOffset
    let rangeBefore = controller.materializedRange
    let windowCommitsBefore = controller.windowCommitCount
    let appCommitsBefore = host.session.commitCount
    var fold: UInt64 = 0

    for tick in 1...12 {
      let nextOffset = baseOffset + Double(tick) * 4.0
      precondition(
        !controller.needsWindowCommit(forScrollOffset: nextOffset),
        "Intra-window 120 Hz tick \(tick) unexpectedly required a window commit"
      )
      let didWindowCommit = controller.updateScrollOffset(nextOffset)
      precondition(
        !didWindowCommit,
        "Intra-window 120 Hz tick \(tick) unexpectedly recomputed materializedRange"
      )
      let frameStats = await Self.renderFrameChecked(
        host: host,
        at: 0.008 + Double(tick) * (1.0 / 120.0)
      )
      fold =
        (fold &* 0x9E37_79B9_7F4A_7C15)
        ^ nextOffset.bitPattern
        ^ UInt64(frameStats.instanceCount)
    }

    precondition(
      controller.materializedRange == rangeBefore
        && controller.windowCommitCount == windowCommitsBefore
        && host.session.commitCount == appCommitsBefore,
      "Intra-window 120 Hz scroll ticks must require 0 @AppActor and 0 window commits"
    )
    return fold
  }

  static func runAudit(
    samples: Int,
    warmup: Int = 2
  ) async -> (result: BenchmarkResult, maxRealizedRows: Int) {
    let controller = ListController(
      count: Self.rowCount,
      estimatedRowHeight: 40.0,
      viewportExtent: 600.0
    )
    Self.populateScatteredHeights(into: controller)

    let tracker = BenchVariableListTracker()
    let host = await SerenaAppHost.start(
      root: BenchVariableListView(controller: controller, tracker: tracker),
      width: 16,
      height: 600,
      preferNativeWebGPU: false
    )
    let initialStats = await Self.commitAndRenderChecked(host: host, at: 0.0)
    precondition(
      tracker.realizedInPass > 0
        && tracker.realizedInPass <= SerenaBenchmarks.listMaxRealizedRows,
      "Initial 1M variable List realized \(tracker.realizedInPass) rows"
    )
    var checksum =
      UInt64(initialStats.instanceCount)
      ^ (await Self.verifyZeroCommitIntraWindowScroll(controller: controller, host: host))

    var step = 0
    var maxRealized = tracker.realizedInPass
    let result = await BenchmarkRunner.runAsync(
      name: SerenaBenchmarks.millionRowVariableListName,
      warmup: warmup,
      samples: samples,
      budgetMs: SerenaBenchmarks.millionRowVariableListBudgetMs
    ) {
      let targetRow = Self.jumpRows[step % Self.jumpRows.count]
      let anchor: ScrollAnchor = step.isMultiple(of: 2) ? .top : .center
      step += 1
      tracker.realizedInPass = 0
      let targetOffset = controller.resolveTargetOffset(rowIndex: targetRow, anchor: anchor)
      let didWindowCommit = controller.updateScrollOffset(targetOffset)
      let timestamp = 0.125 + Double(step) * (1.0 / 120.0)
      let stats = await Self.commitAndRenderChecked(host: host, at: timestamp)
      let realized = tracker.realizedInPass
      if realized > maxRealized {
        maxRealized = realized
      }
      let maxAllowed = SerenaBenchmarks.listMaxRealizedRows
      precondition(
        realized > 0 && realized <= maxAllowed,
        "1M variable List realized \(realized) rows (expected 1...\(maxAllowed))"
      )
      checksum =
        (checksum &* 0x9E37_79B9_7F4A_7C15)
        ^ targetOffset.bitPattern
        ^ UInt64(stats.instanceCount)
        ^ (UInt64(realized) << 16)
        ^ (didWindowCommit ? 1 : 0)
    }

    AllocationGate.blackBox(checksum ^ UInt64(maxRealized))
    return (result, maxRealized)
  }

  private static func variableHeight(seed: Int) -> Double {
    let raw = 28.0 + Double((abs(seed) * 19) % 85)
    return raw == 40.0 ? 44.0 : raw
  }

  private static func commitAndRenderChecked(
    host: SerenaAppHost<BenchVariableListView>,
    at timestamp: Double
  ) async -> FrameStats {
    do {
      return try await host.commitAndRender(at: timestamp)
    } catch {
      preconditionFailure("1M-row variable-height List commitAndRender failed: \(error)")
    }
  }

  private static func renderFrameChecked(
    host: SerenaAppHost<BenchVariableListView>,
    at timestamp: Double
  ) async -> FrameStats {
    do {
      return try await host.renderFrame(at: timestamp)
    } catch {
      preconditionFailure("1M-row variable-height List renderFrame failed: \(error)")
    }
  }
}

internal struct BenchLayoutTree: ~Copyable {
  var store: LayoutStore
  let root: LayoutNodeID
  let leaves: [LayoutNodeID]
}

extension SerenaBenchmarks {
  internal static func makeSteadyAnimationStore(nodeCount: Int) -> AnimationStore {
    var store = AnimationStore(capacity: nodeCount * 8)
    let curve = MotionCurve.spring(Spring(duration: 3.0, bounce: 0.2))
    for idx in 0..<nodeCount {
      let id = MotionNodeID(UInt64(idx + 1))
      let baseX = Double((idx % 20) * 56)
      let baseY = Double((idx / 20) * 40)
      store.set(node: id, property: .x, value: baseX, at: 0.0)
      store.set(node: id, property: .y, value: baseY, at: 0.0)
      store.set(node: id, property: .opacity, value: 0.4, at: 0.0)
      store.set(node: id, property: .scale, value: 0.92, at: 0.0)

      store.animate(node: id, property: .x, to: baseX + 180.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .y, to: baseY + 96.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .opacity, to: 1.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .scale, to: 1.0, curve: curve, at: 0.0)
    }
    return store
  }

  internal static func makeSteadyMotionScene(nodeCount: Int) -> MotionScene {
    var scene = MotionScene(capacity: max(nodeCount * 2, 512))
    let curve = MotionCurve.spring(Spring(duration: 3.0, bounce: 0.2))
    var initial: [SceneTargetNode] = []
    var shifted: [SceneTargetNode] = []
    initial.reserveCapacity(nodeCount)
    shifted.reserveCapacity(nodeCount)

    for idx in 0..<nodeCount {
      let id = MotionNodeID(UInt64(idx + 1))
      let col = Float(idx % 20)
      let row = Float(idx / 20)
      let baseColor = Color.srgb(
        red: 0.2 + 0.03 * Float(idx % 20),
        green: 0.35 + 0.02 * Float(idx % 12),
        blue: 0.75
      )
      let nextColor = Color.srgb(
        red: 0.3 + 0.02 * Float(idx % 15),
        green: 0.55 + 0.02 * Float(idx % 10),
        blue: 0.92
      )
      initial.append(
        SceneTargetNode(
          id: id,
          rect: LayoutRect(x: col * 58.0, y: row * 42.0, width: 48.0, height: 32.0),
          opacity: 0.5,
          scale: 0.95,
          cornerRadius: 4.0,
          fill: baseColor,
          transition: .identity,
          layoutCurve: curve
        )
      )
      shifted.append(
        SceneTargetNode(
          id: id,
          rect: LayoutRect(x: col * 58.0 + 36.0, y: row * 42.0 + 24.0, width: 52.0, height: 34.0),
          opacity: 1.0,
          scale: 1.0,
          cornerRadius: 10.0,
          fill: nextColor,
          transition: .identity,
          layoutCurve: curve
        )
      )
    }

    scene.commit(targets: initial, at: 0.0, animateInsertions: false)
    scene.commit(targets: shifted, at: 0.0, animateInsertions: false)
    return scene
  }

  internal static func makeSteadyScrollPhysics() -> ScrollPhysics {
    var scroll = ScrollPhysics(
      contentSize: SIMD2(1_280.0, 200_000.0),
      viewportSize: SIMD2(1_280.0, 720.0)
    )
    scroll.fling(velocity: SIMD2(0.0, 12_000.0))
    return scroll
  }

  internal static func makeThousandSpringStore(quadCount: Int) -> AnimationStore {
    var store = AnimationStore(capacity: quadCount * 6)
    let curve = MotionCurve.spring(Spring(duration: 6.0, bounce: 0.25))
    for idx in 0..<quadCount {
      let id = MotionNodeID(UInt64(idx + 1))
      let baseX = Double((idx % 40) * 30)
      let baseY = Double((idx / 40) * 28)
      store.set(node: id, property: .x, value: baseX, at: 0.0)
      store.set(node: id, property: .y, value: baseY, at: 0.0)
      store.set(node: id, property: .cornerRadius, value: 4.0, at: 0.0)
      store.set(node: id, property: .opacity, value: 0.35, at: 0.0)

      store.animate(node: id, property: .x, to: baseX + 140.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .y, to: baseY + 84.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .cornerRadius, to: 12.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .opacity, to: 1.0, curve: curve, at: 0.0)
    }
    return store
  }

  internal static func makeQuadPalette(count: Int) -> [Color] {
    var colors: [Color] = []
    colors.reserveCapacity(count)
    for idx in 0..<count {
      let r = 0.2 + 0.6 * Float(idx % 16) / 15.0
      let g = 0.25 + 0.55 * Float((idx / 16) % 16) / 15.0
      let b = 0.45 + 0.5 * Float((idx / 256) % 4) / 3.0
      colors.append(Color.srgb(red: r, green: g, blue: b))
    }
    return colors
  }

  internal static func makeColdFrameInstances(count: Int) -> UniqueArray<GPUInstance> {
    var instances = UniqueArray<GPUInstance>(capacity: max(count, 64))
    let bgColor = Color.srgb(red: 0.11, green: 0.13, blue: 0.17)
    let cardBorder = Color.srgb(red: 0.28, green: 0.33, blue: 0.42)
    let shadowColor = Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.26)

    instances.append(
      GPUInstance.roundedRect(
        rect: SIMD4(16, 16, 608, 448),
        radius: 16,
        fill: bgColor,
        border: cardBorder,
        borderWidth: 1.0
      )
    )
    instances.append(
      GPUInstance.roundedRect(
        rect: SIMD4(16, 16, 608, 48),
        radius: 12,
        fill: Color.srgb(red: 0.15, green: 0.18, blue: 0.24)
      )
    )

    var emitted = 2
    var index = 0
    while emitted + 2 <= count {
      let col = Float(index % 4)
      let row = Float(index / 4)
      let x = 32.0 + col * 146.0
      let y = 80.0 + row * 48.0
      let accent = Color.srgb(
        red: 0.20 + 0.14 * col,
        green: 0.38 + 0.06 * Float(index % 6),
        blue: 0.85 - 0.08 * col
      )
      instances.append(
        GPUInstance.shadow(
          rect: SIMD4(x, y + 3.0, 134.0, 38.0),
          radius: 10.0,
          color: shadowColor,
          sigma: 6.0
        )
      )
      instances.append(
        GPUInstance.roundedRect(
          rect: SIMD4(x, y, 134.0, 38.0),
          radius: 10.0,
          fill: accent,
          border: cardBorder,
          borderWidth: 1.0
        )
      )
      emitted += 2
      index += 1
    }
    return instances
  }

  internal static func makeThousandNodeLayoutTree() -> BenchLayoutTree {
    // 1 root + 9 grid sections + 99 flex cards + 891 leaves = 1,000 nodes.
    var store = LayoutStore(capacity: 1_024)
    let root = store.addNode(
      style: CompactStyle(
        display: .flex,
        direction: .column,
        padding: .all(12),
        gap: 8,
        width: .percent(1.0),
        height: .points(720)
      )
    )

    var sectionIDs: [LayoutNodeID] = []
    sectionIDs.reserveCapacity(9)
    var leaves: [LayoutNodeID] = []
    leaves.reserveCapacity(891)

    for _ in 0..<9 {
      let section = store.addNode(
        style: CompactStyle(
          display: .grid,
          padding: .all(6),
          rowGap: 6,
          columnGap: 6,
          width: .percent(1.0)
        )
      )
      store.setGridTemplate(
        columns: [.fr(1), .fr(1), .fr(1), .fr(1)],
        rows: [],
        for: section
      )

      var cardIDs: [LayoutNodeID] = []
      cardIDs.reserveCapacity(11)
      for _ in 0..<11 {
        let card = store.addNode(
          style: CompactStyle(
            display: .flex,
            direction: .row,
            alignItems: .center,
            justifyContent: .spaceBetween,
            padding: .all(6),
            gap: 4,
            minHeight: .points(44)
          )
        )

        var cardLeaves: [LayoutNodeID] = []
        cardLeaves.reserveCapacity(9)
        for leafIdx in 0..<9 {
          let leafStyle = makeLeafStyle(index: leafIdx)
          let leaf = store.addNode(style: leafStyle)
          cardLeaves.append(leaf)
          leaves.append(leaf)
        }
        store.setChildren(cardLeaves, for: card)
        cardIDs.append(card)
      }
      store.setChildren(cardIDs, for: section)
      sectionIDs.append(section)
    }

    store.setChildren(sectionIDs, for: root)
    return BenchLayoutTree(store: store, root: root, leaves: leaves)
  }

  private static func makeLeafStyle(index: Int) -> CompactStyle {
    switch index % 3 {
    case 0:
      return CompactStyle(width: .points(20), height: .points(20), flexShrink: 0)
    case 1:
      return CompactStyle(height: .points(16), minWidth: .points(24), flexGrow: 1, flexShrink: 1)
    default:
      return CompactStyle(width: .points(32), height: .points(18), flexShrink: 1)
    }
  }

  @AppActor
  internal static func runMillionRowListAudit(
    samples: Int,
    warmup: Int = 2
  ) async -> (result: BenchmarkResult, maxRealizedRows: Int) {
    let controller = ListController(
      count: 1_000_000,
      estimatedRowHeight: 32.0,
      viewportExtent: 480.0,
      overscan: 3
    )
    let tracker = BenchListTracker()
    let host = await SerenaAppHost.start(
      root: BenchListView(controller: controller, tracker: tracker),
      width: 480,
      height: 480,
      preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0.0)

    let jumpRows = [
      500_000, 750_000, 250_000, 900_000, 125_000, 625_000, 875_000, 350_000, 999_950,
    ]
    var step = 0
    var maxRealized = 0
    var commitChecksum: UInt64 = 0

    let result = await BenchmarkRunner.runAsync(
      name: millionRowListName,
      warmup: warmup,
      samples: samples,
      budgetMs: millionRowListBudgetMs
    ) {
      let targetRow = jumpRows[step % jumpRows.count]
      step += 1
      tracker.realizedInPass = 0
      controller.updateScrollOffset(Double(targetRow) * 32.0)
      let commitID = await host.commit(at: Double(step) * (1.0 / 120.0))
      commitChecksum = (commitChecksum &* 0x9E37_79B9_7F4A_7C15) ^ commitID
      if tracker.realizedInPass > maxRealized {
        maxRealized = tracker.realizedInPass
      }
    }

    AllocationGate.blackBox(commitChecksum ^ UInt64(maxRealized))
    precondition(
      maxRealized > 0 && maxRealized <= listMaxRealizedRows,
      "1M-row List realized \(maxRealized) rows (expected 1...\(listMaxRealizedRows))"
    )
    return (result, maxRealized)
  }

  package static func runMillionRowVariableListAudit(
    samples: Int,
    warmup: Int = 2
  ) async -> (result: BenchmarkResult, maxRealizedRows: Int) {
    await BenchVariableListWorkload.runAudit(samples: samples, warmup: warmup)
  }
}
