import Observation
import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaInspector
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaTooling

private actor ScrollMainThreadRunner {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func runSync<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
    try work()
  }
}

@AppActor
@Observable
private final class CoalesceListModel {
  var scrollOffset: Double = 0.0
  var receivedDeltas: [Float] = []

  func applyScroll(_ deltaY: Float) {
    receivedDeltas.append(deltaY)
    scrollOffset = max(0.0, scrollOffset + Double(deltaY))
  }
}

private struct CoalesceListView: View {
  let model: CoalesceListModel

  var body: some View {
    VirtualList(
      totalCount: 200,
      rowHeight: 24,
      overscan: 2,
      scrollOffset: model.scrollOffset,
      viewportHeight: 160,
      onScroll: { deltaY in model.applyScroll(deltaY) }
    ) { idx in
      Text("Row #\(idx)")
        .id("coalesce-row-\(idx)")
    }
    .id("coalesce-list")
  }
}

private struct LiveScrollPaneView: View {
  var body: some View {
    let theme = UIEnvironment.current.theme
    ScrollView(indicators: .visible) {
      VStack(alignment: .stretch, spacing: 0) {
        ForEach(0..<12, id: \.self) { idx in
          let fill = idx.isMultiple(of: 2) ? theme.palette.surface : theme.palette.surfaceSubtle
          Text("Scroll Item #\(idx)")
            .frame(width: 240, height: 40)
            .fill(fill)
            .id("scroll-row-\(idx)")
        }
      }
    }
    .frame(width: 240, height: 120)
    .fill(theme.palette.canvas)
    .id("live-scroll-pane")
  }
}

