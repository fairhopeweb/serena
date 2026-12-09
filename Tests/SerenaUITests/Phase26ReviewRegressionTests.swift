import Observation
import SerenaA11y
import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRef
import SerenaRuntime
import Synchronization
import Testing
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Adversarial & Regression Fixtures

private struct AdversarialDuplicateSchedule: TimelineSchedule {
  struct Entries: Sequence, Sendable {
    struct Iterator: IteratorProtocol, Sendable {
      let fixedDate: Date
      mutating func next() -> Date? { fixedDate }
    }
    let fixedDate: Date
    func makeIterator() -> Iterator { Iterator(fixedDate: fixedDate) }
  }

  let fixedDate: Date

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
    _ = startDate
    _ = mode
    return Entries(fixedDate: fixedDate)
  }
}

private struct AdversarialNaNSchedule: TimelineSchedule {
  struct Entries: Sequence, Sendable {
    struct Iterator: IteratorProtocol, Sendable {
      mutating func next() -> Date? { Date(timeIntervalSinceReferenceDate: .nan) }
    }
    func makeIterator() -> Iterator { Iterator() }
  }

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
    _ = startDate
    _ = mode
    return Entries()
  }
}

private struct AdversarialPastStreamSchedule: TimelineSchedule {
  struct Entries: Sequence, Sendable {
    struct Iterator: IteratorProtocol, Sendable {
      var cursor: Double = Date.distantPast.timeIntervalSinceReferenceDate
      mutating func next() -> Date? {
        cursor += 1.0
        return Date(timeIntervalSinceReferenceDate: cursor)
      }
    }
    func makeIterator() -> Iterator { Iterator() }
  }

  func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
    _ = startDate
    _ = mode
    return Entries()
  }
}

@AppActor
@Observable
private final class PercentRebuildModel {
  var tick = 0
}

private struct PercentViewThatFitsHost: View {
  let model: PercentRebuildModel
  let parentWidth: Float
  let fraction: Float

  var body: some View {
    VStack(alignment: .leading) {
      ViewThatFits(in: .horizontal) {
        Box().frame(width: 260, height: 20).id("pct-wide")
        Box().frame(width: 180, height: 20).id("pct-medium")
        Box().frame(width: 90, height: 20).id("pct-compact")
      }
      .frame(width: .percent(fraction))
      .id("pct-vtf")
      Text("t:\(model.tick)")
    }
    .frame(width: parentWidth, height: 100)
  }
}

private struct PercentCustomLayoutHost: View {
  let model: PercentRebuildModel

  var body: some View {
    VStack(alignment: .leading) {
      VStackLayout(alignment: .trailing, spacing: 4) {
        Box().frame(width: 60, height: 20).id("pct-ly-child")
      }
      .frame(width: .percent(0.5))
      .id("pct-ly")
      Text("t:\(model.tick)")
    }
    .frame(width: 400, height: 100)
  }
}

private struct StretchAxisLayoutHost: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 0) {
        VStackLayout(alignment: .leading, spacing: 0) {
          Box().frame(width: 50, height: 20).id("row-ly-child")
        }
        .alignSelf(.stretch)
        .id("row-ly")
      }
      .frame(width: 300, height: 80)

      VStack(alignment: .leading, spacing: 0) {
        Box().frame(width: 100, height: 40)
        HStackLayout(alignment: .center, spacing: 0) {
          Box().frame(width: 70, height: 20).id("col-ly-child")
        }
        .flexGrow(1)
        .id("col-ly")
      }
      .frame(width: 300, height: 120)
    }
  }
}

private struct GridBlocker4Host: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      // 1-column Grid with flexible content + full-width Divider.
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
        GridRow {
          Color.blue.frame(height: 20).id("g1-flex")
        }
        Divider().id("g1-div")
      }
      .alignSelf(.stretch)
      .id("g1-root")

      // Multi-column Grid mixing a flexible cell and an unsized cell in the same column.
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
        GridRow {
          Box().frame(width: 60, height: 20).id("g2-fixed")
          Color.blue.frame(height: 20).id("g2-flex")
        }
        GridRow {
          Box().frame(width: 60, height: 12).id("g2-r1c0")
          Color.red.frame(height: 12).gridCellUnsizedAxes(.horizontal).id("g2-unsized")
        }
      }
      .alignSelf(.stretch)
      .id("g2-root")
    }
    .frame(width: 240, height: 200)
  }
}

