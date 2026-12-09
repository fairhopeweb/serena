internal import Observation
internal import Serena

// MARK: - B1: Complex Stateful Hierarchy (1,000 & 5,000 Stateful Cards)

@AppActor
@Observable
private final class B1ItemModel: Identifiable {
  let id: Int
  let title: String
  var count: Int

  init(id: Int, title: String, count: Int = 0) {
    self.id = id
    self.title = title
    self.count = count
  }
}

private struct B1GroupModel: Identifiable {
  let id: Int
  let items: [B1ItemModel]
}

@AppActor
private final class B1EvalCounter {
  var groupEvaluations = 0
}

private struct B1ItemRowView: View {
  let item: B1ItemModel

  var body: some View {
    let count = item.count
    let dotColor =
      count.isMultiple(of: 2)
      ? Color.srgb(red: 0.25, green: 0.78, blue: 0.56)
      : Color.srgb(red: 0.34, green: 0.58, blue: 0.96)
    let cardBg = Color.srgb(red: 0.14, green: 0.16, blue: 0.21)

    HStack(alignment: .center, spacing: 8) {
      Box()
        .frame(width: 8, height: 8)
        .background(dotColor)
        .cornerRadius(4)
      Text(item.title)
        .fontSize(12)
        .foregroundStyle(Color.srgb(red: 0.90, green: 0.92, blue: 0.96))
      Spacer()
      Text("\(count)")
        .fontSize(12)
        .foregroundStyle(Color.srgb(red: 0.65, green: 0.76, blue: 0.96))
    }
    .padding(horizontal: 8, vertical: 4)
    .background(cardBg)
    .cornerRadius(6)
    .id("b1-item-\(item.id)")
  }
}

private struct B1GroupView: View {
  let group: B1GroupModel
  let evalCounter: B1EvalCounter

  var body: some View {
    evalCounter.groupEvaluations += 1
    return VStack(alignment: .leading, spacing: 2) {
      ForEach(group.items) { item in
        B1ItemRowView(item: item)
      }
    }
    .id("b1-group-\(group.id)")
  }
}

private struct B1RootView: View {
  let groups: [B1GroupModel]
  let evalCounter: B1EvalCounter

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(groups) { group in
        ObservedSubtree(id: "b1-subtree-\(group.id)") {
          B1GroupView(group: group, evalCounter: evalCounter)
        }
      }
    }
    .frame(width: 1_440, height: 900)
    .background(Color.srgb(red: 0.07, green: 0.08, blue: 0.11))
    .id("b1-root")
  }
}

// MARK: - B2: Streaming Chat Commit (3,000-Row List + Cached 40-Row Sidebar)

@AppActor
@Observable
private final class B2StreamModel {
  var revision: Int = 0
}

@AppActor
private final class B2Tracker {
  var sidebarEvaluations = 0
  var realizedInPass = 0

  @discardableResult
  func recordRow() -> Int {
    realizedInPass += 1
    return realizedInPass
  }
}

private struct B2SidebarView: View {
  let tracker: B2Tracker

  var body: some View {
    tracker.sidebarEvaluations += 1
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(0..<40, id: \.self) { idx in
        let dotColor =
          idx == 0
          ? Color.srgb(red: 0.30, green: 0.82, blue: 0.54)
          : Color.srgb(red: 0.44, green: 0.49, blue: 0.58)
        HStack(alignment: .center, spacing: 8) {
          Box()
            .frame(width: 8, height: 8)
            .background(dotColor)
            .cornerRadius(4)
          Text("Conversation \(idx)")
            .fontSize(12)
            .foregroundStyle(Color.srgb(red: 0.86, green: 0.89, blue: 0.94))
        }
        .padding(horizontal: 8, vertical: 3)
        .id("b2-conv-\(idx)")
      }
    }
    .frame(width: 220, height: 900)
    .background(Color.srgb(red: 0.09, green: 0.10, blue: 0.14))
    .id("b2-sidebar")
  }
}

private struct B2StaticRowView: View {
  let index: Int

