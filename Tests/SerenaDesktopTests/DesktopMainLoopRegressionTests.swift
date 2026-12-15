import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

private struct KeepAliveMainLoopApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 180, height: 120) { Text("Primary") }
      .keepAliveWhenAllWindowsClosed()
    Window("Detail", id: "detail", width: 180, height: 120, autoOpen: false) { Text("Detail") }
  }
}

extension DesktopMainLoopLifecycleTests {
  @Test("Mid-turn provider and payloadless controller wakes skip waitOnce via pre-scan epoch")
  func midTurnProviderAndPayloadlessWakeSkipSleep() async throws {
    let controller = DesktopAppController()
    let injectedWakes = Mutex(0)
    let waitsAtSecondInject = Mutex<Int?>(nil)
    let rearmsAtSecondInject = Mutex<Int?>(nil)

    _ = try await runOffCooperativePool(name: "test.mainloop.midturnwake") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(backend: "dummy", source: .none))
          host.onDrainBatch.withLock {
            $0 = {
              let step = injectedWakes.withLock { current -> Int in
                guard current < 2 else { return -1 }
                current += 1
                return current
              }
              if step == 1 {
                NativeEventLoopIntegration.shared.notifyActivated()
              } else if step == 2 {
                controller.wake()
                rearmsAtSecondInject.withLock { $0 = owner.rearmCount.withLock { $0 } }
                waitsAtSecondInject.withLock { $0 = owner.waitCount.withLock { $0 } }
              }
            }
          }
          return host
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in
              let done = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
                owner.rearmCount.withLock { $0 >= 2 }
              }
              #expect(done)
              #expect(owner.rearmCount.withLock { $0 } > owner.waitCount.withLock { $0 })
              controller.requestStop()
            },
            report: { $0 })
        }
      }
    }

    #expect(injectedWakes.withLock { $0 } == 2)
    #expect(rearmsAtSecondInject.withLock { $0 } != nil)
    #expect(waitsAtSecondInject.withLock { $0 } != nil)
  }

  @Test("Stop during resolve and pending backdrop updates register as runnable work")
  func stopDuringResolveAndBackdropPending() async throws {
    let controller = DesktopAppController()
    let resolveCancelled = Mutex(false)

    await #expect(throws: CancellationError.self) {
      _ = try await runOffCooperativePool(name: "test.mainloop.stopresolve") {
        let owner = FakeDesktopMainLoopOwner()
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller, windowFactory: nil,
          accessKitDriverFactory: nil, nativeSession: false, mainLoop: owner)
        return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
          try loop.run {
            controller.requestStop()
            do {
              try await Task.sleep(for: .seconds(5))
              Issue.record("Resolve task should have been cancelled")
            } catch is CancellationError {
              resolveCancelled.withLock { $0 = true }
              throw CancellationError()
            }
            let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
            return DesktopLaunchPlan(
              catalog: catalog, hooks: DesktopLoopHooks(), onWindowsReady: nil, report: { $0 })
          }
        }
      }
    }
    #expect(resolveCancelled.withLock { $0 })

    // Verify DesktopBackdrop.hasPending transitions cleanly before and after applyPending.
    let backdrop = DesktopBackdrop()
    #expect(!backdrop.hasPending)
    backdrop.request(.glass(style: .regular), mask: nil)
    #expect(backdrop.hasPending)
    let mockHost = MockDesktopWindowHost(config: WindowConfig(title: "B", width: 100, height: 100))
    backdrop.applyPending(on: mockHost)
    #expect(!backdrop.hasPending)
  }

  @Test("modeUnavailable before session creation fails queued runAsync without leaking")
  func modeUnavailableDuringResolveFailsQueuedRunAsync() async throws {
    let controller = DesktopAppController()
    let asyncRejected = Mutex(false)

    do {
      _ = try await runOffCooperativePool(name: "test.mainloop.modeunavail.nosession") {
        let owner = FakeDesktopMainLoopOwner()
        let loop = DesktopLifecycle<DesktopWindowStats>(
          options: Self.options, controller: controller, windowFactory: nil,
          accessKitDriverFactory: nil, nativeSession: false, mainLoop: owner)
        let commands = loop.commands
        return try MainThreadBridge.withSession(commands, nativeSession: false) {
          try loop.run {
            owner.forceModeUnavailableOnService.withLock { $0 = true }
            let queued = Task {
              do {
                _ = try await MainThreadBridge.runAsync { 1 }
              } catch MainThreadBridge.Error.inactive {
                asyncRejected.withLock { $0 = true }
              } catch {}
            }
            let enqueued = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
              commands.hasQueuedCommands
            }
            #expect(enqueued)
            owner.wakeSink.signal(.command)
            await queued.value
            try await Task.sleep(for: .seconds(5))
            let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
            return DesktopLaunchPlan(
              catalog: catalog, hooks: DesktopLoopHooks(), onWindowsReady: nil, report: { $0 })
          }
        }
      }
      Issue.record("Expected invalidConfiguration on modeUnavailable during resolve")
    } catch let error as DesktopAppError {
      guard case .invalidConfiguration(let detail) = error else {
        Issue.record("Unexpected error: \(error)")
        return
      }
      #expect(detail.contains("Default run-loop mode became unavailable"))
    }

    #expect(asyncRejected.withLock { $0 })
    #expect(!MainThreadBridge.run { Issue.record("Closed session accepted work") })
  }

  @Test("Background host close during waitOnce holds external wait lease until retirement ack")
  func backgroundCloseDuringWaitOnceDefersLeaseRelease() async throws {
    let hostBox = Mutex<FakeDisplaySourceHost?>(nil)
    let controller = DesktopAppController()
    let closedDuringWait = Mutex(false)
    let leaseHeldWhileRetiring = Mutex(false)
    let teardownDeferredUntilAck = Mutex(false)

    _ = try await runOffCooperativePool(name: "test.mainloop.bgclosewait") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(
              backend: "x11", source: .posixReadDescriptor(51, displayIdentity: 0x5100))
          ) {
            teardownDeferredUntilAck.withLock { $0 = !owner.hasPendingRetirements }
          }
          hostBox.withLock { $0 = host }
          return host
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { _ in
              owner.onWaitOnce.withLock {
                $0 = {
                  let first = closedDuringWait.withLock { current -> Bool in
                    guard !current else { return false }
                    current = true
                    return true
                  }
                  guard first, let host = hostBox.withLock({ $0 }) else { return }
                  host.close()
                }
              }
              controller.wake()
              defer {
                owner.onWaitOnce.withLock { $0 = nil }
                owner.acknowledgeAllRetirements()
                controller.requestStop()
              }
              let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 4_000) {
                owner.hasPendingRetirements
              }
              #expect(retiring)
              if let host = hostBox.withLock({ $0 }) {
                leaseHeldWhileRetiring.withLock {
                  $0 = host.activeExternalWaitCount > 0 && host.teardownCount == 0
                }
              }
            },
            report: { $0 })
        }
      }
    }

    let host = try #require(hostBox.withLock { $0 })
    #expect(closedDuringWait.withLock { $0 })
    #expect(leaseHeldWhileRetiring.withLock { $0 })
    #expect(teardownDeferredUntilAck.withLock { $0 })
    #expect(host.activeExternalWaitCount == 0)
    #expect(host.teardownCount == 1)
  }

  @Test("Pre-closed host during teardown releases display source without busy-spinning")
  func preClosedHostDuringTeardownDoesNotSpin() async throws {
    let hostBox = Mutex<FakeDisplaySourceHost?>(nil)
    let controller = DesktopAppController()
    let serviceTurns = Mutex(0)
    let releasedCount = Mutex(0)

    _ = try await runOffCooperativePool(name: "test.mainloop.preclosed") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(
              backend: "x11", source: .posixReadDescriptor(52, displayIdentity: 0x5200)))
          hostBox.withLock { $0 = host }
          return host
        },
        accessKitDriverFactory: nil,
        nativeSession: false,
        mainLoop: owner
      )
      defer {
        serviceTurns.withLock { $0 = owner.serviceCount.withLock { $0 } }
        releasedCount.withLock { $0 = owner.releasedDescriptors.withLock { $0.count } }
      }
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(SingleWindowLoopApp())
          let hooks = DesktopLoopHooks(onAfterEventLoopExit: {
            hostBox.withLock { $0 }?.close()
            try? await Task.sleep(for: .milliseconds(35))
            if owner.hasPendingRetirements {
              owner.acknowledgeAllRetirements()
            }
          })
          return DesktopLaunchPlan(
            catalog: catalog, hooks: hooks,
            onWindowsReady: { _ in controller.requestStop() },
            report: { $0 })
        }
      }
    }

    #expect(releasedCount.withLock { $0 } == 1)
    #expect(serviceTurns.withLock { $0 } < 100)
  }
}