private struct GridMaxSpanHost: View {
  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 4) {
      GridRow {
        Box().frame(width: 40, height: 20).gridCellColumns(Int.max).id("max-span")
      }
      GridRow {
        Box().frame(width: 40, height: 20).gridCellColumns(-5).id("neg-span")
      }
    }
  }
}

// MARK: - Regression Test Suite

@Suite("Phase 26A Review Blocker Regressions")
struct Phase26ReviewRegressionTests {
  // MARK: - Blocker 1 & Suggestion 5 (TimelineView)

  @Test("Blocker 1: Periodic/Explicit schedules sanitize edge intervals, .distantPast, & NaN/sort")
  func timelineScheduleSanitizationAndSorting() throws {
    let now = Date.now

    // Sub-ULP, zero, negative, NaN, and infinity intervals sanitize safely (>= 0.001).
    #expect(PeriodicTimelineSchedule(from: now, by: 1e-12).interval == 0.001)
    #expect(PeriodicTimelineSchedule(from: now, by: 0).interval == 1.0)
    #expect(PeriodicTimelineSchedule(from: now, by: -5).interval == 1.0)
    #expect(PeriodicTimelineSchedule(from: now, by: .nan).interval == 1.0)
    #expect(PeriodicTimelineSchedule(from: now, by: .infinity).interval == 1.0)

    // .greatestFiniteMagnitude terminates cleanly in <= 2 finite steps (no infinite loop / inf).
    let huge = PeriodicTimelineSchedule(from: now, by: .greatestFiniteMagnitude)
    let hugeEntries = Array(huge.entries(from: now, mode: .normal).prefix(5))
    #expect((1...2).contains(hugeEntries.count))
    #expect(hugeEntries.first == now)
    #expect(hugeEntries.allSatisfy { $0.timeIntervalSinceReferenceDate.isFinite })

    // .distantPast and -.greatestFiniteMagnitude produce finite aligned/fallback entries.
    let distantPast = PeriodicTimelineSchedule(from: .distantPast, by: 0.01)
    let pastPair = Array(distantPast.entries(from: now, mode: .normal).prefix(2))
    #expect(pastPair.count == 2)
    #expect(pastPair[0].timeIntervalSinceReferenceDate.isFinite)
    #expect(pastPair[1] > pastPair[0])

    let extremePast = PeriodicTimelineSchedule(
      from: Date(timeIntervalSinceReferenceDate: -.greatestFiniteMagnitude),
      by: 0.001
    )
    var extremeIter = extremePast.entries(from: now, mode: .normal).makeIterator()
    let extremeFirst = extremeIter.next()
    #expect(extremeFirst == now)

    // ExplicitTimelineSchedule filters non-finite dates and sorts unsorted dates ascending.
    let d1 = now.addingTimeInterval(1)
    let d2 = now.addingTimeInterval(2)
    let d3 = now.addingTimeInterval(3)
    let nanDate = Date(timeIntervalSinceReferenceDate: .nan)
    let infDate = Date(timeIntervalSinceReferenceDate: .infinity)
    let explicit = ExplicitTimelineSchedule([d3, nanDate, d1, infDate, d2])
    #expect(explicit.entries(from: now, mode: .normal) == [d1, d2, d3])
  }

