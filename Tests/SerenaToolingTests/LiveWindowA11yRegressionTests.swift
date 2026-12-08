import SerenaA11y
import SerenaHost
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaTooling

private struct A11yStartupFailure: Error, Sendable, Equatable {
  let message: String
}

private final class SpyWakeHandle: WindowWakeHandle, Sendable {
  private struct State: Sendable {
    var wakeCount = 0
    var observedPendingOnWake = false
    var probe: (@Sendable () -> Bool)?
  }

  private let state = Mutex(State())

  var wakeCount: Int { state.withLock { $0.wakeCount } }
  var observedPendingOnWake: Bool { state.withLock { $0.observedPendingOnWake } }

  func setProbe(_ probe: (@Sendable () -> Bool)?) {
    state.withLock { $0.probe = probe }
  }

  func wake() {
    let probe = state.withLock { current -> (@Sendable () -> Bool)? in
      current.wakeCount += 1
      return current.probe
    }
    if let probe, probe() {
      state.withLock { $0.observedPendingOnWake = true }
    }
  }
}

@Suite("LiveWindowSession A11y Review Blocker Regressions", .serialized)
struct LiveWindowA11yRegressionTests {
  @Test("Blocker 2: Injected driver reuses across sequential sessions; owned bridge closes once")
  func injectedDriverReuseAndOwnedBridgeTeardown() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let sharedDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { sharedDriver.close() }

    let stats1 = try await Self.runSingleActionSession(
      driver: sharedDriver,
      action: AccessKitIncomingAction(targetID: ids.buttonID, action: .press),
      verifyModel: { model in await { @AppActor in model.count }() == 1 }
    )
    #expect(stats1.a11yActionsDispatched == 1)
    #expect(stats1.a11yUpdatesSubmitted >= 2)
    #expect(!sharedDriver.isClosed)
    #expect(!sharedDriver.hasActionCallback)

    let stats2 = try await Self.runSingleActionSession(
      driver: sharedDriver,
      action: AccessKitIncomingAction(
        targetID: ids.textFieldID,
        action: .setValue,
        stringValue: "second-session"
      ),
      verifyModel: { model in await { @AppActor in model.note }() == "second-session" }
    )
    #expect(stats2.a11yActionsDispatched == 1)
    #expect(stats2.a11yUpdatesSubmitted >= 2)
    #expect(!sharedDriver.isClosed)
    #expect(!sharedDriver.hasActionCallback)

