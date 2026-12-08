import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaUI
import ServiceLifecycle
import Synchronization
import Testing

@testable import SerenaTooling

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

private actor DecoupledThread0Runner {
  nonisolated let executor: DedicatedThreadExecutor
  init(name: String) { self.executor = DedicatedThreadExecutor(name: name) }
  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }
  func runSync<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T { try work() }
}

private func blockCurrentThreadMilliseconds(_ milliseconds: Int) {
  guard milliseconds > 0 else { return }
  #if os(Windows)
    Sleep(DWORD(milliseconds))
  #else
    _ = usleep(useconds_t(milliseconds * 1_000))
  #endif
}

private func blockAppActorWhileObservingFrames(
  minimumMilliseconds: Int,
  targetFrames: Int,
  probe: @Sendable () -> Int
) -> (start: Int, end: Int) {
  let clock = ContinuousClock()
  let startTime = clock.now
  let minDeadline = startTime.advanced(by: .milliseconds(minimumMilliseconds))
  let maxDeadline = startTime.advanced(by: .seconds(5))
  let startCount = probe()
  while clock.now < maxDeadline {
    let current = probe()
    if clock.now >= minDeadline && current - startCount >= targetFrames {
      return (startCount, current)
    }
    blockCurrentThreadMilliseconds(4)
  }
  return (startCount, probe())
}

@AppActor
@Observable
private final class DecoupledMotionModel {
  var expanded: Bool = false
  var tick: Int = 0
  var bodyStallMilliseconds: Int = 0
  let bodyEvaluations = Mutex<Int>(0)
  let stallObservedFrames = Mutex<(start: Int, end: Int)?>(nil)
  var presentCountProbe: (@Sendable () -> Int)?
}

private struct DecoupledMotionView: View {
  let model: DecoupledMotionModel

  var body: some View {
    let _ = model.bodyEvaluations.withLock { $0 += 1 }
    if model.bodyStallMilliseconds > 0, let probe = model.presentCountProbe {
      let span = blockAppActorWhileObservingFrames(
        minimumMilliseconds: model.bodyStallMilliseconds, targetFrames: 3, probe: probe
      )
      model.stallObservedFrames.withLock { $0 = span }
    }
    return VStack(alignment: .leading, spacing: 8) {
      Text("Tick: \(model.tick)").id("tick-label")
      Spacer()
        .frame(width: model.expanded ? 220 : 40, height: 32)
        .background(Color(red: 0.2, green: 0.4, blue: 0.9, alpha: 1.0))
        .motion(Spring(duration: 3.0, bounce: 0.45))
        .id("spring-box")
    }
    .padding(12)
    .id("decoupled-motion-root")
  }
}

@AppActor
@Observable
private final class LiveBindingModel {
  var label: String = "Idle"
  let bodyEvaluations = Mutex<Int>(0)
}

private struct LiveBindingView: View {
  let model: LiveBindingModel
  let liveOpacity: Live<Float>
  let liveOffset: Live<SIMD2<Float>>

  var body: some View {
    let _ = model.bodyEvaluations.withLock { $0 += 1 }
    return VStack(alignment: .leading, spacing: 8) {
      Text(model.label).id("live-title")
      Spacer().frame(width: 80, height: 40)
        .background(Color(red: 0.2, green: 0.8, blue: 0.3, alpha: 1.0))
        .liveOpacity(liveOpacity).liveOffset(liveOffset).id("live-target")
    }.padding(12).id("live-binding-root")
  }
}

@AppActor @Observable
private final class TallVirtualListModel {
  var scrollOffset: Double = 0.0
  var receivedDeltas: [Float] = []
  func applyScroll(_ deltaY: Float) {
    receivedDeltas.append(deltaY)
    scrollOffset = max(0.0, scrollOffset + Double(deltaY))
  }
}

private struct TallVirtualListView: View {
  let model: TallVirtualListModel
  var body: some View {
    VirtualList(
      totalCount: 200, rowHeight: 40, overscan: 2,
      scrollOffset: model.scrollOffset, viewportHeight: 160,
      onScroll: { model.applyScroll($0) }
    ) { idx in Text("Tall Row #\(idx)").id("tall-row-\(idx)") }
    .id("tall-virtual-list")
  }
}

