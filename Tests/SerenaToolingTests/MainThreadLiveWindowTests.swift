import SerenaA11y
import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaInspector
import SerenaRef
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaTooling

private struct AwaiterTestError: Error, Sendable, Equatable {
  let code: Int
}

private actor DedicatedAwaiterRunner {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func runValueAndErrorBatch(workerID: Int, iterations: Int) throws -> Int {
    var total = 0
    for step in 0..<iterations {
      let val = MainThreadAwaiter.wait {
        try? await Task.sleep(for: .milliseconds(1))
        return workerID * 100 + step
      }
      total += val
    }
    let thrown: Int = try MainThreadAwaiter.waitThrowing {
      workerID + 1
    }
    return total + thrown
  }

  func runSync<T: Sendable>(_ work: @Sendable () throws -> T) throws -> (UInt64, T) {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    let result = try work()
    return (tid, result)
  }
}

@Suite("MainThreadAwaiter & Synchronous Live Window", .serialized)
struct MainThreadLiveWindowTests {
  @Test("MainThreadAwaiter returns values, propagates errors, and handles concurrent calls")
  func awaiterValueErrorAndConcurrency() async throws {
    let runner = DedicatedAwaiterRunner(name: "test.awaiter.basic")
    defer { runner.executor.stop() }

    let (_, basicOK) = try await runner.runSync {
      let answer = MainThreadAwaiter.wait { 42 }
      let label = MainThreadAwaiter.wait {
        try? await Task.sleep(for: .milliseconds(2))
        return "serena-sync"
      }
      let appActorValue = MainThreadAwaiter.wait {
        await Self.readOnAppActor()
      }
      let voidCompleted = Mutex(false)
      MainThreadAwaiter.wait {
        voidCompleted.withLock { $0 = true }
      }
      let nilResult: Int? = MainThreadAwaiter.wait { nil }
      let throwingOK = try MainThreadAwaiter.waitThrowing {
        try await Task.sleep(for: .milliseconds(1))
        return 99
      }
      var caughtError: AwaiterTestError?
      do {
        let _: Int = try MainThreadAwaiter.waitThrowing {
          throw AwaiterTestError(code: 503)
        }
      } catch let err as AwaiterTestError {
        caughtError = err
      }
      return answer == 42
        && label == "serena-sync"
        && appActorValue == 77
        && voidCompleted.withLock { $0 }
        && nilResult == nil
        && throwingOK == 99
        && caughtError == AwaiterTestError(code: 503)
    }
    #expect(basicOK)

    let workers = (0..<4).map { DedicatedAwaiterRunner(name: "test.awaiter.\($0)") }
    defer {
      for worker in workers {
        worker.executor.stop()
      }
    }
    let sums = try await withThrowingTaskGroup(of: (Int, Int).self) { group in
      for (idx, worker) in workers.enumerated() {
        group.addTask {
          let sum = try await worker.runValueAndErrorBatch(workerID: idx, iterations: 5)
          return (idx, sum)
        }
      }
      var results: [Int: Int] = [:]
      for try await (idx, sum) in group {
        results[idx] = sum
      }
      return results
    }
    for idx in 0..<4 {
      let expected = (0..<5).reduce(0) { $0 + idx * 100 + $1 } + (idx + 1)
      #expect(sums[idx] == expected)
    }
  }

  @Test("LiveWindowSession.runOnMainThread handles focus gain, clicks, live UDS, and clean stop")
  func runOnMainThreadFocusClicksAndInspector() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "sync-main", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let openThreadID = Mutex<UInt64>(0)
    let closeThreadID = Mutex<UInt64>(0)

    let config = LiveWindowConfig(
      title: "Sync Thread 0 Window",
      width: 360,
      height: 260,
      presentMode: .fifo,
      preferNativeWebGPU: false,
      inspectorSocketPath: sockPath,
      visible: false
    )

    let runner = DedicatedAwaiterRunner(name: "test.live.thread0")
    defer { runner.executor.stop() }