@Suite("LiveWindowSession Scroll Coalescing & Presentation", .serialized)
struct LiveWindowScrollTests {
  @Test("coalesceScrollEvents merges matching runs and preserves order across boundaries")
  func coalesceScrollEventsUnitRules() {
    let p1 = SIMD2<Float>(10, 20)
    let p2 = SIMD2<Float>(14, 24)
    let s1 = ScrollEvent(
      position: p1, delta: SIMD2(1.5, 4.0), phase: .changed, isPrecise: true,
      modifiers: [], timestamp: 1.0
    )
    let s2 = ScrollEvent(
      position: p1, delta: SIMD2(0.5, 6.0), phase: .changed, isPrecise: true,
      modifiers: [], timestamp: 1.008
    )
    let shiftScroll = ScrollEvent(
      position: p1, delta: SIMD2(0.0, 3.0), phase: .changed, isPrecise: true,
      modifiers: [.shift], timestamp: 1.016
    )
    let discreteScroll = ScrollEvent(
      position: p1, delta: SIMD2(0.0, 32.0), phase: .discrete, isPrecise: false,
      modifiers: [.shift], timestamp: 1.024
    )
    let keyEvt = HostEvent.key(KeyEvent(code: .a, isDown: true, timestamp: 1.03))
    let s3 = ScrollEvent(
      position: p2, delta: SIMD2(0.0, 5.0), phase: .changed, isPrecise: true,
      modifiers: [], timestamp: 1.04
    )
    let s4 = ScrollEvent(
      position: p2, delta: SIMD2(0.0, 7.5), phase: .changed, isPrecise: true,
      modifiers: [], timestamp: 1.048
    )

    let coalesced = LiveWindowSession.coalesceScrollEvents([
      .scroll(s1), .scroll(s2), .scroll(shiftScroll), .scroll(discreteScroll),
      keyEvt, .scroll(s3), .scroll(s4),
    ])

    #expect(
      coalesced == [
        .scroll(
          ScrollEvent(
            position: p1, delta: SIMD2(2.0, 10.0), phase: .changed, isPrecise: true,
            modifiers: [], timestamp: 1.008
          )
        ),
        .scroll(shiftScroll),
        .scroll(discreteScroll),
        keyEvt,
        .scroll(
          ScrollEvent(
            position: p2, delta: SIMD2(0.0, 12.5), phase: .changed, isPrecise: true,
            modifiers: [], timestamp: 1.048
          )
        ),
      ]
    )
  }

  @Test("dispatchBatch coalesces consecutive scrolls into a single VirtualList callback")
  @AppActor
  func dispatchBatchCoalescesVirtualListScrolls() async throws {
    let model = CoalesceListModel()
    let host = await SerenaAppHost.start(
      root: CoalesceListView(model: model),
      width: 240,
      height: 180
    )
    _ = try await host.commitAndRender(at: 0.0)
    let rect = try #require(host.layoutRect(forKey: "coalesce-list"))
    let point = SIMD2<Float>(rect.x + 20, rect.y + 20)

    let driver = LiveAppHostDriverBox(host: host, adapter: nil)
    let events: [HostEvent] = [
      .scroll(ScrollEvent(position: point, delta: SIMD2(0, 4.0), timestamp: 0.01)),
      .scroll(ScrollEvent(position: point, delta: SIMD2(0, 6.0), timestamp: 0.018)),
      .scroll(ScrollEvent(position: point, delta: SIMD2(0, 2.5), timestamp: 0.026)),
    ]
    let outcome = try await driver.dispatchBatch(events, elapsedSeconds: { 0.03 })

    #expect(!outcome.closeRequested)
    #expect(!outcome.surfaceResized)
    #expect(model.receivedDeltas == [12.5])
    #expect(model.scrollOffset == 12.5)
  }

  @Test("LiveWindowSession.runOnMainThread presents immediately on zero-velocity ScrollView scroll")
  func liveScrollViewPresentsWithoutCommitOrAnimation() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "live-scroll", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let runner = ScrollMainThreadRunner(name: "test.live.scroll")
    defer { runner.executor.stop() }

    let stats = try await runner.runSync {
      let config = LiveWindowConfig(
        title: "Live ScrollView Presentation",
        width: 280,
        height: 160,
        presentMode: .fifo,
        preferNativeWebGPU: false,
        inspectorSocketPath: sockPath,
        visible: false
      )
      return try LiveWindowSession.runOnMainThread(
        config: config,
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          capturedHost.withLock { $0 = mock }
          return mock
        },
        onReady: { controller, socketPath in
          let path = try #require(socketPath)
          let mock = try #require(capturedHost.withLock { $0 })
          try await Self.verifyLiveScrollPresentation(
            socketPath: path, mockHost: mock, controller: controller
          )
        },
        makeRoot: { LiveScrollPaneView() }
      )
    }

    #expect(stats.framesPresented >= 2)
    #expect(stats.eventsDispatched >= 3)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test("LiveWindowSession.run presents immediately on zero-velocity ScrollView scroll")
  func asyncRunLiveScrollViewPresentsWithoutCommitOrAnimation() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "async-scroll", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let config = LiveWindowConfig(
      title: "Async Live ScrollView Presentation",
      width: 280,
      height: 160,
      presentMode: .fifo,
      preferNativeWebGPU: false,
      inspectorSocketPath: sockPath,
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let mock = try #require(capturedHost.withLock { $0 })
        try await Self.verifyLiveScrollPresentation(
          socketPath: path, mockHost: mock, controller: controller
        )
      },
      makeRoot: { LiveScrollPaneView() }
    )

    #expect(stats.framesPresented >= 2)
    #expect(stats.eventsDispatched >= 3)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  private static func verifyLiveScrollPresentation(
    socketPath: String,
    mockHost: MockLiveWindowHost,
    controller: LiveWindowController
  ) async throws {
    let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    do {
      try await LiveTestHelpers.waitUntil { mockHost.idleWaitCallCount >= 1 }
      let baselinePresents = mockHost.presentCount

      let beforePick = try await client.call(
        method: "pick.pixel",
        params: .object(["x": .double(20), "y": .double(10)])
      )
      let beforeKeys = (beforePick["hits"]?.arrayValue ?? []).compactMap { $0["key"]?.stringValue }
      #expect(beforeKeys.contains("scroll-row-0"))

      // Enqueue 3 zero-velocity scroll events summing to +50pt (scrolling row 1 into y=10).
      let point = SIMD2<Float>(40, 40)
      mockHost.enqueueSynthetic(
        .scroll(
          ScrollEvent(
            position: point, delta: SIMD2(0, 15.0), phase: .discrete, isPrecise: false,
            timestamp: 0.10
          )
        )
      )
      mockHost.enqueueSynthetic(
        .scroll(
          ScrollEvent(
            position: point, delta: SIMD2(0, 20.0), phase: .discrete, isPrecise: false,
            timestamp: 0.11
          )
        )
      )
      mockHost.enqueueSynthetic(
        .scroll(
          ScrollEvent(
            position: point, delta: SIMD2(0, 15.0), phase: .discrete, isPrecise: false,
            timestamp: 0.12
          )
        )
      )

      try await LiveTestHelpers.waitUntil { mockHost.presentCount > baselinePresents }
      #expect(mockHost.presentCount > baselinePresents)

      let afterPick = try await client.call(
        method: "pick.pixel",
        params: .object(["x": .double(20), "y": .double(10)])
      )
      let afterKeys = (afterPick["hits"]?.arrayValue ?? []).compactMap { $0["key"]?.stringValue }
      #expect(afterKeys.contains("scroll-row-1"))
      #expect(!afterKeys.contains("scroll-row-0"))

      await client.close()
      controller.requestStop()
    } catch {
      await client.close()
      throw error
    }
  }
}