  var body: some View {
    let rowBg =
      index.isMultiple(of: 2)
      ? Color.srgb(red: 0.12, green: 0.14, blue: 0.19)
      : Color.srgb(red: 0.14, green: 0.16, blue: 0.22)
    VStack(alignment: .leading, spacing: 4) {
      Text("Message \(index): historical conversation entry")
        .fontSize(13)
        .foregroundStyle(Color.srgb(red: 0.88, green: 0.90, blue: 0.95))
    }
    .padding(horizontal: 12, vertical: 8)
    .background(rowBg)
    .cornerRadius(8)
    .id("b2-msg-\(index)")
  }
}

private struct B2TailRowView: View {
  let model: B2StreamModel

  var body: some View {
    let rev = model.revision
    let barWidth: Float = 200.0 + Float(rev % 50)
    VStack(alignment: .leading, spacing: 6) {
      Text("Streaming response revision \(rev): deterministic text payload")
        .fontSize(13)
        .foregroundStyle(Color.srgb(red: 0.96, green: 0.98, blue: 1.0))
      Box()
        .frame(width: barWidth, height: 6)
        .background(Color.srgb(red: 0.31, green: 0.61, blue: 0.98))
        .cornerRadius(3)
    }
    .padding(horizontal: 12, vertical: 8)
    .background(Color.srgb(red: 0.16, green: 0.20, blue: 0.28))
    .cornerRadius(8)
    .id("b2-msg-tail")
  }
}

private struct B2ChatRootView: View {
  let controller: ListController
  let streamModel: B2StreamModel
  let tracker: B2Tracker

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      ObservedSubtree(id: "b2-sidebar-subtree") {
        B2SidebarView(tracker: tracker)
      }
      List(count: 3_000, controller: controller, estimatedRowHeight: 72.0, overscan: 4) { index in
        let _ = tracker.recordRow()
        if index == 2_999 {
          ObservedSubtree(id: "b2-row-tail") {
            B2TailRowView(model: streamModel)
          }
        } else {
          ObservedSubtree(id: "b2-row-\(index)") {
            B2StaticRowView(index: index)
          }
        }
      }
      .frame(width: 1_220, height: 900)
      .id("b2-list")
    }
    .frame(width: 1_440, height: 900)
    .background(Color.srgb(red: 0.07, green: 0.08, blue: 0.11))
    .id("b2-root")
  }
}

// MARK: - B3: Large Variable-Height List (100,000 & 1,000,000 Rows)

@AppActor
private final class B3Tracker {
  var realizedInPass = 0
}

private struct B3VariableListView: View {
  let count: Int
  let controller: ListController
  let tracker: B3Tracker

  var body: some View {
    List(count: count, controller: controller, estimatedRowHeight: 52.0, overscan: 4) { index in
      tracker.realizedInPass += 1
      let rowH = Float(32 + (index % 5) * 12)
      let rowBg =
        index.isMultiple(of: 2)
        ? Color.srgb(red: 0.12, green: 0.14, blue: 0.19)
        : Color.srgb(red: 0.15, green: 0.17, blue: 0.23)
      let accent = Color.srgb(
        red: 0.25 + 0.12 * Float(index % 5),
        green: 0.56,
        blue: 0.90 - 0.08 * Float(index % 5)
      )
      return HStack(alignment: .center, spacing: 10) {
        Box()
          .frame(width: 4, height: rowH - 12)
          .background(accent)
          .cornerRadius(2)
        Text("Row \(index)")
          .fontSize(13)
          .foregroundStyle(Color.srgb(red: 0.90, green: 0.93, blue: 0.97))
        Spacer()
        Text("\(Int(rowH))px")
          .fontSize(11)
          .foregroundStyle(Color.srgb(red: 0.62, green: 0.70, blue: 0.82))
      }
      .padding(horizontal: 12, vertical: 6)
      .frame(height: rowH)
      .background(rowBg)
      .cornerRadius(6)
      .id("b3-row-\(index)")
    }
    .frame(width: 1_280, height: 800)
    .background(Color.srgb(red: 0.07, green: 0.08, blue: 0.11))
    .id("b3-list")
  }
}