private final class DeferredOpenBox: Sendable {
  let hosts = Mutex<[FakeDisplaySourceHost]>([])
  let created = Mutex(0)
  let deferredWhileRetiring = Mutex(false)
  let recordingBurst = Mutex(false)
  let burstServiceCounts = Mutex<[Int]>([])
}

extension DesktopMainLoopLifecycleTests {
  @Test("processRequests defers dynamic open until retirement ack and busy turns service main jobs")
  func deferredDynamicOpenAndBusyTurnMainService() async throws {
    let box = DeferredOpenBox()
    let controller = DesktopAppController()

    let stats = try await runOffCooperativePool(name: "test.mainloop.deferopen") {
      let owner = FakeDesktopMainLoopOwner()
      let loop = DesktopLifecycle<DesktopWindowStats>(
        options: Self.options, controller: controller,
        windowFactory: { config in
          let idx = box.created.withLock { current -> Int in
            let next = current
            current += 1
            return next
          }
          let host = FakeDisplaySourceHost(
            config: config,
            descriptor: DisplaySourceDescriptor(
              backend: "x11",
              source: .posixReadDescriptor(Int32(60 + idx), displayIdentity: UInt(0x6000 + idx))),
            maxDrainBatchOverride: 2)
          if idx == 0 {
            host.onDrainBatch.withLock {
              $0 = { [weak host] in
                guard box.recordingBurst.withLock({ $0 }),
                  host?.hasNonEmptyDesktopDisplayBacklog == true
                else {
                  return
                }
                let serviceCount = owner.serviceCount.withLock { $0 }
                box.burstServiceCounts.withLock { $0.append(serviceCount) }
              }
            }
          }
          box.hosts.withLock { $0.append(host) }
          return host
        },
        accessKitDriverFactory: nil, nativeSession: false, mainLoop: owner)
      return try MainThreadBridge.withSession(loop.commands, nativeSession: false) {
        try loop.run {
          let catalog = await AppSceneCatalog.resolve(KeepAliveMainLoopApp())
          return DesktopLaunchPlan(
            catalog: catalog, hooks: DesktopLoopHooks(),
            onWindowsReady: { handles in
              await Self.driveDeferredOpenAndBurst(
                primary: handles[0], owner: owner, box: box, controller: controller)
            },
            report: { $0 })
        }
      }
    }

    let counts = box.burstServiceCounts.withLock { $0 }
    #expect(stats.windowsOpened == 2)
    #expect(counts.count >= 4)
    for (previous, current) in zip(counts, counts.dropFirst()) {
      #expect(current > previous)
    }
    #expect(box.deferredWhileRetiring.withLock { $0 })
    #expect(box.hosts.withLock { $0.allSatisfy { $0.closeCount == 1 } })
  }