private struct DualPaneListView: View {
  let leftModel: CoalesceListModel
  let rightModel: CoalesceListModel

  var body: some View {
    HStack(alignment: .stretch, spacing: 0) {
      VirtualList(
        totalCount: 100, rowHeight: 24, overscan: 2,
        scrollOffset: leftModel.scrollOffset, viewportHeight: 160,
        onScroll: { leftModel.applyScroll($0) }
      ) { idx in
        Text("L-\(idx)").id("left-row-\(idx)")
      }
      .frame(width: 120, height: 160)
      .id("left-list")

      VirtualList(
        totalCount: 100, rowHeight: 24, overscan: 2,
        scrollOffset: rightModel.scrollOffset, viewportHeight: 160,
        onScroll: { rightModel.applyScroll($0) }
      ) { idx in
        Text("R-\(idx)").id("right-row-\(idx)")
      }
      .frame(width: 120, height: 160)
      .id("right-list")
    }
    .frame(width: 240, height: 160)
  }
}

extension LiveWindowScrollTests {
  @Test("coalesceScrollEvents separates distinct positions, boundary phases, and float overflow")
  func coalesceScrollEventsGuardsAndDualPanes() async throws {
    let pos = SIMD2<Float>(30, 30)

    // 1. Non-incremental phases (.began, .ended, .cancelled) never coalesce.
    for phase: ScrollPhase in [.began, .ended, .cancelled] {
      let a = ScrollEvent(position: pos, delta: SIMD2(0, 4), phase: phase, timestamp: 1.0)
      let b = ScrollEvent(position: pos, delta: SIMD2(0, 6), phase: phase, timestamp: 1.01)
      #expect(
        LiveWindowSession.coalesceScrollEvents([.scroll(a), .scroll(b)]) == [
          .scroll(a), .scroll(b),
        ])
    }

