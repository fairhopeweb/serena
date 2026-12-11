import SerenaA11y
import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private enum Phase26SampleError: Error, Sendable, Equatable {
  case networkDown
}

@Suite("Phase 26A — Grid, ViewThatFits, Custom Layout, TimelineView, & AsyncImage")
struct Phase26AdvancedLayoutAndMediaTests {
  init() { ensureTestGPUBackendRegistered() }

  // MARK: - Grid & GridRow

  @Test("Grid aligns columns across rows, spans .gridCellColumns, full-width Divider, and guides")
  @AppActor
  func gridCrossRowAlignmentSpansAndGuides() async throws {
    let host = await SerenaAppHost.start(root: Phase26GridBasicView(), width: 500, height: 300)
    _ = await host.commit(at: 0.0)

    let r0c0 = try #require(host.layoutRect(forKey: "r0c0"))
    let r0c1 = try #require(host.layoutRect(forKey: "r0c1"))
    let r0c2 = try #require(host.layoutRect(forKey: "r0c2"))
    let divider = try #require(host.layoutRect(forKey: "full-divider"))
    let r2c0 = try #require(host.layoutRect(forKey: "r2c0"))
    let r2c1 = try #require(host.layoutRect(forKey: "r2c1"))
    let r2c2 = try #require(host.layoutRect(forKey: "r2c2"))
    let r3span = try #require(host.layoutRect(forKey: "r3span"))
    let r3c2 = try #require(host.layoutRect(forKey: "r3c2"))

    // Col 0 starts at 90, Col 1 at 50, gap 10 -> spanned 150.
    // r3span is 170 (> 150) -> deficit 20 split (+10 each) -> Col 0 = 100, Col 1 = 60, Col 2 = 30.
    let expectedTotalW: Float = 100 + 10 + 60 + 10 + 30  // 210

    #expect(abs(r0c2.x - 180) < 0.5 && abs(r2c2.x - 180) < 0.5 && abs(r3c2.x - 180) < 0.5)
    #expect(abs((r0c0.x + r0c0.width) - 100) < 0.5 && abs((r2c0.x + r2c0.width) - 100) < 0.5)
    #expect(abs(r0c0.x - 60) < 0.5)
    #expect(abs(divider.x - 0) < 0.5 && abs(divider.width - expectedTotalW) < 0.5)
    #expect(abs(divider.height - 1) < 0.5)
    #expect(abs((r2c1.y + r2c1.height) - (r2c0.y + r2c0.height)) < 0.5 && r2c1.y > r2c0.y)
    #expect(abs(r0c1.x - 110) < 0.5 && abs(r2c1.x - 110) < 0.5)
    #expect(abs(r3span.x - 0) < 0.5 && abs(r3span.width - 170) < 0.5)
  }

  @Test("Grid respects .gridCellUnsizedAxes on horizontal & vertical axes and pads short rows")
  @AppActor
  func gridUnsizedAxesAndShortRows() async throws {
    let host = await SerenaAppHost.start(root: Phase26GridUnsizedView(), width: 500, height: 300)
    _ = await host.commit(at: 0.0)

    let sizedC0 = try #require(host.layoutRect(forKey: "sized-c0"))
    let sizedC1 = try #require(host.layoutRect(forKey: "sized-c1"))
    let unsizedH = try #require(host.layoutRect(forKey: "unsized-h"))
    let unsizedV = try #require(host.layoutRect(forKey: "unsized-v"))
    let shortRowC0 = try #require(host.layoutRect(forKey: "short-row-c0"))

    // Col 0 width is determined by sized-c0 (60), NOT expanded by flexible Color unsized-h.
    #expect(abs(sizedC0.width - 60) < 0.5)
    #expect(abs(unsizedH.width - 60) < 0.5)
    #expect(abs(sizedC1.x - (60 + 12)) < 0.5)

    // Row 1 height is determined by unsized-h (10), NOT expanded by flexible Color unsized-v.
    #expect(abs(unsizedH.height - 10) < 0.5)
    #expect(abs(unsizedV.height - 10) < 0.5)
    #expect(abs(unsizedV.x - 72) < 0.5)

    // Short row still aligns in Col 0 below Row 1.
    #expect(abs(shortRowC0.x - 0) < 0.5)
    #expect(shortRowC0.y > unsizedH.y)

    // Empty Grid lowers cleanly without crashing.
    let emptyHost = await SerenaAppHost.start(root: Grid {}, width: 200, height: 100)
    _ = await emptyHost.commit(at: 0.0)
    #expect(emptyHost.lowerDescriptor().children.isEmpty)
  }