  private static func driveDeferredOpenAndBurst(
    primary: DesktopWindowHandle,
    owner: FakeDesktopMainLoopOwner,
    box: DeferredOpenBox,
    controller: DesktopAppController
  ) async {
    defer { controller.requestStop() }
    let openWindow = await primary.appHost.environment.openWindow

    box.recordingBurst.withLock { $0 = true }
    for i in 0..<8 {
      primary.host.enqueueSynthetic(.resize(width: Float(200 + i), height: 120))
    }
    let burstDrained = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      box.hosts.withLock { ($0.first?.hasNonEmptyDesktopDisplayBacklog ?? true) == false }
    }
    box.recordingBurst.withLock { $0 = false }
    #expect(burstDrained)

    primary.host.enqueueSynthetic(.closeRequested)
    let retiring = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      owner.hasPendingRetirements
    }
    #expect(retiring)
    await openWindow(id: "detail")
    try? await Task.sleep(for: .milliseconds(25))
    box.deferredWhileRetiring.withLock { $0 = box.hosts.withLock { $0.count == 1 } }

    owner.acknowledgeAllRetirements()
    let openedDetail = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
      box.hosts.withLock { $0.count == 2 }
    }
    #expect(openedDetail)
    Task {
      let retiringDetail = await waitUntilDesktopCondition(timeoutMilliseconds: 2_000) {
        owner.hasPendingRetirements
      }
      if retiringDetail { owner.acknowledgeAllRetirements() }
    }
  }
}