// MARK: - Runners

internal enum CommitWorkloads {
  @AppActor
  static func runB1(
    benchID: String,
    groupCount: Int,
    itemsPerGroup: Int,
    measuredCommits: Int
  ) async -> BenchReport {
    let (groups, evalCounter, host) = await makeB1Host(
      groupCount: groupCount,
      itemsPerGroup: itemsPerGroup
    )
    let dt = 1.0 / 120.0
    var step = 0
    _ = await host.commit(at: 0.0)

    for _ in 0..<10 {
      let g = step % groupCount
      let r = (step / groupCount) % itemsPerGroup
      step += 1
      groups[g].items[r].count += 1
      _ = await host.commit(at: Double(step) * dt)
    }

    let evalsBefore = evalCounter.groupEvaluations
    let clock = ContinuousClock()
    var samplesMs: [Double] = []
    samplesMs.reserveCapacity(measuredCommits)
    var checksum: UInt64 = 0

    for _ in 0..<measuredCommits {
      let g = step % groupCount
      let r = (step / groupCount) % itemsPerGroup
      step += 1
      let t0 = clock.now
      groups[g].items[r].count += 1
      let commitID = await host.commit(at: Double(step) * dt)
      samplesMs.append(durationMs(t0.duration(to: clock.now)))
      checksum ^= commitID
    }
    consumeChecksum(checksum)

    let evalsDelta = evalCounter.groupEvaluations - evalsBefore
    let totalCards = groupCount * itemsPerGroup
    return BenchReport.fromStats(
      bench: benchID,
      stats: LatencyStats.compute(from: samplesMs),
      totalFrames: measuredCommits,
      realizedNodes: host.session.liveLayoutNodeCount,
      rssMiB: MemoryMetrics.physFootprintMiB(),
      notes: "cards=\(totalCards),groups=\(groupCount),group_evals=\(evalsDelta)"
    )
  }

  @AppActor
  static func runB2() async -> BenchReport {
    let controller = ListController(
      count: 3_000,
      estimatedRowHeight: 72.0,
      viewportExtent: 900.0,
      overscan: 4
    )
    _ = controller.scrollTo(rowIndex: 2_999, anchor: .bottom)

    let streamModel = B2StreamModel()
    let tracker = B2Tracker()
    let host = await SerenaAppHost.start(
      root: B2ChatRootView(controller: controller, streamModel: streamModel, tracker: tracker),
      width: 1_440,
      height: 900,
      scale: 2.0,
      theme: .dark,
      preferNativeWebGPU: true
    )
    await assertMetalGPU(session: host.session)

    let dt = 1.0 / 120.0
    var step = 0
    _ = await host.commit(at: 0.0)
    for _ in 0..<30 {
      step += 1
      streamModel.revision += 1
      _ = await host.commit(at: Double(step) * dt)
    }

    let measuredFrames = 240
    let clock = ContinuousClock()
    var samplesMs: [Double] = []
    samplesMs.reserveCapacity(measuredFrames)
    var maxRealizedRows = 0
    var checksum: UInt64 = 0

    for _ in 0..<measuredFrames {
      step += 1
      tracker.realizedInPass = 0
      let t0 = clock.now
      streamModel.revision += 1
      let commitID = await host.commit(at: Double(step) * dt)
      samplesMs.append(durationMs(t0.duration(to: clock.now)))
      maxRealizedRows = max(maxRealizedRows, tracker.realizedInPass)
      checksum ^= commitID
    }
    consumeChecksum(checksum)
    precondition(
      tracker.sidebarEvaluations == 1,
      "Cached sidebar unexpectedly re-evaluated (\(tracker.sidebarEvaluations) times)"
    )

    return BenchReport.fromStats(
      bench: "b2",
      stats: LatencyStats.compute(from: samplesMs),
      totalFrames: measuredFrames,
      realizedNodes: maxRealizedRows,
      rssMiB: MemoryMetrics.physFootprintMiB(),
      notes: "sidebar_evals=\(tracker.sidebarEvaluations),rows=3000"
    )
  }