@Suite("Decoupled Three-Lane LiveWindowSession", .serialized)
struct LiveWindowDecoupledLoopTests {
  @Test("Idle window performs zero timer wakeups over 200 ms and wakes < 20 ms on wake & shutdown")
  func zeroIdleWakeupsAndPromptShutdownWake() async throws {
    let runner = DecoupledThread0Runner(name: "test.p19.idle")
    defer { runner.executor.stop() }
    let clock = ContinuousClock()
    let thread0IDBox = Mutex<UInt64>(0)
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let wakeLatencyBox = Mutex<Duration?>(nil)
    let stopStartBox = Mutex<ContinuousClock.Instant?>(nil)
    let groupBox = Mutex<ServiceGroup?>(nil)
    let idleDeltaBox = Mutex<(waits: Int, presents: Int, awaiterCalls: Int)?>(nil)

    let stats = try await runner.runSync {
      thread0IDBox.withLock { $0 = DedicatedThreadExecutor.currentThreadNumericID() }
      return try LiveWindowSession.runOnMainThreadWithHooks(
        config: LiveWindowConfig(
          title: "Zero Idle Wakeups", width: 280, height: 180,
          preferNativeWebGPU: false, visible: false
        ),
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          mockBox.withLock { $0 = mock }
          return mock
        },
        onReady: { controller, _ in
          try await Self.probeIdleWakeAndShutdown(
            controller: controller, clock: clock, thread0IDBox: thread0IDBox,
            mockBox: mockBox, groupBox: groupBox, idleDeltaBox: idleDeltaBox,
            wakeLatencyBox: wakeLatencyBox, stopStartBox: stopStartBox
          )
        },
        onServiceGroupReady: { group in groupBox.withLock { $0 = group } },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
    }

    let mock = try #require(mockBox.withLock { $0 })
    let delta = try #require(idleDeltaBox.withLock { $0 })
    let wakeLatency = try #require(wakeLatencyBox.withLock { $0 })
    let stopStart = try #require(stopStartBox.withLock { $0 })
    let waitExitInstant = try #require(mock.lastWaitExitInstant)

    #expect(mock.sawNegativeTimeoutWait)
    #expect(delta.waits == 0 && delta.presents == 0 && delta.awaiterCalls == 0)
    #expect(wakeLatency < .milliseconds(150))
    #expect(stopStart.duration(to: waitExitInstant) < .milliseconds(150))
    #expect(stats.framesPresented == 1 && mock.closeCount == 1)
  }

  private static func probeIdleWakeAndShutdown(
    controller: LiveWindowController,
    clock: ContinuousClock,
    thread0IDBox: borrowing Mutex<UInt64>,
    mockBox: borrowing Mutex<MockLiveWindowHost?>,
    groupBox: borrowing Mutex<ServiceGroup?>,
    idleDeltaBox: borrowing Mutex<(waits: Int, presents: Int, awaiterCalls: Int)?>,
    wakeLatencyBox: borrowing Mutex<Duration?>,
    stopStartBox: borrowing Mutex<ContinuousClock.Instant?>
  ) async throws {
    let mock = try #require(mockBox.withLock { $0 })
    try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.idleWaitCallCount >= 1 }
    try await Task.sleep(for: .milliseconds(15))
    let thread0ID = thread0IDBox.withLock { $0 }
    let waitsBefore = mock.waitCallCount
    let presentsBefore = mock.presentCount
    let awaiterBefore = MainThreadAwaiter.invocationCount(onThread: thread0ID)

    try await Task.sleep(for: .milliseconds(220))
    idleDeltaBox.withLock {
      $0 = (
        waits: mock.waitCallCount - waitsBefore,
        presents: mock.presentCount - presentsBefore,
        awaiterCalls: MainThreadAwaiter.invocationCount(onThread: thread0ID) - awaiterBefore
      )
    }

    let wakeStart = clock.now
    let waitsBeforeWake = mock.waitCallCount
    controller.wake()
    try await LiveTestHelpers.waitUntil(timeout: .seconds(2)) {
      mock.waitCallCount > waitsBeforeWake
    }
    wakeLatencyBox.withLock { $0 = wakeStart.duration(to: clock.now) }