  // MARK: - ViewThatFits

  @Test("ViewThatFits selects first fitting candidate, falls back to last, and converges in parent")
  @AppActor
  func viewThatFitsSelectionFallbackAndConvergence() async throws {
    // Wide viewport (320px): picks first candidate (248px <= 320px), others never mount.
    let wideTracker = AppearTracker()
    let wideHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsHorizontalView(tracker: wideTracker),
      width: 320,
      height: 100
    )
    _ = await wideHost.commit(at: 0.0)
    #expect(wideHost.layoutRect(forKey: "vtf-wide") != nil)
    #expect(wideHost.layoutRect(forKey: "vtf-medium") == nil)
    #expect(wideHost.layoutRect(forKey: "vtf-compact") == nil)
    #expect(wideTracker.appearedKeys == ["vtf-wide"])

    // Narrow viewport (140px): skips 248px, picks 120px medium candidate.
    let mediumTracker = AppearTracker()
    let mediumHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsHorizontalView(tracker: mediumTracker),
      width: 140,
      height: 100
    )
    _ = await mediumHost.commit(at: 0.0)
    #expect(mediumHost.layoutRect(forKey: "vtf-wide") == nil)
    #expect(mediumHost.layoutRect(forKey: "vtf-medium") != nil)
    #expect(mediumTracker.appearedKeys == ["vtf-medium"])

    // Tiny viewport (50px): none fits -> falls back to last candidate (80px compact).
    let tinyTracker = AppearTracker()
    let tinyHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsHorizontalView(tracker: tinyTracker),
      width: 50,
      height: 100
    )
    _ = await tinyHost.commit(at: 0.0)
    #expect(tinyHost.layoutRect(forKey: "vtf-compact") != nil)
    #expect(tinyTracker.appearedKeys == ["vtf-compact"])

    // Parent-constrained container (150px in 800px viewport) converges immediately on Frame 0.
    let parentHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsParentConstrainedView(parentWidth: 150),
      width: 800,
      height: 600
    )
    _ = await parentHost.commit(at: 0.0)
    #expect(parentHost.needsCommit == false)
    #expect(parentHost.layoutRect(forKey: "parent-compact") != nil)
    #expect(parentHost.layoutRect(forKey: "parent-wide") == nil)
  }

  @Test("ViewThatFits honors axes (.horizontal vs .vertical) and handles empty content")
  @AppActor
  func viewThatFitsAxesAndEmpty() async throws {
    // 100x120 inside 150x50 fits .horizontal (100 <= 150), fails .vertical (120 > 50).
    let horizHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsAxesView(axes: .horizontal),
      width: 400,
      height: 200
    )
    _ = await horizHost.commit(at: 0.0)
    #expect(horizHost.layoutRect(forKey: "tall-narrow") != nil)
    #expect(horizHost.layoutRect(forKey: "short-compact") == nil)

    let vertHost = await SerenaAppHost.start(
      root: Phase26ViewThatFitsAxesView(axes: .vertical),
      width: 400,
      height: 200
    )
    _ = await vertHost.commit(at: 0.0)
    #expect(vertHost.layoutRect(forKey: "tall-narrow") == nil)
    #expect(vertHost.layoutRect(forKey: "short-compact") != nil)

    let emptyHost = await SerenaAppHost.start(root: ViewThatFits {}, width: 200, height: 100)
    _ = await emptyHost.commit(at: 0.0)
    #expect(emptyHost.lowerDescriptor().children.isEmpty)
  }

  // MARK: - Custom Layout & AnyLayout

  @Test("Custom FlowLayout wraps items, retains Cache across rebuilds, and RadialLayout centers")
  @AppActor
  func customLayoutFlowCacheAndRadialPlacement() async throws {
    let unspecified = ProposedViewSize.unspecified
    #expect(unspecified.replacingUnspecifiedDimensions() == SIMD2(10, 10))
    let partial = ProposedViewSize(width: 50, height: nil)
    #expect(partial.replacingUnspecifiedDimensions(by: SIMD2(1, 20)) == SIMD2(50, 20))
    #expect(ProposedViewSize.zero == ProposedViewSize(width: 0, height: 0))
    #expect(ProposedViewSize.infinity.width == .infinity)
    #expect(MemoryLayout<ProposedViewSize>.size <= 16)

    let model = Phase26LayoutModel()
    let counter = FlowCacheCounter()
    let host = await SerenaAppHost.start(
      root: Phase26FlowHostView(model: model, counter: counter),
      width: 400,
      height: 300
    )
    _ = await host.commit(at: 0.0)

    // 4 items of width 70 with spacing 8 in 180px -> 2 per row (70 + 8 + 70 = 148 <= 180).
    let f0 = try #require(host.layoutRect(forKey: "f0"))
    let f1 = try #require(host.layoutRect(forKey: "f1"))
    let f2 = try #require(host.layoutRect(forKey: "f2"))
    let f3 = try #require(host.layoutRect(forKey: "f3"))
    #expect(abs(f0.x - 0) < 0.5 && abs(f0.y - 0) < 0.5)
    #expect(abs(f1.x - 78) < 0.5 && abs(f1.y - 0) < 0.5)
    #expect(abs(f2.x - 0) < 0.5 && abs(f2.y - 32) < 0.5)
    #expect(abs(f3.x - 78) < 0.5 && abs(f3.y - 32) < 0.5)
    #expect(counter.makeCount.value == 1)
    #expect(counter.updateCount.value == 0)

    // Subsequent rebuild retains Cache (updateCache invoked, NOT makeCache again).
    model.tick += 1
    _ = await host.commit(at: 0.1)
    #expect(counter.makeCount.value == 1)
    #expect(counter.updateCount.value == 1)

    // Unmount and remount recreates Cache cleanly.
    model.showFlow = false
    _ = await host.commit(at: 0.2)
    model.showFlow = true
    _ = await host.commit(at: 0.3)
    #expect(counter.makeCount.value == 2)

    // RadialLayout places 4 items with .center anchor symmetrically around center (90, 90).
    let radialHost = await SerenaAppHost.start(
      root: Phase26RadialLayout(radius: 70) {
        Box().frame(width: 20, height: 20).id("rad-top")
        Box().frame(width: 20, height: 20).id("rad-right")
        Box().frame(width: 20, height: 20).id("rad-bottom")
        Box().frame(width: 20, height: 20).id("rad-left")
      },
      width: 300,
      height: 300
    )
    _ = await radialHost.commit(at: 0.0)
    let top = try #require(radialHost.layoutRect(forKey: "rad-top"))
    let right = try #require(radialHost.layoutRect(forKey: "rad-right"))
    let bottom = try #require(radialHost.layoutRect(forKey: "rad-bottom"))
    let left = try #require(radialHost.layoutRect(forKey: "rad-left"))
    #expect(abs((top.x + top.width * 0.5) - 90) < 0.5)
    #expect(abs((top.y + top.height * 0.5) - 20) < 0.5)
    #expect(abs((right.x + right.width * 0.5) - 160) < 0.5)
    #expect(abs((bottom.y + bottom.height * 0.5) - 160) < 0.5)
    #expect(abs((left.x + left.width * 0.5) - 20) < 0.5)
  }

  @Test("AnyLayout switches cleanly between HStackLayout & VStackLayout and honors layoutPriority")
  @AppActor
  func anyLayoutSwitchAndPriority() async throws {
    let model = Phase26LayoutModel()
    let host = await SerenaAppHost.start(
      root: Phase26AnyLayoutSwitchView(model: model),
      width: 300,
      height: 200
    )
    _ = await host.commit(at: 0.0)

    let idABefore = try #require(host.nodeID(forKey: "any-a"))
    let aHoriz = try #require(host.layoutRect(forKey: "any-a"))
    let bHoriz = try #require(host.layoutRect(forKey: "any-b"))
    #expect(abs(aHoriz.x - 0) < 0.5)
    #expect(abs(bHoriz.x - 60) < 0.5)
    #expect(abs(aHoriz.y - bHoriz.y) < 0.5)

    // Switch dynamically to VStackLayout(spacing: 6) -> same NodeIDs, vertical arrangement.
    model.isCompact = true
    _ = await host.commit(at: 0.1)
    let idAAfter = try #require(host.nodeID(forKey: "any-a"))
    let aVert = try #require(host.layoutRect(forKey: "any-a"))
    let bVert = try #require(host.layoutRect(forKey: "any-b"))
    #expect(idABefore == idAAfter)
    #expect(abs(aVert.x - 0) < 0.5 && abs(bVert.x - 0) < 0.5)
    #expect(abs(aVert.y - 0) < 0.5 && abs(bVert.y - 26) < 0.5)

    // HStackLayout with Spacer and .layoutPriority distributes flexible width accurately.
    let stackHost = await SerenaAppHost.start(
      root: HStackLayout(alignment: .center, spacing: 10) {
        Box().frame(width: 40, height: 20).id("hs-left").layoutPriority(2)
        Spacer().id("hs-spacer")
        Box().frame(width: 60, height: 30).id("hs-right").layoutPriority(1)
      }
      .frame(width: 220, height: 40),
      width: 300,
      height: 100
    )
    _ = await stackHost.commit(at: 0.0)
    let left = try #require(stackHost.layoutRect(forKey: "hs-left"))
    let spacer = try #require(stackHost.layoutRect(forKey: "hs-spacer"))
    let right = try #require(stackHost.layoutRect(forKey: "hs-right"))
    #expect(abs(left.width - 40) < 0.5)
    #expect(abs(spacer.width - 100) < 0.5)
    #expect(abs(right.x - 160) < 0.5 && abs(right.width - 60) < 0.5)
  }
}