    // 2. Overflowing Float deltas stay unmerged rather than zeroing out via non-finite sum.
    let huge = Float.greatestFiniteMagnitude
    let o1 = ScrollEvent(position: pos, delta: SIMD2(0, huge), phase: .changed, timestamp: 2.0)
    let o2 = ScrollEvent(position: pos, delta: SIMD2(0, huge), phase: .changed, timestamp: 2.01)
    #expect(
      LiveWindowSession.coalesceScrollEvents([.scroll(o1), .scroll(o2)]) == [
        .scroll(o1), .scroll(o2),
      ])

    // 3. Distinct positions in one batch never merge across two scrollable panes.
    await { @AppActor in
      let leftModel = CoalesceListModel()
      let rightModel = CoalesceListModel()
      let host = await SerenaAppHost.start(
        root: DualPaneListView(leftModel: leftModel, rightModel: rightModel),
        width: 240, height: 160
      )
      _ = try? await host.commitAndRender(at: 0.0)
      guard let lRect = host.layoutRect(forKey: "left-list"),
        let rRect = host.layoutRect(forKey: "right-list")
      else {
        Issue.record("Missing dual-pane list rects")
        return
      }
      let lPt = SIMD2<Float>(lRect.x + 20, lRect.y + 20)
      let rPt = SIMD2<Float>(rRect.x + 20, rRect.y + 20)
      let driver = LiveAppHostDriverBox(host: host, adapter: nil)
      let batch: [HostEvent] = [
        .scroll(ScrollEvent(position: lPt, delta: SIMD2(0, 5.0), timestamp: 0.01)),
        .scroll(ScrollEvent(position: lPt, delta: SIMD2(0, 3.0), timestamp: 0.02)),
        .scroll(ScrollEvent(position: rPt, delta: SIMD2(0, 7.0), timestamp: 0.03)),
        .scroll(ScrollEvent(position: rPt, delta: SIMD2(0, 2.0), timestamp: 0.04)),
      ]
      _ = try? await driver.dispatchBatch(batch, elapsedSeconds: { 0.05 })
      #expect(leftModel.receivedDeltas == [8.0])
      #expect(leftModel.scrollOffset == 8.0)
      #expect(rightModel.receivedDeltas == [9.0])
      #expect(rightModel.scrollOffset == 9.0)
    }()
  }

  @Test("renderOffscreenSnapshotIfSurfaceAttached preserves queryReadiness().needsPresent")
  @AppActor
  func offscreenSnapshotPreservesPendingScrollPresent() async throws {
    let host = await SerenaAppHost.start(
      root: LiveScrollPaneView(),
      width: 280,
      height: 160,
      preferNativeWebGPU: false
    )
    let driver = LiveAppHostDriverBox(
      host: host,
      adapter: nil,
      surfaceAttachedCheck: { true }
    )
    _ = try await driver.presentFrame(at: 0.0, collectSemanticTree: false)
    #expect(!(await driver.queryReadiness()).needsPresent)

    let batchOutcome = try await driver.dispatchBatch(
      [.scroll(ScrollEvent(position: SIMD2(40, 40), delta: SIMD2(0, 24), timestamp: 0.01))],
      elapsedSeconds: { 0.01 }
    )
    #expect(batchOutcome.needsPresent)
    #expect(host.needsPresent)
    #expect((await driver.queryReadiness()).needsPresent)

    // Offscreen inspector snapshot clears host.needsPresent, yet driver readiness stays true.
    try await driver.renderOffscreenSnapshotIfSurfaceAttached(at: 0.016)
    #expect(!host.needsPresent)
    #expect(await driver.hasUnobservedCommit())
    #expect((await driver.queryReadiness()).needsPresent)

    // Subsequent swapchain present clears pending snapshot present state cleanly.
    _ = try await driver.presentFrame(at: 0.032, collectSemanticTree: false)
    #expect(!(await driver.queryReadiness()).needsPresent)
    #expect(!(await driver.hasUnobservedCommit()))
  }

  @Test("coalesceScrollEvents separates mayBegin, momentum boundaries, and hasNativePhases")
  func coalesceScrollEventsNativePhaseAndMomentumGuards() throws {
    let pos = SIMD2<Float>(40, 40)

    // 1. .mayBegin never coalesces.
    let mb1 = ScrollEvent(
      position: pos, delta: .zero, phase: .mayBegin, hasNativePhases: true, timestamp: 1.0
    )
    let mb2 = ScrollEvent(
      position: pos, delta: .zero, phase: .mayBegin, hasNativePhases: true, timestamp: 1.01
    )
    #expect(
      LiveWindowSession.coalesceScrollEvents([.scroll(mb1), .scroll(mb2)]) == [
        .scroll(mb1), .scroll(mb2),
      ])

    // 2. Momentum .began/.ended/.cancelled stay unmerged; .changed merges with preserved flags.
    for mPhase: ScrollMomentumPhase in [.began, .ended, .cancelled] {
      let a = ScrollEvent(
        position: pos, delta: SIMD2(0, 6), phase: .momentum, momentumPhase: mPhase,
        hasNativePhases: true, timestamp: 2.0
      )
      let b = ScrollEvent(
        position: pos, delta: SIMD2(0, 4), phase: .momentum, momentumPhase: mPhase,
        hasNativePhases: true, timestamp: 2.01
      )
      #expect(
        LiveWindowSession.coalesceScrollEvents([.scroll(a), .scroll(b)]) == [
          .scroll(a), .scroll(b),
        ])
    }
    let mc1 = ScrollEvent(
      position: pos, delta: SIMD2(0, 6), phase: .momentum, momentumPhase: .changed,
      hasNativePhases: true, timestamp: 3.0
    )
    let mc2 = ScrollEvent(
      position: pos, delta: SIMD2(0, 4), phase: .momentum, momentumPhase: .changed,
      hasNativePhases: true, timestamp: 3.008
    )
    let expectedMC = ScrollEvent(
      position: pos, delta: SIMD2(0, 10), phase: .momentum, momentumPhase: .changed,
      hasNativePhases: true, timestamp: 3.008
    )
    #expect(
      LiveWindowSession.coalesceScrollEvents([.scroll(mc1), .scroll(mc2)]) == [.scroll(expectedMC)]
    )

    // 3. Mismatched hasNativePhases stay unmerged; merged .changed keeps hasNativePhases: true.
    let nativeA = ScrollEvent(
      position: pos, delta: SIMD2(0, 5), phase: .changed, hasNativePhases: true, timestamp: 4.0
    )
    let nativeB = ScrollEvent(
      position: pos, delta: SIMD2(0, 3), phase: .changed, hasNativePhases: true, timestamp: 4.008
    )
    let nonNative = ScrollEvent(
      position: pos, delta: SIMD2(0, 2), phase: .changed, hasNativePhases: false, timestamp: 4.016
    )
    let expectedNative = ScrollEvent(
      position: pos, delta: SIMD2(0, 8), phase: .changed, hasNativePhases: true, timestamp: 4.008
    )
    #expect(
      LiveWindowSession.coalesceScrollEvents([
        .scroll(nativeA), .scroll(nativeB), .scroll(nonNative),
      ]) == [.scroll(expectedNative), .scroll(nonNative)]
    )
  }

  @Test("ScriptReplay parses both mayBegin and may-begin scroll phases")
  func scriptReplayParsesMayBeginPhases() throws {
    let parsed = try ScriptReplay.parse(
      """
      [
        {"at": 0.0, "action": "scroll", "x": 10, "y": 10, "phase": "mayBegin"},
        {"at": 0.1, "action": "scroll", "x": 10, "y": 10, "phase": "may-begin"}
      ]
      """
    )
    #expect(parsed.count == 2)
    #expect(parsed[0].action == .scroll(x: 10, y: 10, dx: 0, dy: 0, phase: .mayBegin))
    #expect(parsed[1].action == .scroll(x: 10, y: 10, dx: 0, dy: 0, phase: .mayBegin))
  }
}