    let ownedDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    let wakeSpy = SpyWakeHandle()
    await MainActor.run {
      let bridge = LiveAccessibilityBridge(
        driver: ownedDriver,
        ownsDriver: true,
        wakeHandle: wakeSpy
      )
      #expect(ownedDriver.hasActionCallback)
      #expect(!ownedDriver.isClosed)
      bridge.teardown()
      #expect(ownedDriver.isClosed)
      #expect(!ownedDriver.hasActionCallback)
      #expect(!bridge.submit(SemanticTree(rootID: SemanticNodeID(1))))
      // Double teardown must remain completely idempotent.
      bridge.teardown()
      #expect(ownedDriver.isClosed)
    }
  }

  @Test(
    "Blocker 3: LiveA11yActionQueue coalesces burst wakes outside lock, caps 4096, fences close")
  func actionQueueCoalescesWakesCapsBurstAndFencesClose() {
    let wakeSpy = SpyWakeHandle()
    let queue = LiveA11yActionQueue(wakeHandle: wakeSpy)
    // Calling `queue.hasPending` inside `wake()` proves wake runs outside the queue Mutex.
    wakeSpy.setProbe { queue.hasPending }

    let totalBurst = LiveA11yActionQueue.maxPendingActions + 256
    for idx in 0..<totalBurst {
      queue.enqueue(
        AccessKitIncomingAction(targetID: SemanticNodeID(UInt64(idx)), action: .press)
      )
    }
    #expect(wakeSpy.wakeCount == 1)
    #expect(wakeSpy.observedPendingOnWake)
    #expect(queue.hasPending)

    let firstBatch = queue.drain()
    #expect(firstBatch.count == LiveA11yActionQueue.maxPendingActions)
    #expect(firstBatch.first?.targetID == SemanticNodeID(0))
    #expect(
      firstBatch.last?.targetID == SemanticNodeID(UInt64(LiveA11yActionQueue.maxPendingActions - 1))
    )
    #expect(!queue.hasPending)
    #expect(queue.drain().isEmpty)

    for idx in 0..<5 {
      queue.enqueue(
        AccessKitIncomingAction(targetID: SemanticNodeID(UInt64(idx + 10)), action: .focus)
      )
    }
    #expect(wakeSpy.wakeCount == 2)
    #expect(queue.drain().count == 5)

    queue.close()
    queue.enqueue(AccessKitIncomingAction(targetID: SemanticNodeID(99), action: .press))
    #expect(wakeSpy.wakeCount == 2)
    #expect(!queue.hasPending)
    #expect(queue.drain().isEmpty)
  }

  @Test(
    "Blocker 4: Inspector capture.png commit flush wakes loop and advances a11yUpdatesSubmitted")
  func capturePNGCommitFlushWakesAndSubmitsA11yUpdate() async throws {
    let (model, driver, wrapped, redrawFlag, wakeSpy) = await Self.makeCapturePNGHarness()
    var a11yAdapter = AccessKitAdapter()

    let initialTree = try #require(await driver.commitScene(at: 0.0, collectSemanticTree: true))
    #expect(a11yAdapter.submit(initialTree) != nil)
    let initialReadiness = await driver.queryAppReadiness()
    #expect(!initialReadiness.needsCommit && !initialReadiness.hasUnobservedCommit)

    // Mutate @Observable state, then let capture.png flush commitAndRender before worker runs.
    await { @AppActor in model.count = 42 }()
    _ = try await wrapped.handle(method: "capture.png", params: nil)
    #expect(redrawFlag.consume())
    #expect(wakeSpy.wakeCount == 1)
    #expect(await driver.queryAppReadiness().hasUnobservedCommit)

    let updatedTree = try #require(
      await driver.consumeUnobservedSemanticTree(collectSemanticTree: true)
    )
    #expect(a11yAdapter.submit(updatedTree) != nil)
    #expect(a11yAdapter.stats.updatesEmitted == 2)
    let afterReadiness = await driver.queryAppReadiness()
    #expect(!afterReadiness.needsCommit && !afterReadiness.hasUnobservedCommit)

    // Steady-state capture.png with no unobserved commit must not spuriously wake or redraw.
    _ = try await wrapped.handle(method: "capture.png", params: nil)
    #expect(!redrawFlag.consume())
    #expect(wakeSpy.wakeCount == 1)

    // End-to-end live session proof: mutation + capture.png still advances a11yUpdatesSubmitted.
    let stats = try await Self.runLiveCapturePNGMutationSession()
    #expect(stats.framesPresented >= 2)
    #expect(stats.a11yUpdatesSubmitted >= 2)
  }

  @Test("Blocker 2: Pre-stop and callback error clear a11y callbacks strictly before window close")
  func preStopAndCallbackErrorTeardownOrdering() async throws {
    let preDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { preDriver.close() }
    let preCleared = Mutex(false)
    let preController = LiveWindowController()
    preController.requestStop()

    let preStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(width: 220, height: 140, preferNativeWebGPU: false, visible: false),
      controller: preController,
      windowFactory: { cfg in
        MockLiveWindowHost(config: cfg) {
          preCleared.withLock { $0 = !preDriver.hasActionCallback && !preDriver.isClosed }
        }
      },
      accessKitDriver: preDriver,
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(preStats.framesPresented == 0)
    #expect(preStats.a11yUpdatesSubmitted == 0)
    #expect(preCleared.withLock { $0 })

    let errDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { errDriver.close() }
    let errCleared = Mutex(false)
    let expectedError = A11yStartupFailure(message: "boom")
    do {
      _ = try await LiveWindowSession.run(
        config: LiveWindowConfig(
          width: 220,
          height: 140,
          preferNativeWebGPU: false,
          visible: false
        ),
        windowFactory: { cfg in
          MockLiveWindowHost(config: cfg) {
            errCleared.withLock { $0 = !errDriver.hasActionCallback && !errDriver.isClosed }
          }
        },
        accessKitDriver: errDriver,
        onReady: { _, _ in throw expectedError },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
      Issue.record("Expected A11yStartupFailure to propagate")
    } catch let error as A11yStartupFailure {
      #expect(error == expectedError)
    }
    #expect(errCleared.withLock { $0 })
    #expect(!errDriver.hasActionCallback)
    #expect(!errDriver.isClosed)
  }

  private static func runSingleActionSession(
    driver: AccessKitLiveDriver,
    action: AccessKitIncomingAction,
    verifyModel: @escaping @Sendable (LiveSessionModel) async -> Bool
  ) async throws -> LiveWindowStats {
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let hostBox = Mutex<MockLiveWindowHost?>(nil)
    return try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Reuse",
        width: 320,
        height: 220,
        preferNativeWebGPU: false,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        hostBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { controller, _ in
        let mock = try #require(hostBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let baseline = mock.presentCount
        #expect(await LiveA11yTestHelpers.dispatchInBackground(action, on: driver))
        try await LiveTestHelpers.waitUntil { mock.presentCount > baseline }
        let model = try #require(modelBox.withLock { $0 })
        #expect(await verifyModel(model))
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )
  }

  @AppActor
  private static func makeCapturePNGHarness() async -> (
    LiveSessionModel,
    LiveAppHostDriverBox<LiveSessionView>,
    WakeForwardingInspectorTarget,
    LiveRedrawFlag,
    SpyWakeHandle
  ) {
    let model = LiveSessionModel()
    let host = await SerenaAppHost.start(
      root: LiveSessionView(model: model),
      width: 240,
      height: 160,
      preferNativeWebGPU: false
    )
    let inspectorAdapter = AppHostInspectorAdapter(host: host, knobs: InspectorKnobStore())
    let driver = LiveAppHostDriverBox(host: host, adapter: inspectorAdapter)
    let redrawFlag = LiveRedrawFlag()
    let wakeSpy = SpyWakeHandle()
    let wrapped = WakeForwardingInspectorTarget(
      wrapped: inspectorAdapter,
      wakeHandle: wakeSpy,
      redrawFlag: redrawFlag,
      prepareCapturePNG: {
        try await driver.renderOffscreenSnapshotIfSurfaceAttached(at: 0.016)
      },
      hasUnobservedCommit: {
        await driver.hasUnobservedCommit()
      }
    )
    return (model, driver, wrapped, redrawFlag, wakeSpy)
  }

  private static func runLiveCapturePNGMutationSession() async throws -> LiveWindowStats {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "a11y-cap", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }
    let driver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { driver.close() }
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let hostBox = Mutex<MockLiveWindowHost?>(nil)

    return try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Capture Flush",
        width: 320,
        height: 220,
        preferNativeWebGPU: false,
        inspectorSocketPath: sockPath,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        hostBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let mock = try #require(hostBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let baseline = mock.presentCount
        let model = try #require(modelBox.withLock { $0 })
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: path))
        do {
          await { @AppActor in model.count = 7 }()
          let capture = try await client.call(method: "capture.png")
          #expect(capture["data"]?.stringValue != nil)
          try await LiveTestHelpers.waitUntil { mock.presentCount > baseline }
          await client.close()
        } catch {
          await client.close()
          throw error
        }
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )
  }
}
