import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

@Suite("MainThreadBridge slicing, sink precedence, and cancellation")
struct MainThreadBridgeTests {
  private static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 5,
      useMockLaunchContext: true)
  }

  @Test("Bounded FIFO command slicing preserves leftovers ahead of new arrivals and in finish")
  func boundedCommandSlicingAndFinish() {
    let commands = DesktopThreadCommands<Void>()
    let order = Mutex<[Int]>([])
    let loop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil)

    for index in 0..<10 {
      commands.enqueue { _ in order.withLock { $0.append(index) } }
    }
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    let firstSlice = commands.drainSlice(maxCount: 4)
    #expect(firstSlice.count == 4)
    for command in firstSlice { command(loop) }
    #expect(order.withLock { $0 } == [0, 1, 2, 3])
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    // New arrivals must stay behind remaining FIFO leftovers [4, 5, 6, 7, 8, 9].
    commands.enqueue { _ in order.withLock { $0.append(10) } }
    commands.enqueue { _ in order.withLock { $0.append(11) } }

    // Closing admission rejects new SDK submissions while keeping buffered leftovers in finish().
    #expect(!commands.finish())
    #expect(!commands.submit { done in done() })

    let secondSlice = commands.drainSlice(maxCount: 4)
    for command in secondSlice { command(loop) }
    #expect(order.withLock { $0 } == [0, 1, 2, 3, 4, 5, 6, 7])
    #expect(!commands.finish())

    let finalSlice = commands.drainSlice(maxCount: 64)
    for command in finalSlice { command(loop) }
    #expect(order.withLock { $0 } == Array(0..<12))
    #expect(!commands.hasQueuedCommands)
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }

  @Test("hasPending and finish track active suspended SDK calls and emit final closed wake")
  func activeSDKCallsAndClosedWake() async {
    let commands = DesktopThreadCommands<Void>()
    let wakeCount = Mutex(0)
    commands.wake.setPrimary(DesktopChannelWakeHandle { wakeCount.withLock { $0 += 1 } })
    let loop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false)

    let release = Mutex<(@Sendable () -> Void)?>(nil)
    let accepted = commands.submit { done in
      release.withLock { $0 = done }
    }
    #expect(accepted)
    #expect(commands.hasQueuedCommands)
    #expect(commands.hasPending)

    for command in commands.drainSlice(maxCount: 4) { command(loop) }
    let started = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      release.withLock { $0 != nil }
    }
    #expect(started)
    #expect(!commands.hasQueuedCommands)
    #expect(commands.hasPending)
    #expect(!commands.finish())

    let wakesBeforeDone = wakeCount.withLock { $0 }
    let done = release.withLock { current -> (@Sendable () -> Void)? in
      defer { current = nil }
      return current
    }
    done?()

    #expect(wakeCount.withLock { $0 } == wakesBeforeDone + 1)
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }

  @Test("A closed task-local sink never falls through to an active native session")
  func closedTaskLocalDoesNotFallThroughToNative() async throws {
    try await #require(processExitsWith: .success) {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = alarm(10)
      #endif
      try await Self.exerciseClosedTaskLocalPrecedence()
    }
  }

  private static func exerciseClosedTaskLocalPrecedence() async throws {
    let closedLocal = DesktopThreadCommands<Void>()
    precondition(closedLocal.finish())
    let liveNative = DesktopThreadCommands<Void>()
    defer { _ = liveNative.finish() }

    // Bound delegate captured from a closed session cannot target a later live session.
    let staleBoundSink = MainThreadBridge.$local.withValue(closedLocal) {
      MainThreadBridge.captureCurrentSink()
    }
    precondition(staleBoundSink != nil)

    let nativeReady = OSConditionLock()
    let nativePublished = Mutex(false)
    let releaseNative = Mutex(false)
    let observedFallback = Mutex(false)

    let sessionTask = Task {
      try await runOffCooperativePool(name: "test.bridge.nativehold") {
        try MainThreadBridge.withSession(liveNative, nativeSession: true) {
          nativeReady.withLock {
            nativePublished.withLock { $0 = true }
            nativeReady.signal()
            nativeReady.wait { !releaseNative.withLock { $0 } }
          }
        }
      }
    }

    let published = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      nativePublished.withLock { $0 }
    }
    precondition(published)

    defer {
      nativeReady.withLock {
        releaseNative.withLock { $0 = true }
        nativeReady.signal()
      }
    }

    precondition(staleBoundSink?.submit { done in done() } == false)

    let syncAccepted = MainThreadBridge.$local.withValue(closedLocal) {
      MainThreadBridge.run { observedFallback.withLock { $0 = true } }
    }
    precondition(!syncAccepted)

    let asyncRejected: Bool = await MainThreadBridge.$local.withValue(closedLocal) {
      do {
        _ = try await MainThreadBridge.runAsync {
          observedFallback.withLock { $0 = true }
          return 1
        }
        return false
      } catch MainThreadBridge.Error.inactive {
        return true
      } catch {
        return false
      }
    }
    precondition(asyncRejected)

    precondition(MainThreadBridge.run {})
    precondition(liveNative.hasQueuedCommands)
    _ = liveNative.drain()
    precondition(!observedFallback.withLock { $0 })

    nativeReady.withLock {
      releaseNative.withLock { $0 = true }
      nativeReady.signal()
    }
    try await sessionTask.value
  }

  @Test("Cooperative cancellation works before enqueue, while queued, and after suspension")
  func cooperativeCancellationStages() async throws {
    // 1. Cancelled before enqueue: zero commands queued and zero active calls.
    let preCancelSink = DesktopThreadCommands<Void>()
    let preCancelled = Task<Void, any Error> {
      try await MainThreadBridge.$local.withValue(preCancelSink) {
        await Task.yield()
        try await MainThreadBridge.runAsync {
          Issue.record("Pre-cancelled SDK operation should not run")
          return
        }
      }
    }
    preCancelled.cancel()
    await #expect(throws: CancellationError.self) {
      try await preCancelled.value
    }
    #expect(!preCancelSink.hasPending)
    #expect(preCancelSink.finish())

    // 2. Cancelled while queued before Thread 0 drains the command.
    let queuedSink = DesktopThreadCommands<Void>()
    let queuedLoop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false)
    let queuedTask = Task<Void, any Error> {
      try await MainThreadBridge.$local.withValue(queuedSink) {
        try await MainThreadBridge.runAsync {
          Issue.record("Queued cancelled SDK operation should not execute")
          return
        }
      }
    }
    let wasQueued = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      queuedSink.hasQueuedCommands
    }
    #expect(wasQueued)
    queuedTask.cancel()
    for command in queuedSink.drainSlice(maxCount: 8) { command(queuedLoop) }
    await #expect(throws: CancellationError.self) {
      try await queuedTask.value
    }
    let drained = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      !queuedSink.hasPending
    }
    #expect(drained)
    #expect(queuedSink.finish())

    // 3. Cancelled after suspension inside a live session.
    let controller = DesktopAppController()
    let entered = Mutex(false)
    _ = try await runOffCooperativePool(name: "test.bridge.cancel.suspended") {
      try DesktopAppLauncher.run(
        makeApp: { SingleWindowLoopApp() }, options: Self.options, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { _ in
          defer { controller.requestStop() }
          let task = Task {
            try await MainThreadBridge.runAsync {
              MainActor.preconditionIsolated()
              entered.withLock { $0 = true }
              try await Task.sleep(for: .seconds(5))
            }
          }
          let started = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            entered.withLock { $0 }
          }
          #expect(started)
          task.cancel()
          await #expect(throws: CancellationError.self) {
            try await task.value
          }
        })
    }
  }

  @Test("Concurrent native withSession throws invalidConfiguration without clearing active sink")
  func concurrentNativeSessionPreservesActiveSink() async throws {
    try await #require(processExitsWith: .success) {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = alarm(10)
      #endif
      let first = DesktopThreadCommands<Void>()
      let second = DesktopThreadCommands<Void>()
      defer {
        _ = first.finish()
        _ = second.finish()
      }

      try MainThreadBridge.withSession(first, nativeSession: true) {
        var rejected = false
        do {
          try MainThreadBridge.withSession(second, nativeSession: true) {
            preconditionFailure("Concurrent native session should not execute")
          }
        } catch DesktopAppError.invalidConfiguration("A desktop session is already running") {
          rejected = true
        }
        precondition(rejected)
        // Clearing local verifies the process-wide native sink is still bound to `first`.
        let stillActive = MainThreadBridge.$local.withValue(nil) {
          MainThreadBridge.run {}
        }
        precondition(stillActive)
        precondition(first.hasQueuedCommands)
        precondition(!second.hasPending)
        _ = first.drain()
      }
    }
  }

  @Test("closeAdmissionAndAbortPendingSDKCalls fails queued runAsync while keeping internal work")
  func abortQueuedSDKCallsPreservesInternalLifecycleCommands() async {
    let commands = DesktopThreadCommands<Void>()
    let internalRan = Mutex(false)
    let loop = DesktopLifecycle<Void>(
      options: Self.options, controller: DesktopAppController(), windowFactory: nil,
      accessKitDriverFactory: nil, nativeSession: false)

    commands.enqueue { _ in internalRan.withLock { $0 = true } }
    let queuedAsync = Task {
      try await MainThreadBridge.$local.withValue(commands) {
        try await MainThreadBridge.runAsync {
          Issue.record("Aborted runAsync should not execute")
          return 1
        }
      }
    }
    let queued = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      commands.hasPending && commands.hasQueuedCommands
    }
    #expect(queued)

    commands.closeAdmissionAndAbortPendingSDKCalls()

    await #expect(throws: MainThreadBridge.Error.inactive) {
      _ = try await queuedAsync.value
    }
    #expect(!commands.submit { done in done() })
    #expect(commands.hasQueuedCommands)

    for command in commands.drainSlice(maxCount: 8) { command(loop) }
    #expect(internalRan.withLock { $0 })
    #expect(!commands.hasPending)
    #expect(commands.finish())
  }
}