  @Test("Blocker 1: Unpausing .animation avoids stale burst and adversarial schedules never hang")
  @AppActor
  func timelineUnpauseNoBurstAndAdversarialSchedulesBail() async throws {
    // 1. Mount paused, wait 80ms, then unpause -> no stale ticks replayed before unpause time.
    let animModel = Phase26TimelineModel()
    animModel.paused = true
    let animHost = await SerenaAppHost.start(
      root: Phase26AnimationTimelineHost(model: animModel),
      width: 200,
      height: 60
    )
    _ = await animHost.commit(at: 0.0)
    try? await Task.sleep(for: .milliseconds(80))
    let unpauseTime = Date.now
    animModel.paused = false
    _ = await animHost.commit(at: 0.08)
    let tickedAfterUnpause = await commitUntil(host: animHost) {
      animModel.recordedDates.count >= 2
    }
    #expect(tickedAfterUnpause)
    let secondDate = animModel.recordedDates[1]
    #expect(secondDate >= unpauseTime.addingTimeInterval(-0.02))
    animHost.cancelAllLifecycleTasks()

    // 2. Adversarial duplicate, NaN, and infinite-past schedules bail cleanly with zero hang.
    let dupHost = await SerenaAppHost.start(
      root: TimelineView(AdversarialDuplicateSchedule(fixedDate: .distantPast)) { ctx in
        Text("\(ctx.date.timeIntervalSinceReferenceDate)")
      },
      width: 160,
      height: 40
    )
    _ = await dupHost.commit(at: 0.0)
    let dupExited = await commitUntil(host: dupHost) { dupHost.activeLifecycleTaskCount == 0 }
    #expect(dupExited)

    let nanHost = await SerenaAppHost.start(
      root: TimelineView(AdversarialNaNSchedule()) { ctx in
        Text("\(ctx.date.timeIntervalSinceReferenceDate)")
      },
      width: 160,
      height: 40
    )
    _ = await nanHost.commit(at: 0.0)
    let nanExited = await commitUntil(host: nanHost) { nanHost.activeLifecycleTaskCount == 0 }
    #expect(nanExited)

    let pastHost = await SerenaAppHost.start(
      root: TimelineView(AdversarialPastStreamSchedule()) { ctx in
        Text("\(ctx.date.timeIntervalSinceReferenceDate)")
      },
      width: 160,
      height: 40
    )
    _ = await pastHost.commit(at: 0.0)
    let pastExited = await commitUntil(host: pastHost) { pastHost.activeLifecycleTaskCount == 0 }
    #expect(pastExited)
  }

  // MARK: - Blocker 2 & Suggestion 2 (ViewThatFits & LayoutView)

  @Test("Blocker 2: .percent avoids double-scaling across rebuilds and converges in narrow parents")
  @AppActor
  func percentBoundsNoDoubleScalingAndParentAxisStretch() async throws {
    // 1. ViewThatFits with .percent(0.5) inside 400px parent stays 200px across rebuilds.
    let vtfModel = PercentRebuildModel()
    let vtfHost = await SerenaAppHost.start(
      root: PercentViewThatFitsHost(model: vtfModel, parentWidth: 400, fraction: 0.5),
      width: 800,
      height: 300
    )
    _ = await vtfHost.commit(at: 0.0)
    _ = await vtfHost.commit(at: 0.016)
    #expect(vtfHost.needsCommit == false)
    #expect(vtfHost.layoutRect(forKey: "pct-medium") != nil)
    let vtfRect1 = try #require(vtfHost.layoutRect(forKey: "pct-vtf"))
    #expect(abs(vtfRect1.width - 200) < 0.5)

    // Subsequent rebuild must NOT double-scale 0.5 * 200 = 100!
    vtfModel.tick += 1
    _ = await vtfHost.commit(at: 0.032)
    #expect(vtfHost.needsCommit == false)
    #expect(vtfHost.layoutRect(forKey: "pct-medium") != nil)
    let vtfRect2 = try #require(vtfHost.layoutRect(forKey: "pct-vtf"))
    #expect(abs(vtfRect2.width - 200) < 0.5)

    // 2. ViewThatFits with .percent(1.0) inside a narrower 150px parent converges to compact.
    let narrowModel = PercentRebuildModel()
    let narrowHost = await SerenaAppHost.start(
      root: PercentViewThatFitsHost(model: narrowModel, parentWidth: 150, fraction: 1.0),
      width: 800,
      height: 300
    )
    _ = await narrowHost.commit(at: 0.0)
    #expect(narrowHost.needsCommit == true)
    _ = await narrowHost.commit(at: 0.016)
    #expect(narrowHost.needsCommit == false)
    #expect(narrowHost.layoutRect(forKey: "pct-compact") != nil)

    // 3. Custom Layout with .percent(0.5) inside 400px parent aligns child trailing at 200px.
    let lyModel = PercentRebuildModel()
    let lyHost = await SerenaAppHost.start(
      root: PercentCustomLayoutHost(model: lyModel),
      width: 800,
      height: 300
    )
    _ = await lyHost.commit(at: 0.0)
    _ = await lyHost.commit(at: 0.016)
    #expect(lyHost.needsCommit == false)
    let lyChild1 = try #require(lyHost.layoutRect(forKey: "pct-ly-child"))
    #expect(abs((lyChild1.x + lyChild1.width) - 200) < 0.5)

    lyModel.tick += 1
    _ = await lyHost.commit(at: 0.032)
    #expect(lyHost.needsCommit == false)
    let lyChild2 = try #require(lyHost.layoutRect(forKey: "pct-ly-child"))
    #expect(abs((lyChild2.x + lyChild2.width) - 200) < 0.5)
  }

