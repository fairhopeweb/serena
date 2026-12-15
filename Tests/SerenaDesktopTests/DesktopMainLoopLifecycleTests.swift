import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

private struct TwoWindowApp: App {
  var body: some Scene {
    Window("First", id: "first", width: 180, height: 120) { Text("First") }
    Window("Second", id: "second", width: 180, height: 120) { Text("Second") }
  }
}

private struct DynamicMainLoopApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 120) { Text("Primary") }
    Window("Detail", id: "detail", width: 180, height: 120, autoOpen: false) { Text("Detail") }
  }
}

@Suite("DesktopLifecycle MainLoopOwner integration", .serialized)
struct DesktopMainLoopLifecycleTests {
  static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, visible: false, enableAccessibility: false,
      maxDurationSeconds: 5, useMockLaunchContext: true)
  }

  @Test("Deferred host close waits for display-source retirement acknowledgement")
  func deferredHostCloseWaitsForRetirement() async throws {
    let hostBox = Mutex<FakeDisplaySourceHost?>(nil)
    let controller = DesktopAppController()
    let releaseSeenBeforeClose = Mutex(false)
    let closedAfterAck = Mutex(false)

    let stats = try await runOffCooperativePool(name: "test.mainloop.retire") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(
              backend: "x11", source: .posixReadDescriptor(11, displayIdentity: 0x1001))
          ) {
            closedAfterAck.withLock { $0 = !owner.hasPendingRetirements }
          }
          hostBox.withLock { $0 = host }
          return host
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      Task {
        let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
          owner.hasPendingRetirements
        }
        #expect(retiring)
        let host = hostBox.withLock { $0 }
        releaseSeenBeforeClose.withLock { $0 = host?.closeCount == 0 }
        #expect(host?.hasExternalWakeSink == false)
        owner.acknowledgeAllRetirements()
      }
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in controller.requestStop() },
            report: { $0 })
        }
      }
    }

    let host = try #require(hostBox.withLock { $0 })
    #expect(stats.windowsOpened == 1)
    #expect(releaseSeenBeforeClose.withLock { $0 })
    #expect(closedAfterAck.withLock { $0 })
    #expect(host.closeCount == 1)
    #expect(host.activeExternalWaitCount == 0)
  }

  @Test("Second initial window display-source registration failure rolls back first window")
  func initialBatchRegistrationFailureRollback() async throws {
    let hosts = Mutex<[FakeDisplaySourceHost]>([])
    let created = Mutex(0)
    let controller = DesktopAppController()

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.rollback") {
        let owner = FakeDesktopMainLoopOwner()
        owner.failRegisterAtIndex.withLock { $0 = 1 }
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller,
          windowFactory: { config in
            let idx = created.withLock { current -> Int in
              let next = current
              current += 1
              return next
            }
            let host = FakeDisplaySourceHost(
              config: config,
              descriptor: DisplaySourceDescriptor(
                backend: "x11",
                source: .posixReadDescriptor(
                  Int32(20 + idx), displayIdentity: UInt(0x2000 + idx)))
            )
            hosts.withLock { $0.append(host) }
            return host
          },
          accessKitDriverFactory: nil,
          nativeSession: false,
          mainLoop: owner
        )
        Task {
          let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            owner.hasPendingRetirements
          }
          if retiring { owner.acknowledgeAllRetirements() }
        }
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            let catalog = await AppSceneCatalog.resolve(TwoWindowApp())
            return DesktopLaunchPlan(
              catalog: catalog, hooks: DesktopLoopHooks(), onWindowsReady: nil, report: { $0 })
          }
        }
      }
      Issue.record("Expected DesktopAppError.invalidConfiguration on registration failure")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected DesktopAppError: \(error)")
        return
      }
      #expect(detail.contains("TestOS/x11"))
    }

    let opened = hosts.withLock { $0 }
    #expect(opened.count == 2)
    #expect(opened.allSatisfy { $0.closeCount == 1 && !$0.hasExternalWakeSink })
  }

  @Test("Dynamic display-source failure stops cleanly while joining accepted suspended SDK work")
  func dynamicRegistrationFailureJoinsSuspendedBridgeCall() async throws {
    let hosts = Mutex<[FakeDisplaySourceHost]>([])
    let created = Mutex(0)
    let controller = DesktopAppController()
    let suspendedJoined = Mutex(false)

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.dynamicfail") {
        let owner = FakeDesktopMainLoopOwner()
        owner.failRegisterAtIndex.withLock { $0 = 1 }
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller,
          windowFactory: { config in
            let idx = created.withLock { current -> Int in
              let next = current
              current += 1
              return next
            }
            let host = FakeDisplaySourceHost(
              config: config,
              descriptor: DisplaySourceDescriptor(
                backend: "x11",
                source: .posixReadDescriptor(
                  Int32(30 + idx), displayIdentity: UInt(0x3000 + idx)))
            )
            hosts.withLock { $0.append(host) }
            return host
          },
          accessKitDriverFactory: nil,
          nativeSession: false,
          mainLoop: owner
        )
        Task {
          let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
            owner.hasPendingRetirements
          }
          if retiring { owner.acknowledgeAllRetirements() }
        }
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            let catalog = await AppSceneCatalog.resolve(DynamicMainLoopApp())
            let hooks = DesktopLoopHooks(onAfterEventLoopExit: {
              try? await MainThreadBridge.runAsync {
                try? await Task.sleep(for: .milliseconds(10))
                suspendedJoined.withLock { $0 = true }
              }
            })
            return DesktopLaunchPlan(
              catalog: catalog, hooks: hooks,
              onWindowsReady: { handles in
                await handles[0].appHost.environment.openWindow(id: "detail")
              },
              report: { $0 })
          }
        }
      }
      Issue.record("Expected dynamic display-source registration failure")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected DesktopAppError: \(error)")
        return
      }
      #expect(detail.contains("TestOS/x11"))
    }

    #expect(suspendedJoined.withLock { $0 })
    let opened = hosts.withLock { $0 }
    #expect(opened.count == 2)
    #expect(opened.allSatisfy { $0.closeCount == 1 })
  }

  @Test("modeUnavailable releases display sources before close, fails queued runAsync, and stops")
  func modeUnavailableExitsWithoutSpinning() async throws {
    let hostBox = Mutex<FakeDisplaySourceHost?>(nil)
    let observedServices = Mutex(0)
    let shutdownOrder = Mutex<[String]>([])
    let queuedAsyncRejected = Mutex(false)
    let controller = DesktopAppController()

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.modeunavailable") {
        let owner = FakeDesktopMainLoopOwner()
        owner.onReleaseDescriptor.withLock {
          $0 = { _ in shutdownOrder.withLock { $0.append("release-source") } }
        }
        owner.onShutdown.withLock {
          $0 = { shutdownOrder.withLock { $0.append("mainloop-shutdown") } }
        }
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller,
          windowFactory: { config in
            let host = FakeDisplaySourceHost(
              config: config,
              descriptor: DisplaySourceDescriptor(
                backend: "x11", source: .posixReadDescriptor(44, displayIdentity: 0x4400))
            ) {
              shutdownOrder.withLock { $0.append("host-close") }
            }
            hostBox.withLock { $0 = host }
            return host
          },
          accessKitDriverFactory: nil,
          nativeSession: false,
          mainLoop: owner
        )
        defer { observedServices.withLock { $0 = owner.serviceCount.withLock { $0 } } }
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
            return DesktopLaunchPlan(
              catalog: catalog, hooks: DesktopLoopHooks(),
              onWindowsReady: { _ in
                owner.forceModeUnavailableOnService.withLock { $0 = true }
                let queued = Task {
                  do {
                    _ = try await MainThreadBridge.runAsync { 1 }
                  } catch MainThreadBridge.Error.inactive {
                    queuedAsyncRejected.withLock { $0 = true }
                  } catch {}
                }
                owner.wakeSink.signal(.general)
                await queued.value
              },
              report: { $0 })
          }
        }
      }
      Issue.record("Expected DesktopAppError.invalidConfiguration for modeUnavailable")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected DesktopAppError: \(error)")
        return
      }
      #expect(detail.contains("Default run-loop mode became unavailable"))
    }

    #expect(hostBox.withLock { $0?.closeCount } == 1)
    #expect(observedServices.withLock { $0 } < 500)
    #expect(queuedAsyncRejected.withLock { $0 })
    let events = shutdownOrder.withLock { $0 }
    let releaseIdx = try #require(events.firstIndex(of: "release-source"))
    let shutdownIdx = try #require(events.firstIndex(of: "mainloop-shutdown"))
    let closeIdx = try #require(events.firstIndex(of: "host-close"))
    #expect(releaseIdx < shutdownIdx)
    #expect(shutdownIdx < closeIdx)
    #expect(!MainThreadBridge.run { Issue.record("Late run after modeUnavailable") })
    await #expect(throws: MainThreadBridge.Error.inactive) {
      _ = try await MainThreadBridge.runAsync { 1 }
    }
  }

  @Test("Pre-sleep wake arriving during rearm skips waitOnce via epoch check")
  func preSleepWakeSkipsSleep() async throws {
    let controller = DesktopAppController()
    let waitsObserved = Mutex(0)
    let rearmsObserved = Mutex(0)

    _ = try await runOffCooperativePool(name: "test.mainloop.presleep") {
      let owner = FakeDesktopMainLoopOwner()
      owner.injectWakeOnRearm.withLock { $0 = true }
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(backend: "dummy", source: .none)
          )
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      defer {
        waitsObserved.withLock { $0 = owner.waitCount.withLock { $0 } }
        rearmsObserved.withLock { $0 = owner.rearmCount.withLock { $0 } }
      }
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in
              let sawRearm = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
                owner.rearmCount.withLock { $0 >= 1 }
              }
              #expect(sawRearm)
              controller.requestStop()
            },
            report: { $0 })
        }
      }
    }

    #expect(rearmsObserved.withLock { $0 } >= 1)
    #expect(rearmsObserved.withLock { $0 } > waitsObserved.withLock { $0 })
  }
}
