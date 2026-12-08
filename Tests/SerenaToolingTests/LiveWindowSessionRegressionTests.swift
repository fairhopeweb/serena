import SerenaHost
import SerenaInspector
import SerenaRuntime
import SerenaTooling
import Synchronization
import Testing

private struct SimulatedCallbackFailure: Error, Sendable, Equatable {
  let reason: String
}

@Suite("LiveWindowSession Review Blocker Regressions", .serialized)
struct LiveWindowSessionRegressionTests {
  @Test("Blocker 1: MainActor.run succeeds promptly while LiveWindowSession is parked idle")
  func mainActorDoesNotStarveDuringIdleWait() async throws {
    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let mainActorRan = Mutex(false)
    let config = LiveWindowConfig(
      title: "MainActor Non-Starvation",
      width: 240,
      height: 160,
      preferNativeWebGPU: false,
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, _ in
        let mock = try #require(capturedHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let framesBefore = mock.presentCount

        // Must acquire @MainActor promptly without deadlocking on waitEvents!
        let value = await MainActor.run {
          mainActorRan.withLock { $0 = true }
          return 123
        }
        #expect(value == 123)
        #expect(mock.presentCount == framesBefore)
        controller.requestStop()
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )

    let mock = try #require(capturedHost.withLock { $0 })
    #expect(mainActorRan.withLock { $0 })
    #expect(mock.sawNegativeTimeoutWait)
    #expect(stats.framesPresented == 1)
    #expect(stats.idleWaits >= 1)
  }

  @Test("Blocker 2: Minimized 0x0 resize + pending commit parks idle, then restores cleanly")
  func minimizedZeroByZeroParksIdleAndRestores() async throws {
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let config = LiveWindowConfig(
      title: "Minimize Restore",
      width: 260,
      height: 180,
      preferNativeWebGPU: false,
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, _ in
        let mock = try #require(capturedHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let baselinePresents = mock.presentCount

        // Minimize to 0x0 and dirty @Observable state while minimized.
        mock.enqueueSynthetic(.resize(width: 0, height: 0))
        try await LiveTestHelpers.waitUntil { mock.windowState.pixelWidth == 0 }
        let model = try #require(modelBox.withLock { $0 })
        await { @AppActor in
          model.count = 7
        }()

        // Stay minimized and verify ZERO presents and ZERO spurious timer wakeups occur.
        let waitsAfterMinimize = mock.idleWaitCallCount
        try await Task.sleep(for: .milliseconds(120))
        #expect(mock.presentCount == baselinePresents)
        #expect(mock.idleWaitCallCount == waitsAfterMinimize)

        // Restore window to 400x300 -> must present cleanly now.
        mock.enqueueSynthetic(.resize(width: 400, height: 300))
        try await LiveTestHelpers.waitUntil { mock.presentCount > baselinePresents }
        #expect(mock.presentCount > baselinePresents)
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )

    #expect(stats.framesPresented >= 2)
    #expect(stats.idleWaits >= 2)
  }

  @Test("Blocker 3: Pre-stop skips UDS/onReady; close suppresses cancel; real error propagates")
  func startupShutdownRacesAndErrorPropagation() async throws {
    // 1. Pre-stopped controller skips UDS binding and never invokes onReady.
    let preStopSock = LiveTestHelpers.uniquePath(prefix: "prestop", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: preStopSock) }
    let preController = LiveWindowController()
    preController.requestStop()
    let preReadyCalled = Mutex(false)

    let preStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        width: 220, height: 140, preferNativeWebGPU: false,
        inspectorSocketPath: preStopSock, visible: false
      ),
      controller: preController,
      windowFactory: { MockLiveWindowHost(config: $0) },
      onReady: { _, _ in
        preReadyCalled.withLock { $0 = true }
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(!preReadyCalled.withLock { $0 })
    #expect(preStats.framesPresented == 0)
    #expect(!POSIXFileIO.fileExists(at: preStopSock))

    // 2. Window close while onReady is sleeping exits cleanly without throwing CancellationError.
    let closeSock = LiveTestHelpers.uniquePath(prefix: "close-race", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: closeSock) }
    let closeHost = Mutex<MockLiveWindowHost?>(nil)
    _ = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        width: 220, height: 140, preferNativeWebGPU: false,
        inspectorSocketPath: closeSock, visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        closeHost.withLock { $0 = mock }
        return mock
      },
      onReady: { _, _ in
        let mock = try #require(closeHost.withLock { $0 })
        mock.enqueueSynthetic(.closeRequested)
        try await Task.sleep(for: .seconds(5))
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(!POSIXFileIO.fileExists(at: closeSock))
    #expect(closeHost.withLock { $0?.closeCount } == 1)

    // 3. Genuine error thrown by onReady propagates while unlinking UDS & closing window.
    let errSock = LiveTestHelpers.uniquePath(prefix: "err-prop", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: errSock) }
    let errHost = Mutex<MockLiveWindowHost?>(nil)
    let expectedError = SimulatedCallbackFailure(reason: "boom")
    do {
      _ = try await LiveWindowSession.run(
        config: LiveWindowConfig(
          width: 220, height: 140, preferNativeWebGPU: false,
          inspectorSocketPath: errSock, visible: false
        ),
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          errHost.withLock { $0 = mock }
          return mock
        },
        onReady: { _, _ in
          throw expectedError
        },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
      Issue.record("Expected SimulatedCallbackFailure to propagate")
    } catch let failure as SimulatedCallbackFailure {
      #expect(failure == expectedError)
    }
    #expect(!POSIXFileIO.fileExists(at: errSock))
    #expect(errHost.withLock { $0?.closeCount } == 1)
  }

  @Test("Blocker 3/4: knob.set and input.dispatch over UDS wake idle LiveWindowSession")
  func knobSetAndInputDispatchWakeIdleSession() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "knob-input", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let knobs = InspectorKnobStore()
    knobs.registerFloat(id: "speed", value: 1.0, min: 0.1, max: 10.0)
    let capturedHost = Mutex<MockLiveWindowHost?>(nil)

    let stats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "Knob & Input Wake",
        width: 320,
        height: 220,
        preferNativeWebGPU: false,
        inspectorSocketPath: sockPath,
        visible: false
      ),
      knobs: knobs,
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let mock = try #require(capturedHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: path))
        do {
          let beforeKnob = mock.presentCount
          _ = try await client.call(
            method: "knob.set",
            params: .object(["id": .string("speed"), "value": .double(3.5)])
          )
          try await LiveTestHelpers.waitUntil { mock.presentCount > beforeKnob }
          #expect(mock.presentCount > beforeKnob)
          #expect(knobs.floatValue(for: "speed") == 3.5)

          let beforeInput = mock.presentCount
          _ = try await client.call(
            method: "input.dispatch",
            params: .object([
              "kind": .string("key"),
              "code": .string("tab"),
              "commit": .bool(false),
            ])
          )
          try await LiveTestHelpers.waitUntil { mock.presentCount > beforeInput }
          #expect(mock.presentCount > beforeInput)

          await client.close()
          controller.requestStop()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )

    #expect(stats.framesPresented >= 3)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }
}