// MARK: - TimelineView & AsyncImage Tests

extension Phase26AdvancedLayoutAndMediaTests {
  @AppActor
  private func tick(_ host: SerenaAppHost<some View>, by step: Duration) async throws {
    // Register before advancing, then wait for the timeline's state write before committing.
    await host.clock.waitForWaiters(count: 1)
    try Task.checkCancellation()
    let (wakes, signal) = AsyncStream<Void>.makeStream()
    host.setOnWakeNeeded { signal.yield() }
    defer { host.setOnWakeNeeded(nil) }
    var iterator = wakes.makeAsyncIterator()
    host.clock.advance(by: step)
    _ = await iterator.next()
    try Task.checkCancellation()
    await host.commit()
  }

  @Test("TimelineView .periodic ticks cancel on unmount & deinit", .timeLimit(.minutes(1)))
  @AppActor
  func timelineViewPeriodicAndDeinitCancellation() async throws {
    let model = Phase26TimelineModel()
    let start = Date(timeIntervalSinceReferenceDate: 0)
    var host: SerenaAppHost<Phase26PeriodicTimelineHost>? = await SerenaAppHost.start(
      root: Phase26PeriodicTimelineHost(model: model, start: start, interval: 1),
      width: 240, height: 80
    )
    let clock = try #require(host?.clock)
    try await TimelineClock.$virtual.withValue(clock) {
      await host?.commit()
      for _ in 0..<2 { try await tick(try #require(host), by: .seconds(1)) }
      #expect(model.recordedDates.map(\.timeIntervalSinceReferenceDate) == [0, 1, 2])
      await clock.waitForWaiters(count: 1)
      model.mounted = false
      await host?.commit()
      #expect(host?.activeLifecycleTaskCount == 0)
      #expect(clock.waiterCount == 0)

      model.mounted = true
      await host?.commit()
      await clock.waitForWaiters(count: 1)
      #expect(host?.activeLifecycleTaskCount == 1)
    }
    weak let weakHost = host
    host = nil
    #expect(weakHost == nil)
    #expect(clock.waiterCount == 0)
  }

  @Test("TimelineView paused, reducedMotion, .explicit, & .everyMinute", .timeLimit(.minutes(1)))
  @AppActor
  func timelineViewAnimationPausedExplicitAndEveryMinute() async throws {
    let animModel = Phase26TimelineModel()
    animModel.paused = true
    let pausedHost = await SerenaAppHost.start(
      root: Phase26AnimationTimelineHost(model: animModel),
      width: 200, height: 60
    )
    await pausedHost.commit()
    let paused = await commitUntil(host: pausedHost) { pausedHost.activeLifecycleTaskCount == 0 }
    #expect(paused)
    #expect(animModel.recordedDates.count == 1)

    let reducedModel = Phase26TimelineModel()
    let reducedHost = await SerenaAppHost.start(
      root: Phase26AnimationTimelineHost(model: reducedModel),
      width: 200, height: 60, reducedMotion: true
    )
    await reducedHost.commit()
    #expect(reducedModel.recordedCadences.first == .seconds)
    let lowFreqStep = AnimationTimelineSchedule(minimumInterval: 0.01)
      .effectiveInterval(for: .lowFrequency)
    #expect(lowFreqStep >= 1.0)
    reducedHost.cancelAllLifecycleTasks()

    let now = Date(timeIntervalSinceReferenceDate: 0)
    let d1 = now.addingTimeInterval(1)
    let d2 = now.addingTimeInterval(3)
    #expect(ExplicitTimelineSchedule([d1, d2]).entries(from: now, mode: .normal) == [d1, d2])
    let expModel = Phase26TimelineModel()
    let expHost = await SerenaAppHost.start(
      root: Phase26ExplicitTimelineHost(model: expModel, dates: [d1, d2]), width: 200, height: 60
    )
    try await TimelineClock.$virtual.withValue(expHost.clock) {
      await expHost.commit()
      #expect(expModel.recordedDates == [now])
      try await tick(expHost, by: .seconds(1))
      #expect(expModel.recordedDates == [now, d1])
      #expect(expHost.activeLifecycleTaskCount == 1)
      try await tick(expHost, by: .seconds(2))
      #expect(expModel.recordedDates == [now, d1, d2])
      #expect(expHost.activeLifecycleTaskCount == 0)
    }

    let minuteSeq = EveryMinuteTimelineSchedule().entries(from: now, mode: .normal)
    let minuteDates = Array(minuteSeq.prefix(2))
    #expect(minuteDates.count == 2)
    #expect(abs(minuteDates[1].timeIntervalSince(minuteDates[0]) - 60.0) < 1e-6)
  }

  @Test("AsyncImage loads via custom loader and deduplicates concurrent ImageCache decodes")
  @AppActor
  func asyncImageLoadAndImageCacheDeduplication() async throws {
    let pngA = makeSolidPNGBytes(width: 8, height: 6, rgba: (255, 0, 0, 255))
    let urlA = try #require(URL(string: "mock://img/a.png"))

    let dupCache = ImageCache()
    let loadCalls = AtomicCounter()
    let gate = AsyncGate()
    let dupLoader = AsyncImageLoader { _ in
      loadCalls.increment()
      await gate.wait()
      return pngA
    }
    let dupHost = await SerenaAppHost.start(
      root: Phase26DuplicateAsyncImagesHost(url: urlA, loader: dupLoader, cache: dupCache),
      width: 300,
      height: 100
    )
    _ = await dupHost.commit(at: 0.0)
    #expect(dupHost.layoutRect(forKey: "dup-ph-1") != nil)
    #expect(dupHost.layoutRect(forKey: "dup-ph-2") != nil)
    try? await Task.sleep(for: .milliseconds(20))
    gate.release()
    let bothLoaded = await commitUntil(host: dupHost) {
      dupHost.layoutRect(forKey: "dup-img-1") != nil
        && dupHost.layoutRect(forKey: "dup-img-2") != nil
    }
    #expect(bothLoaded)
    #expect(loadCalls.value == 1)
    #expect(dupCache.stats.decodeCount == 1)

    // Verify AsyncImagePhase convenience accessors and single-arg default initializer.
    let emptyPhase = AsyncImagePhase.empty
    #expect(emptyPhase.image == nil && emptyPhase.error == nil)
    let failPhase = AsyncImagePhase.failure(Phase26SampleError.networkDown)
    #expect(failPhase.image == nil && failPhase.error != nil)
    let defaultView = AsyncImage(url: nil)
    let defaultHost = await SerenaAppHost.start(root: defaultView, width: 120, height: 80)
    _ = await defaultHost.commit(at: 0.0)
    #expect(!defaultHost.lowerDescriptor().children.isEmpty)
  }

  @Test("AsyncImage handles loader failure, cancels in-flight request on URL swap, and resets nil")
  @AppActor
  func asyncImageFailureURLSwapCancellationAndNilReset() async throws {
    let pngA = makeSolidPNGBytes(width: 8, height: 6, rgba: (255, 0, 0, 255))
    let pngB = makeSolidPNGBytes(width: 12, height: 10, rgba: (0, 255, 0, 255))
    let urlA = try #require(URL(string: "mock://img/slow-a.png"))
    let urlB = try #require(URL(string: "mock://img/fast-b.png"))
    let urlFail = try #require(URL(string: "mock://img/fail.png"))

    let swapCache = ImageCache()
    let slowGate = AsyncGate()
    let slowCancelled = AtomicCounter()
    let swapLoader = AsyncImageLoader { url in
      if url == urlFail { throw Phase26SampleError.networkDown }
      if url == urlA {
        return try await withTaskCancellationHandler {
          await slowGate.wait()
          try Task.checkCancellation()
          return pngA
        } onCancel: {
          slowCancelled.increment()
          slowGate.release()
        }
      }
      return pngB
    }
    let model = Phase26AsyncImageModel()
    model.url = urlFail
    let swapHost = await SerenaAppHost.start(
      root: Phase26AsyncImageHost(model: model, loader: swapLoader, cache: swapCache),
      width: 300,
      height: 120
    )
    _ = await swapHost.commit(at: 0.0)
    let sawFailure = await commitUntil(host: swapHost) {
      swapHost.semanticTree.nodes.values.contains {
        $0.key == "img-phase" && ($0.label?.hasPrefix("phase:failure:") == true)
      }
    }
    #expect(sawFailure)

    // Start slow urlA, then swap immediately to fast urlB -> urlA cancels and urlB succeeds.
    model.url = urlA
    _ = await swapHost.commit(at: 0.1)
    try? await Task.sleep(for: .milliseconds(15))
    model.url = urlB
    #expect(
      phase26FindDescriptor(swapHost.lowerDescriptor(), key: "img-phase")?.text?.0 == "phase:empty"
    )
    _ = await swapHost.commit(at: 0.15)
    #expect(
      swapHost.semanticTree.nodes.values.contains {
        $0.key == "img-phase" && $0.label == "phase:empty"
      }
    )
    let sawB = await commitUntil(host: swapHost) {
      swapHost.semanticTree.nodes.values.contains {
        $0.key == "img-phase" && $0.label == "phase:success:12x10"
      }
    }
    #expect(sawB)
    #expect(slowCancelled.value >= 1)

    // Setting url = nil resets cleanly back to .empty.
    model.url = nil
    _ = await swapHost.commit(at: 0.2)
    #expect(
      phase26FindDescriptor(swapHost.lowerDescriptor(), key: "img-phase")?.text?.0 == "phase:empty"
    )
  }

  @Test("AsyncImage default loader handles file:// PNGs with scale, data: base64 URIs, & env sizes")
  @AppActor
  func asyncImageFileURLDataURIAndMemoryInvariants() async throws {
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)

    let pngBytes = makeSolidPNGBytes(width: 16, height: 12, rgba: (30, 144, 255, 255))
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena-p26-async-test-\(Int.random(in: 1...999_999)).png")
    try Data(pngBytes).write(to: tempURL)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let cache = ImageCache()
    let model = Phase26AsyncImageModel()
    model.url = tempURL
    model.scale = 2
    let host = await SerenaAppHost.start(
      root: Phase26AsyncImageHost(model: model, loader: .default, cache: cache),
      width: 300,
      height: 120
    )
    _ = await host.commit(at: 0.0)
    let loadedFile = await commitUntil(host: host) {
      host.layoutRect(forKey: "img-loaded") != nil
        && host.semanticTree.nodes.values.contains {
          $0.key == "img-phase" && $0.label == "phase:success:16x12"
        }
    }
    #expect(loadedFile)
    let scaledRect = try #require(host.layoutRect(forKey: "img-loaded"))
    #expect(abs(scaledRect.width - 8) < 0.5)
    #expect(abs(scaledRect.height - 6) < 0.5)

    // Data URI base64 load via AsyncImageLoader.default.
    let base64 = Data(pngBytes).base64EncodedString()
    let dataURL = try #require(URL(string: "data:image/png;base64,\(base64)"))
    model.scale = 1
    model.url = dataURL
    _ = await host.commit(at: 0.1)
    let loadedData = await commitUntil(host: host) {
      host.layoutRect(forKey: "img-loaded").map { abs($0.width - 16) < 0.5 } == true
    }
    #expect(loadedData)
    let unscaledRect = try #require(host.layoutRect(forKey: "img-loaded"))
    #expect(abs(unscaledRect.width - 16) < 0.5)
    #expect(abs(unscaledRect.height - 12) < 0.5)
  }
}