    let (callerTID, stats) = try await runner.runSync {
      try LiveWindowSession.runOnMainThread(
        config: config,
        windowFactory: { windowConfig in
          openThreadID.withLock { $0 = DedicatedThreadExecutor.currentThreadNumericID() }
          let mock = MockLiveWindowHost(
            config: windowConfig,
            onBeforeClose: {
              closeThreadID.withLock { $0 = DedicatedThreadExecutor.currentThreadNumericID() }
            }
          )
          capturedHost.withLock { $0 = mock }
          return mock
        },
        onReady: { controller, socketPath in
          let path = try #require(socketPath)
          let mockHost = try #require(capturedHost.withLock { $0 })
          try await Self.verifyFocusClickAndInspector(
            socketPath: path, mockHost: mockHost, controller: controller
          )
        },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
    }

    let mock = try #require(capturedHost.withLock { $0 })
    #expect(openThreadID.withLock { $0 } == callerTID)
    #expect(closeThreadID.withLock { $0 } == callerTID)
    #expect(stats.videoDriver == "mock")
    #expect(stats.framesPresented >= 3)
    #expect(stats.eventsDispatched >= 3)
    #expect(stats.idleWaits >= 1)
    #expect(mock.closeCount == 1)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  private static func verifyFocusClickAndInspector(
    socketPath: String,
    mockHost: MockLiveWindowHost,
    controller: LiveWindowController
  ) async throws {
    let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    do {
      // Focus gain must be processed cleanly without terminating the session.
      mockHost.enqueueSynthetic(.focusChange(true))
      let tree = try await LiveTestHelpers.verifyCoreInspectorSession(
        client: client, expectedWidth: 360, expectedHeight: 260
      )
      // Real pointer click on inc-button increments Count from 1 -> 2.
      let bounds = try #require(
        LiveTestHelpers.findNode(in: tree, key: "inc-button")?["bounds"])
      let bx = try #require(bounds["x"]?.doubleValue)
      let by = try #require(bounds["y"]?.doubleValue)
      let bw = try #require(bounds["width"]?.doubleValue)
      let bh = try #require(bounds["height"]?.doubleValue)
      let center = SIMD2<Float>(Float(bx + bw * 0.5), Float(by + bh * 0.5))
      mockHost.enqueueSynthetic(
        .pointer(PointerEvent(position: center, button: .primary, phase: .down, clickCount: 1))
      )
      mockHost.enqueueSynthetic(
        .pointer(PointerEvent(position: center, button: .primary, phase: .up, clickCount: 1))
      )
      let clickClock = ContinuousClock()
      let clickDeadline = clickClock.now.advanced(by: .seconds(20))
      var observedLabel: JSONValue?
      while clickClock.now < clickDeadline {
        let updatedTree = try await client.call(method: "tree.dump")
        observedLabel = LiveTestHelpers.findNode(in: updatedTree, key: "status-label")?["label"]
        if observedLabel == .string("Count: 2") {
          break
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(observedLabel == .string("Count: 2"))
      await client.close()
      controller.requestStop()
    } catch {
      await client.close()
      throw error
    }
  }
}

extension MainThreadLiveWindowTests {
  @Test("LiveWindowSession.runOnMainThread exercises signal watcher cancellation and error cleanup")
  func runOnMainThreadSignalWatcherAndErrorPropagation() async throws {
    let runner = DedicatedAwaiterRunner(name: "test.live.teardown")
    defer { runner.executor.stop() }

    // 1. No callbacks, no inspector/hot-tokens, no maxFrames: enters event loop + signal watcher,
    //    parks idle, then exits cleanly when controller.requestStop() cancels signalTask.
    let controller = LiveWindowController()
    let idleMockBox = Mutex<MockLiveWindowHost?>(nil)
    let stopperTask = Task.detached {
      try? await LiveTestHelpers.waitUntil(timeout: .seconds(20)) {
        (idleMockBox.withLock { $0 }?.idleWaitCallCount ?? 0) >= 1
      }
      controller.requestStop()
    }
    let (_, stats) = try await runner.runSync {
      let config = LiveWindowConfig(
        title: "Signal Watcher Lifecycle",
        width: 240,
        height: 160,
        preferNativeWebGPU: false,
        visible: false
      )
      return try LiveWindowSession.runOnMainThread(
        config: config,
        controller: controller,
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          idleMockBox.withLock { $0 = mock }
          return mock
        },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
    }
    await stopperTask.value
    #expect(stats.framesPresented >= 1)
    #expect(stats.idleWaits >= 1)
    #expect(idleMockBox.withLock { $0 }?.closeCount == 1)

    // 2. Throwing onReady propagates error and still closes window + unlinks UDS socket.
    let sockPath = LiveTestHelpers.uniquePath(prefix: "sync-err", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }
    let mockBox = Mutex<MockLiveWindowHost?>(nil)

    let (_, caughtCode) = try await runner.runSync {
      let config = LiveWindowConfig(
        title: "Error Teardown",
        width: 240,
        height: 160,
        preferNativeWebGPU: false,
        inspectorSocketPath: sockPath,
        visible: false
      )
      do {
        _ = try LiveWindowSession.runOnMainThread(
          config: config,
          windowFactory: { cfg in
            let mock = MockLiveWindowHost(config: cfg)
            mockBox.withLock { $0 = mock }
            return mock
          },
          onReady: { _, _ in
            throw AwaiterTestError(code: 418)
          },
          makeRoot: { LiveSessionView(model: LiveSessionModel()) }
        )
        return 0
      } catch let err as AwaiterTestError {
        return err.code
      }
    }
    #expect(caughtCode == 418)
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test("LiveWindowSession.runOnMainThread drives AccessKit actions and tears down a11y pre-close")
  func runOnMainThreadA11yAndTeardownOrder() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let sharedDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let a11yClearedBeforeClose = Mutex(false)
    let runner = DedicatedAwaiterRunner(name: "test.live.a11y")
    defer { runner.executor.stop() }

    let (_, stats) = try await runner.runSync {
      let config = LiveWindowConfig(
        title: "Sync A11y Teardown",
        width: 360,
        height: 260,
        preferNativeWebGPU: false,
        visible: false,
        enableAccessibility: true
      )
      return try LiveWindowSession.runOnMainThread(
        config: config,
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(
            config: cfg,
            onBeforeClose: {
              a11yClearedBeforeClose.withLock { $0 = !sharedDriver.hasActionCallback }
            }
          )
          mockBox.withLock { $0 = mock }
          return mock
        },
        accessKitDriver: sharedDriver,
        onReady: { controller, _ in
          let mock = try #require(mockBox.withLock { $0 })
          try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.idleWaitCallCount >= 1 }
          let before = mock.presentCount
          let delivered = await LiveA11yTestHelpers.dispatchInBackground(
            AccessKitIncomingAction(targetID: ids.buttonID, action: .press),
            on: sharedDriver
          )
          #expect(delivered)
          try await LiveTestHelpers.waitUntil(timeout: .seconds(5)) { mock.presentCount > before }
          controller.requestStop()
        },
        makeRoot: { LiveSessionView(model: LiveSessionModel()) }
      )
    }