  @Test("Blocker 2 & Suggestion 2: LayoutView parentStackAxis stretch and mutable stack spacing")
  @AppActor
  func layoutViewParentStackAxisAndMutableSpacingSanitization() async throws {
    let host = await SerenaAppHost.start(root: StretchAxisLayoutHost(), width: 400, height: 300)
    _ = await host.commit(at: 0.0)
    _ = await host.commit(at: 0.016)
    #expect(host.needsCommit == false)

    // .alignSelf(.stretch) inside HStack stretches height to 80 while keeping tight width 50.
    let rowLy = try #require(host.layoutRect(forKey: "row-ly"))
    #expect(abs(rowLy.width - 50) < 0.5)
    #expect(abs(rowLy.height - 80) < 0.5)

    // .flexGrow(1) inside VStack grows height to 80 (120 - 40) while keeping tight width 70.
    let colLy = try #require(host.layoutRect(forKey: "col-ly"))
    #expect(abs(colLy.width - 70) < 0.5)
    #expect(abs(colLy.height - 80) < 0.5)

    // Mutating HStackLayout/VStackLayout spacing to negative or NaN after init clamps to 0.
    var hLayout = HStackLayout(spacing: 8)
    hLayout.spacing = -12
    var vLayout = VStackLayout(spacing: 8)
    vLayout.spacing = .nan
    let mutHost = await SerenaAppHost.start(
      root: VStack(alignment: .leading) {
        hLayout {
          Box().frame(width: 30, height: 20).id("mh-0")
          Box().frame(width: 30, height: 20).id("mh-1")
        }
        vLayout {
          Box().frame(width: 30, height: 20).id("mv-0")
          Box().frame(width: 30, height: 20).id("mv-1")
        }
      },
      width: 200,
      height: 200
    )
    _ = await mutHost.commit(at: 0.0)
    let mh0 = try #require(mutHost.layoutRect(forKey: "mh-0"))
    let mh1 = try #require(mutHost.layoutRect(forKey: "mh-1"))
    let mv0 = try #require(mutHost.layoutRect(forKey: "mv-0"))
    let mv1 = try #require(mutHost.layoutRect(forKey: "mv-1"))
    #expect(abs(mh1.x - (mh0.x + mh0.width)) < 0.5)
    #expect(abs(mv1.y - (mv0.y + mv0.height)) < 0.5)
  }

  // MARK: - Blocker 3 & Suggestion 4 (AsyncImage)