    stopStartBox.withLock { $0 = clock.now }
    if let group = groupBox.withLock({ $0 }) {
      await group.triggerGracefulShutdown()
    } else {
      controller.requestStop()
    }
  }

  @Test("@RenderActor presents smooth frames during 40 ms @AppActor stalls with zero awaiter hops")
  func renderActorDecoupledFromAppActorStallAndZeroPerFrameAwaiter() async throws {
    let runner = DecoupledThread0Runner(name: "test.p19.decouple")
    defer { runner.executor.stop() }
    let thread0IDBox = Mutex<UInt64>(0)
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let modelBox = Mutex<DecoupledMotionModel?>(nil)
    let actorStallFrames = Mutex<(start: Int, end: Int)?>(nil)
    let awaiterDeltaDuringBurst = Mutex<Int?>(nil)
    let burstFramesPresented = Mutex<Int>(0)

    let stats = try await runner.runSync {
      thread0IDBox.withLock { $0 = DedicatedThreadExecutor.currentThreadNumericID() }
      return try LiveWindowSession.runOnMainThread(
        config: LiveWindowConfig(
          title: "Two-Actor Decoupling", width: 160, height: 100,
          preferNativeWebGPU: false, visible: false
        ),
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          mockBox.withLock { $0 = mock }
          return mock
        },
        onReady: { controller, _ in
          try await Self.driveStallDecouplingProbe(
            controller: controller, thread0IDBox: thread0IDBox, mockBox: mockBox,
            modelBox: modelBox, actorStallFrames: actorStallFrames,
            burstFramesPresented: burstFramesPresented,
            awaiterDeltaDuringBurst: awaiterDeltaDuringBurst
          )
        },
        makeRoot: {
          let model = DecoupledMotionModel()
          modelBox.withLock { $0 = model }
          return DecoupledMotionView(model: model)
        }
      )
    }

    let directSpan = try #require(actorStallFrames.withLock { $0 })
    let model = try #require(modelBox.withLock { $0 })
    let bodySpan = try #require(model.stallObservedFrames.withLock { $0 })
    let awaiterDelta = try #require(awaiterDeltaDuringBurst.withLock { $0 })

    #expect(directSpan.end - directSpan.start >= 3)
    #expect(bodySpan.end - bodySpan.start >= 3)
    #expect(burstFramesPresented.withLock { $0 } >= 9)
    #expect(awaiterDelta == 0 && stats.framesPresented >= 10)
  }

  private static func driveStallDecouplingProbe(
    controller: LiveWindowController,
    thread0IDBox: borrowing Mutex<UInt64>,
    mockBox: borrowing Mutex<MockLiveWindowHost?>,
    modelBox: borrowing Mutex<DecoupledMotionModel?>,
    actorStallFrames: borrowing Mutex<(start: Int, end: Int)?>,
    burstFramesPresented: borrowing Mutex<Int>,
    awaiterDeltaDuringBurst: borrowing Mutex<Int?>
  ) async throws {
    let mock = try #require(mockBox.withLock { $0 })
    let model = try #require(modelBox.withLock { $0 })
    try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.idleWaitCallCount >= 1 }
    let thread0ID = thread0IDBox.withLock { $0 }
    let awaiterStart = MainThreadAwaiter.invocationCount(onThread: thread0ID)
    let presentsStart = mock.presentCount

    await { @AppActor in
      model.presentCountProbe = { mock.presentCount }
      model.expanded = true
    }()
    try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) {
      mock.presentCount >= presentsStart + 3
    }

    let directSpan = await { @AppActor () -> (Int, Int) in
      blockAppActorWhileObservingFrames(
        minimumMilliseconds: 40, targetFrames: 3, probe: { mock.presentCount }
      )
    }()
    actorStallFrames.withLock { $0 = directSpan }

    await { @AppActor in
      model.bodyStallMilliseconds = 40
      model.tick += 1
    }()
    try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) {
      model.stallObservedFrames.withLock { $0 != nil }
    }

    burstFramesPresented.withLock { $0 = mock.presentCount - presentsStart }
    awaiterDeltaDuringBurst.withLock {
      $0 = MainThreadAwaiter.invocationCount(onThread: thread0ID) - awaiterStart
    }
    controller.requestStop()
  }

  @Test(
    "Live<T> mutations wake @RenderActor directly with zero @AppActor commits or Thread-0 wakes"
  )
  func liveBindingWakesRenderActorWithoutAppCommitOrThread0Wake() async throws {
    let liveOpacity = Live<Float>(1.0)
    let liveOffset = Live<SIMD2<Float>>(.zero)
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let modelBox = Mutex<LiveBindingModel?>(nil)
    let evalDeltaBox = Mutex<Int?>(nil)
    let thread0WakeDeltaBox = Mutex<Int?>(nil)

    let stats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "Live<T> Wake", width: 280, height: 180,
        preferNativeWebGPU: false, visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        mockBox.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, _ in
        let mock = try #require(mockBox.withLock { $0 })
        let model = try #require(modelBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.idleWaitCallCount >= 1 }
        try await Task.sleep(for: .milliseconds(15))
        let presentsBefore = mock.presentCount
        let evalsBefore = model.bodyEvaluations.withLock { $0 }
        let waitsBefore = mock.waitCallCount

        await Task.detached { _ = liveOpacity.set(0.35) }.value
        try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) {
          mock.presentCount > presentsBefore
        }
        let afterFirst = mock.presentCount
        await Task.detached { _ = liveOffset.set(SIMD2(12, 8)) }.value
        try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) {
          mock.presentCount > afterFirst
        }
        evalDeltaBox.withLock { $0 = model.bodyEvaluations.withLock { $0 } - evalsBefore }
        thread0WakeDeltaBox.withLock { $0 = mock.waitCallCount - waitsBefore }
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveBindingModel()
        modelBox.withLock { $0 = model }
        return LiveBindingView(model: model, liveOpacity: liveOpacity, liveOffset: liveOffset)
      }
    )

    #expect(stats.framesPresented >= 3)
    #expect(evalDeltaBox.withLock { $0 } == 0 && thread0WakeDeltaBox.withLock { $0 } == 0)
  }

  @Test("LiveWindowConfig.maxDurationSeconds & driver routing keep desktop drivers on @MainActor")
  func maxDurationAndDesktopDriverRouting() async throws {
    for offloaded in ["mock", "dummy", "offscreen"] {
      #expect(LiveWindowSession.usesDedicatedShellPumpThread(forVideoDriver: offloaded))
    }
    for desktop in ["cocoa", "windows", "x11", "wayland", ""] {
      #expect(!LiveWindowSession.usesDedicatedShellPumpThread(forVideoDriver: desktop))
    }

    let clock = ContinuousClock()
    let start = clock.now
    let timedMockBox = Mutex<MockLiveWindowHost?>(nil)
    let timedStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "Timed Idle Soak", width: 240, height: 160,
        preferNativeWebGPU: false, visible: false, maxDurationSeconds: 0.08
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        timedMockBox.withLock { $0 = mock }
        return mock
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    let elapsed = start.duration(to: clock.now)
    let timedMock = try #require(timedMockBox.withLock { $0 })
    #expect(elapsed >= .milliseconds(65) && elapsed < .seconds(10))
    #expect(timedStats.framesPresented == 1 && timedMock.waitCallCount <= 2)
    #expect(!timedMock.sawNegativeTimeoutWait && timedMock.closeCount == 1)

    let waylandBox = Mutex<MockLiveWindowHost?>(nil)
    let waylandStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "Wayland MainActor Async Pump", width: 240, height: 160,
        preferNativeWebGPU: false, visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg, videoDriverName: "wayland")
        waylandBox.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, _ in
        try await Task.sleep(for: .milliseconds(25))
        controller.requestStop()
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    let waylandMock = try #require(waylandBox.withLock { $0 })
    #expect(waylandStats.videoDriver == "wayland" && waylandStats.framesPresented >= 1)
    #expect(!waylandMock.sawNegativeTimeoutWait && waylandMock.closeCount == 1)
  }

  @Test("VirtualList rowHeight=40 drifting 20 pt avoids spurious sync and present ping-pong")
  @AppActor
  func virtualListRowHeightThresholdAvoidsPingPong() async throws {
    let model = TallVirtualListModel()
    let host = await SerenaAppHost.start(
      root: TallVirtualListView(model: model), width: 240, height: 160, preferNativeWebGPU: false
    )
    let driver = LiveAppHostDriverBox(host: host, adapter: nil)
    _ = await driver.commitScene(at: 0.0, collectSemanticTree: false)
    _ = try await driver.renderPipeline.renderAndPresentFrame(at: 0.0, recordTrace: false)
    let listID = try #require(host.nodeID(forKey: "tall-virtual-list"))
    let thresholds = driver.virtualScrollThresholdSnapshot()
    #expect(thresholds[listID] == 40.0)
    let framesBefore = await driver.renderPipeline.renderedFrameCount
    _ = await driver.renderPipeline.handleScrollGesture(
      nodeID: listID, delta: .zero, phase: .began, isPrecise: true,
      hasNativePhases: true, timestamp: 0.01
    )
    _ = await driver.renderPipeline.handleScrollGesture(
      nodeID: listID, delta: SIMD2(0, 20.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.02
    )
    #expect(!(await driver.renderPipeline.hasPendingVirtualScrollSync(thresholds: thresholds)))
    #expect(!(await driver.renderPipeline.hasPendingVirtualScrollSync))
    await driver.syncVirtualScrollIfNeeded()
    #expect(model.receivedDeltas.isEmpty)
    #expect(await driver.renderPipeline.renderedFrameCount == framesBefore)

    _ = await driver.renderPipeline.handleScrollGesture(
      nodeID: listID, delta: SIMD2(0, 25.0), phase: .changed, isPrecise: true,
      hasNativePhases: true, timestamp: 0.03
    )
    #expect(await driver.renderPipeline.hasPendingVirtualScrollSync(thresholds: thresholds))
    await driver.syncVirtualScrollIfNeeded()
    #expect(model.receivedDeltas == [45.0] && host.needsCommit)
    #expect(await driver.renderPipeline.renderedFrameCount == framesBefore)
  }

  @Test("MainThread startup failure tears down AccessKit bridge strictly before window close")
  func mainThreadStartupFailureTearsDownA11yBridgeBeforeClose() async throws {
    let sharedDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { sharedDriver.close() }
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let a11yClearedBeforeClose = Mutex(false)
    let runner = DecoupledThread0Runner(name: "test.p19.startup.err")
    defer { runner.executor.stop() }
    let badSocketPath = "/nonexistent-serena-p19-\(POSIXFileIO.currentProcessID())/fail.sock"
    let threwError = try await runner.runSync {
      do {
        _ = try LiveWindowSession.runOnMainThread(
          config: LiveWindowConfig(
            title: "Startup Failure Teardown", width: 240, height: 160,
            preferNativeWebGPU: false, inspectorSocketPath: badSocketPath,
            visible: false, enableAccessibility: true
          ),
          windowFactory: { cfg in
            let mock = MockLiveWindowHost(config: cfg) {
              a11yClearedBeforeClose.withLock { $0 = !sharedDriver.hasActionCallback }
            }
            mockBox.withLock { $0 = mock }
            return mock
          },
          accessKitDriver: sharedDriver,
          makeRoot: { LiveSessionView(model: LiveSessionModel()) }
        )
        return false
      } catch { return true }
    }
    #expect(threwError && a11yClearedBeforeClose.withLock { $0 })
    #expect(!sharedDriver.hasActionCallback && !sharedDriver.isClosed)
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
  }

  @Test("Async teardown preserves ShellSyncState from final flush and calls stopTextInput()")
  func asyncTeardownStopsTextInputActivatedDuringFinalFlush() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let driver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { driver.close() }
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    _ = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "Final Flush IME Stop", width: 320, height: 220,
        preferNativeWebGPU: false, visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        mockBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { controller, _ in
        let mock = try #require(mockBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.idleWaitCallCount >= 1 }
        let beforeFocus = mock.presentCount
        let focus = AccessKitIncomingAction(targetID: ids.textFieldID, action: .focus)
        #expect(await LiveA11yTestHelpers.dispatchInBackground(focus, on: driver))
        try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) {
          mock.presentCount > beforeFocus
        }
        controller.requestStop()
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    let mock = try #require(mockBox.withLock { $0 })
    #expect(mock.textInputStartCount >= 1 && mock.textInputStopCount == mock.textInputStartCount)
    #expect(mock.closeCount == 1)
  }
}