  @AppActor
  static func runB3(benchID: String, rowCount: Int) async -> BenchReport {
    let controller = makeB3Controller(rowCount: rowCount)
    let tracker = B3Tracker()
    let host = await SerenaAppHost.start(
      root: B3VariableListView(count: rowCount, controller: controller, tracker: tracker),
      width: 1_280,
      height: 800,
      scale: 2.0,
      theme: .dark,
      preferNativeWebGPU: true
    )
    await assertMetalGPU(session: host.session)

    let jumpTargets = [
      0, rowCount / 2, (3 * rowCount) / 4, rowCount / 4, (9 * rowCount) / 10,
      rowCount / 8, (5 * rowCount) / 8, (7 * rowCount) / 8, (7 * rowCount) / 20, rowCount - 20,
    ]
    let dt = 1.0 / 120.0
    var step = 0
    _ = await host.commit(at: 0.0)
    for w in 0..<5 {
      step += 1
      _ = controller.scrollTo(rowIndex: jumpTargets[w % jumpTargets.count], anchor: .top)
      _ = await host.commit(at: Double(step) * dt)
    }

    let measuredJumps = 40
    let clock = ContinuousClock()
    var samplesMs: [Double] = []
    samplesMs.reserveCapacity(measuredJumps)
    var maxRealizedRows = 0
    var peakRssMiB = MemoryMetrics.physFootprintMiB()
    var checksum: UInt64 = 0

    for j in 0..<measuredJumps {
      step += 1
      tracker.realizedInPass = 0
      let t0 = clock.now
      _ = controller.scrollTo(rowIndex: jumpTargets[j % jumpTargets.count], anchor: .top)
      let commitID = await host.commit(at: Double(step) * dt)
      samplesMs.append(durationMs(t0.duration(to: clock.now)))
      maxRealizedRows = max(maxRealizedRows, tracker.realizedInPass)
      peakRssMiB = max(peakRssMiB, MemoryMetrics.physFootprintMiB())
      checksum ^= commitID ^ UInt64(tracker.realizedInPass)
    }
    consumeChecksum(checksum)

    return BenchReport.fromStats(
      bench: benchID,
      stats: LatencyStats.compute(from: samplesMs),
      totalFrames: measuredJumps,
      realizedNodes: maxRealizedRows,
      rssMiB: peakRssMiB,
      notes: "rows=\(rowCount),measured_heights=\(controller.index.measuredCount)"
    )
  }

  @AppActor
  private static func makeB1Host(
    groupCount: Int,
    itemsPerGroup: Int
  ) async -> ([B1GroupModel], B1EvalCounter, SerenaAppHost<B1RootView>) {
    var groups: [B1GroupModel] = []
    groups.reserveCapacity(groupCount)
    for g in 0..<groupCount {
      var items: [B1ItemModel] = []
      items.reserveCapacity(itemsPerGroup)
      for r in 0..<itemsPerGroup {
        items.append(B1ItemModel(id: g * itemsPerGroup + r, title: "Card \(g)-\(r)"))
      }
      groups.append(B1GroupModel(id: g, items: items))
    }

    let evalCounter = B1EvalCounter()
    let host = await SerenaAppHost.start(
      root: B1RootView(groups: groups, evalCounter: evalCounter),
      width: 1_440,
      height: 900,
      scale: 2.0,
      theme: .dark,
      preferNativeWebGPU: true
    )
    await assertMetalGPU(session: host.session)
    return (groups, evalCounter, host)
  }

  @AppActor
  private static func makeB3Controller(rowCount: Int) -> ListController {
    let controller = ListController(
      count: rowCount,
      estimatedRowHeight: 52.0,
      viewportExtent: 800.0,
      overscan: 4
    )
    for idx in 0..<rowCount {
      _ = controller.index.updateMeasuredHeight(at: idx, height: Double(32 + (idx % 5) * 12))
    }
    _ = controller.scrollTo(rowIndex: 0, anchor: .top)
    return controller
  }
}