  @Test("Blocker 3 & Suggestion 4: monotonic loader IDs, bounded urlKeys, data: URIs, & nil idle")
  @AppActor
  func asyncImageCoalescerBoundsDataURIsAndLoaderIsolation() async throws {
    let pngA = makeSolidPNGBytes(width: 4, height: 4, rgba: (255, 0, 0, 255))
    let pngB = makeSolidPNGBytes(width: 6, height: 6, rgba: (0, 0, 255, 255))
    let sharedCache = ImageCache()
    let sharedURL = try #require(URL(string: "mock://aba/same.png"))

    // 1. New loader on same ImageCache & URL must never inherit prior loader's urlKeys entry.
    var firstID: UInt64 = 0
    do {
      let loader1 = AsyncImageLoader { _ in pngA }
      firstID = loader1.identity
      let res1 = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
        url: sharedURL,
        loader: loader1,
        cache: sharedCache
      )
      #expect(res1.framebuffer.width == 4)
    }
    let loader2 = AsyncImageLoader { _ in pngB }
    #expect(loader2.identity > firstID)
    let res2 = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
      url: sharedURL,
      loader: loader2,
      cache: sharedCache
    )
    #expect(res2.framebuffer.width == 6)

    // 2. data: URIs (percent-encoded SVG & percent-encoded base64) decode cleanly & skip urlKeys.
    let dataCache = ImageCache()
    let svgString =
      "data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%20"
      + "width%3D%2212%22%20height%3D%228%22%3E%3Crect%20width%3D%2212%22%20height%3D%228%22%20"
      + "fill%3D%22%23ff0000%22%2F%3E%3C%2Fsvg%3E"
    let svgURI = try #require(URL(string: svgString))
    let svgRes = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
      url: svgURI,
      loader: .default,
      cache: dataCache
    )
    #expect(svgRes.framebuffer.width == 12 && svgRes.framebuffer.height == 8)

    let rawBase64 = Data(pngA).base64EncodedString()
    let pctBase64 =
      rawBase64
      .replacing("+", with: "%2B")
      .replacing("/", with: "%2F")
      .replacing("=", with: "%3D")
    let pctBase64URI = try #require(URL(string: "data:image/png;base64,\(pctBase64)"))
    let b64Res = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
      url: pctBase64URI,
      loader: .default,
      cache: dataCache
    )
    #expect(b64Res.framebuffer.width == 4 && b64Res.framebuffer.height == 4)
    #expect(AsyncImageFetchCoalescer.shared.cachedURLKeyCount(for: dataCache) == 0)

    // 3. Loading > 512 unique URLs bounds urlKeys to <= maxURLKeysPerCache (512).
    let boundedCache = ImageCache()
    let fastLoader = AsyncImageLoader { _ in pngA }
    for i in 0..<560 {
      let url = try #require(URL(string: "mock://bounded/\(i).png"))
      _ = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
        url: url,
        loader: fastLoader,
        cache: boundedCache
      )
    }
    #expect(
      AsyncImageFetchCoalescer.shared.cachedURLKeyCount(for: boundedCache)
        <= AsyncImageFetchCoalescer.maxURLKeysPerCache
    )

    // 4. AsyncImage(url: nil) does not dirty host with a redundant .empty state write on mount.
    let nilHost = await SerenaAppHost.start(root: AsyncImage(url: nil), width: 120, height: 80)
    _ = await nilHost.commit(at: 0.0)
    try? await Task.sleep(for: .milliseconds(20))
    #expect(nilHost.needsCommit == false)
  }

  // MARK: - Blocker 4 & Suggestion 1 (DeclarativeGrid)

  @Test("Blocker 4 & Suggestion 1: flexible columns with unsized/Divider expand & Int.max clamps")
  @AppActor
  func gridFlexibleWithUnsizedAndClampedColumnSpan() async throws {
    let host = await SerenaAppHost.start(root: GridBlocker4Host(), width: 400, height: 300)
    _ = await host.commit(at: 0.0)

    // 1-column Grid with flexible Color + full-width Divider expands both to 240pt.
    let g1Flex = try #require(host.layoutRect(forKey: "g1-flex"))
    let g1Div = try #require(host.layoutRect(forKey: "g1-div"))
    #expect(abs(g1Flex.width - 240) < 0.5)
    #expect(abs(g1Div.width - 240) < 0.5)

    // 2-column Grid: fixed 60pt Col 0 + flexible/unsized Col 1 -> Col 1 expands to 170pt.
    let g2Fixed = try #require(host.layoutRect(forKey: "g2-fixed"))
    let g2Flex = try #require(host.layoutRect(forKey: "g2-flex"))
    let g2Unsized = try #require(host.layoutRect(forKey: "g2-unsized"))
    #expect(abs(g2Fixed.width - 60) < 0.5)
    #expect(abs(g2Flex.width - 170) < 0.5)
    #expect(abs(g2Unsized.width - 170) < 0.5)

    // .gridCellColumns(Int.max) and negative spans clamp safely without trapping.
    let spanHost = await SerenaAppHost.start(root: GridMaxSpanHost(), width: 300, height: 100)
    _ = await spanHost.commit(at: 0.0)
    let maxSpan = try #require(spanHost.layoutRect(forKey: "max-span"))
    let negSpan = try #require(spanHost.layoutRect(forKey: "neg-span"))
    #expect(maxSpan.width >= 40 && negSpan.width >= 40)
  }
}