    #expect(stats.a11yUpdatesSubmitted >= 2)
    #expect(stats.a11yActionsDispatched == 1)
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
    #expect(a11yClearedBeforeClose.withLock { $0 })
    #expect(!sharedDriver.isClosed)
    #expect(!sharedDriver.hasActionCallback)
  }

  @Test("SerenaAppRunner.launch supports --help, --list-scenes, and headless snap/tree")
  func appRunnerLaunchHelpListAndHeadless() async throws {
    let snapPath = LiveTestHelpers.uniquePath(prefix: "launch-snap", ext: "png")
    let treePath = LiveTestHelpers.uniquePath(prefix: "launch-tree", ext: "json")
    defer {
      POSIXFileIO.removeIfExists(at: snapPath)
      POSIXFileIO.removeIfExists(at: treePath)
    }

    let scenes = Self.makeLaunchScenes()
    let help = try SerenaAppRunner.launch(
      scenes: scenes,
      arguments: ["serena-app", "--help"],
      executableName: "serena-app"
    )
    #expect(help.exitCode == 0)
    #expect(help.standardOutput.contains("Usage: serena-app"))

    let listed = try SerenaAppRunner.launch(
      scenes: scenes,
      arguments: ["serena-app", "--list-scenes"],
      executableName: "serena-app"
    )
    #expect(listed.exitCode == 0)
    #expect(listed.standardOutput.contains("\"primary\""))
    #expect(listed.standardOutput.contains("\"secondary\""))

    let runner = DedicatedAwaiterRunner(name: "test.runner.launch.headless")
    defer { runner.executor.stop() }

    let (_, headless) = try await runner.runSync {
      try SerenaAppRunner.launch(
        sceneName: "single",
        description: "Single scene",
        arguments: [
          "serena-app", "--headless", "--size", "240x160",
          "--snap", snapPath, "--tree", treePath, "--settle",
        ],
        executableName: "serena-app"
      ) {
        LiveSessionView(model: LiveSessionModel())
      }
    }
    #expect(headless.exitCode == 0)
    #expect(headless.sceneName == "single")
    #expect(headless.liveWindowStats == nil)
    #expect(headless.writtenFiles == [snapPath, treePath])
    let pngMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: snapPath))
    #expect(pngMeta.width == 240 && pngMeta.height == 160)
    let treeJSON = try POSIXFileIO.readUTF8(at: treePath)
    #expect(treeJSON.contains("status-label"))
  }

  @Test("SerenaAppRunner.launch runs live window with mock host and live inspector UDS")
  func appRunnerLaunchLiveWindowWithMock() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "launch-live", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let scenes = Self.makeLaunchScenes()
    let runner = DedicatedAwaiterRunner(name: "test.runner.launch.live")
    defer { runner.executor.stop() }

    let mockBox = Mutex<MockLiveWindowHost?>(nil)
    let (_, liveResult) = try await runner.runSync {
      try SerenaAppRunner.launchWithHooks(
        scenes: scenes,
        arguments: [
          "serena-app", "--window", "--scene", "secondary",
          "--size", "320x220", "--inspector-sock", sockPath,
        ],
        executableName: "serena-app",
        windowFactory: { cfg in
          let mock = MockLiveWindowHost(config: cfg)
          mockBox.withLock { $0 = mock }
          return mock
        },
        onInspectorReady: { _, _ in
          let client = try await InspectorClient.connect(to: .unixDomainSocket(path: sockPath))
          do {
            let ping = try await client.call(method: "inspector.ping")
            #expect(ping["version"] == .string("1.0"))
            let invoked = try await client.call(
              method: "action.invoke",
              params: .object(["key": .string("inc-button"), "action": .string("press")])
            )
            #expect(invoked["invoked"] == .bool(true))
            await client.close()
          } catch {
            await client.close()
            throw error
          }
        }
      )
    }
    #expect(liveResult.exitCode == 0)
    #expect(liveResult.sceneName == "secondary")
    let liveStats = try #require(liveResult.liveWindowStats)
    #expect(liveStats.videoDriver == "mock")
    #expect(liveStats.framesPresented >= 1)
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  private static func makeLaunchScenes() -> [AppSceneEntry<LiveSessionView>] {
    [
      AppSceneEntry(name: "primary", description: "Primary scene") {
        LiveSessionView(model: LiveSessionModel())
      },
      AppSceneEntry(name: "secondary", description: "Secondary scene") {
        LiveSessionView(model: LiveSessionModel())
      },
    ]
  }

  @AppActor
  private static func readOnAppActor() -> Int {
    77
  }
}
