private import SerenaCore
private import SerenaDesktop
private import SerenaHost
private import SerenaHostSPI
private import SerenaRuntime
private import SerenaUI
private import Synchronization

#if canImport(Dispatch)
  private import Dispatch
#endif
#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

private enum ProbeError: Error, Equatable {
  case sdkFailure
}

/// Unmodified `@MainActor` SDK helper with real suspension and background reply, exercising
/// ordinary Swift concurrency without referencing `MainThreadBridge`.
@MainActor
private final class UnrelatedMainActorSDK {
  private let originThreadID: UInt64

  init(originThreadID: UInt64) {
    Self.assertInitialMainThread(originThreadID)
    self.originThreadID = originThreadID
  }

  func fetchWithRealSuspension(tag: String) async throws -> String {
    Self.assertInitialMainThread(originThreadID)
    let reply = await Task.detached(priority: .userInitiated) { () -> String in
      try? await Task.sleep(for: .milliseconds(5))
      return "reply:\(tag)"
    }.value
    Self.assertInitialMainThread(originThreadID)
    return reply
  }

  nonisolated static func assertInitialMainThread(_ originThreadID: UInt64) {
    MainActor.preconditionIsolated()
    precondition(
      NativeWorker.currentThreadID == originThreadID,
      "Expected physical initial thread \(originThreadID), got \(NativeWorker.currentThreadID)")
    #if canImport(Darwin)
      precondition(pthread_main_np() != 0, "Expected Darwin main thread")
    #endif
  }
}

private final class Probe: Sendable {
  let originThreadID: UInt64
  let videoDriverOverride: String?
  let hosts = Mutex<[SDL3WindowHost]>([])
  let steps = Mutex<[String]>([])
  let sdk = Mutex<UnrelatedMainActorSDK?>(nil)

  init(originThreadID: UInt64, videoDriverOverride: String?) {
    self.originThreadID = originThreadID
    self.videoDriverOverride = videoDriverOverride
  }

  @MainActor
  func mark(_ step: String) {
    UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
    precondition(MainThreadBridge.currentSession != nil, "Missing session for \(step)")
    steps.withLock { $0.append(step) }
  }

  func open(_ config: WindowConfig) throws -> any LiveWindowHost {
    precondition(NativeWorker.currentThreadID == originThreadID)
    #if canImport(Darwin)
      precondition(pthread_main_np() != 0)
    #endif
    let window = try SDL3WindowHost(
      config: config, visible: false, videoDriverOverride: videoDriverOverride)
    hosts.withLock { $0.append(window) }
    return window
  }

  func exerciseResolvePhase() async throws {
    await MainActor.run { mark("resolve") }
    let service = await MainActor.run { UnrelatedMainActorSDK(originThreadID: originThreadID) }
    sdk.withLock { $0 = service }
    let reply = try await service.fetchWithRealSuspension(tag: "resolve")
    precondition(reply == "reply:resolve", "Unexpected SDK reply: \(reply)")
    await MainActor.run { mark("resolve SDK") }

    let bridgeValue = try await MainThreadBridge.runAsync {
      UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
      try await Task.sleep(for: .milliseconds(2))
      UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
      self.mark("launch SDK")
      return 42
    }
    precondition(bridgeValue == 42)

    do {
      _ = try await MainThreadBridge.runAsync { () async throws -> Int in
        UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
        await Task.yield()
        throw ProbeError.sdkFailure
      }
      preconditionFailure("Expected MainThreadBridge.runAsync error to propagate")
    } catch let error as ProbeError {
      precondition(error == .sdkFailure)
    }

    try await exerciseCooperativeCancellation()
  }

  private func exerciseCooperativeCancellation() async throws {
    let entered = Mutex(false)
    let cancelledTask = Task {
      try await MainThreadBridge.runAsync {
        UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
        entered.withLock { $0 = true }
        try await Task.sleep(for: .seconds(5))
      }
    }
    for _ in 0..<200 where !entered.withLock({ $0 }) {
      try await Task.sleep(for: .milliseconds(2))
    }
    precondition(entered.withLock({ $0 }), "Suspended bridge call did not start")
    cancelledTask.cancel()
    do {
      try await cancelledTask.value
      preconditionFailure("Expected suspended bridge call to observe cancellation")
    } catch is CancellationError {
      // Expected cooperative cancellation.
    }
  }

  func closeBoth() async throws {
    await MainActor.run { mark("detail") }
    if let service = sdk.withLock({ $0 }) {
      let reply = try await service.fetchWithRealSuspension(tag: "detail")
      precondition(reply == "reply:detail")
    }
    try await MainThreadBridge.runAsync {
      UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
      await Task.yield()
      UnrelatedMainActorSDK.assertInitialMainThread(self.originThreadID)
      self.mark("detail SDK")
    }
    let windows = hosts.withLock { $0 }
    precondition(windows.count == 2)
    for window in windows {
      window.enqueueSynthetic(.liveResizeChange(true))
      window.enqueueSynthetic(.resize(width: 203, height: 117))
      window.enqueueSynthetic(.liveResizeChange(false))
      window.enqueueSynthetic(.closeRequested)
    }
  }
}

private struct ProbeApp: App {
  var probe = Probe(originThreadID: 0, videoDriverOverride: nil)

  var body: some Scene {
    Window("Primary", id: "primary", width: 200, height: 110) { Text("Primary") }
    Window("Detail", id: "detail", width: 200, height: 110, autoOpen: false) {
      Text("Detail").task {
        do { try await probe.closeBoth() } catch { fatalError("Bridge failed: \(error)") }
      }
    }
  }
}

private final class SecondLaunchFlags: Sendable {
  let joinedSuspended = Mutex(false)
  let nestedRejected = Mutex(false)
}

/// A callback registered by one session can arrive on a foreign thread in another.
private final class StaleDelegateProbe: Sendable {
  private typealias Callback = @Sendable () -> Task<Void, Never>
  private let callback = Mutex<Callback?>(nil)

  func registerInsideFirstLaunch() {
    guard let session = MainThreadBridge.currentSession else {
      preconditionFailure("Missing active session at registration")
    }
    callback.withLock { save in
      save = {
        precondition(MainThreadBridge.currentSession == nil)
        precondition(!MainThreadBridge.run { preconditionFailure("Stale main callback accepted") })
        precondition(!session.run { preconditionFailure("Stale delegate accepted") })
        return Task {
          precondition(MainThreadBridge.currentSession == nil)
          do {
            _ = try await MainThreadBridge.runAsync { 1 }
            preconditionFailure("Child task inherited an unrelated launch")
          } catch MainThreadBridge.Error.inactive {
            // No session can be inferred from delivery on the main thread.
          } catch {
            preconditionFailure("Unexpected unbound task error")
          }
          do {
            _ = try await session.runAsync { 1 }
            preconditionFailure("Stale async delegate accepted")
          } catch MainThreadBridge.Error.inactive {
            // A captured session stays closed across subsequent launches.
          } catch {
            preconditionFailure("Unexpected stale session error")
          }
        }
      }
    }
  }

  func fireAndVerifyRejected() async {
    guard let saved = callback.withLock({ $0 }),
      let current = MainThreadBridge.currentSession
    else { preconditionFailure("Missing captured delegate destination") }
    let workerChild = Mutex<Task<Void, Never>?>(nil)
    let worker = NativeWorker(name: "lifecycle.external.callback") {
      precondition(MainThreadBridge.currentSession == nil)
      precondition(!MainThreadBridge.run { preconditionFailure("Unbound callback accepted") })
      let child = saved()
      workerChild.withLock { $0 = child }
      precondition(current.run { MainActor.preconditionIsolated() })
    }
    guard let worker else { preconditionFailure("Could not start delegate worker") }
    worker.join()
    guard let task = workerChild.withLock({ $0 }) else {
      preconditionFailure("Missing worker task")
    }
    await task.value
    #if canImport(Dispatch)
      let child = await withCheckedContinuation { reply in
        DispatchQueue.main.async { reply.resume(returning: saved()) }
      }
      await child.value
    #endif
  }
}

/// A self-resubmitting command must not starve an unrelated main job in a windowless turn.
@MainActor
private final class BusyTurnProbe {
  private var count = 0
  private var served = false

  func submit() {
    if count == 0 { Task { @MainActor in self.served = true } }
    count += 1
    precondition(count < 10_000, "Busy bridge traffic starved the main actor")
    if !served { precondition(MainThreadBridge.run { self.submit() }) }
  }
}

/// Process entry point verifying ordinary live launches outside Swift Testing's main executor.
@main
struct LifecycleProbe {
  static func main() throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      _ = alarm(10)
    #endif
    let originThreadID = NativeWorker.currentThreadID
    #if canImport(Darwin)
      precondition(pthread_main_np() != 0, "LifecycleProbe must start on OS Thread 0")
    #endif
    if CommandLine.arguments.contains("--storage") {
      try desktopWindowLoopMetadataAndFlush()
      print("Desktop metadata, scene phase and storage flush verified on SDL")
      return
    }
    if CommandLine.arguments.contains("--drivers") {
      try verifyDriverAdmission()
      print("Driver admission verified")
      return
    }
    let driverOverride = resolveVideoDriverOverride()
    #if os(Linux) || os(Windows)
      if CommandLine.arguments.contains("--idle-stop") {
        #if os(Linux)
          // The external supervisor owns the timeout so the idle sample has no child timer.
          _ = alarm(0)
        #endif
        try runIdleStopProbe(driver: driverOverride)
        return
      }
    #endif
    let staleDelegate = StaleDelegateProbe()

    verifyInactiveOutsideSession()
    let primaryStats = try runPrimaryLaunch(
      originThreadID: originThreadID,
      driverOverride: driverOverride,
      staleDelegate: staleDelegate)
    verifyInactiveOutsideSession()
    try runWindowlessSecondLaunch(
      originThreadID: originThreadID,
      driverOverride: driverOverride,
      staleDelegate: staleDelegate)
    verifyInactiveOutsideSession()

    #if os(macOS)
      try MacLifecycleProbe.exerciseDock()
      if SerenaConfiguration.environmentVariable("SERENA_MENU_SPIKE") == "1" {
        try MacLifecycleProbe.exerciseMenu()
      }
    #endif
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      _ = alarm(0)
    #endif
    print(
      "Lifecycle probe passed on \(primaryStats.videoDriver) "
        + "(\(primaryStats.windowsOpened) windows, \(primaryStats.eventsDispatched) events, "
        + "sequential second launch verified)")
  }

  private static func resolveVideoDriverOverride() -> String? {
    if let explicit = SerenaConfiguration.environmentVariable("SERENA_LIFECYCLE_VIDEO_DRIVER"),
      !explicit.isEmpty
    {
      return explicit
    }
    #if os(Linux)
      if let display = SerenaConfiguration.environmentVariable("DISPLAY"), !display.isEmpty {
        return "x11"
      }
      if let wayland = SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY"),
        !wayland.isEmpty
      {
        return nil
      }
      return "dummy"
    #else
      return nil
    #endif
  }

  private static func verifyInactiveOutsideSession() {
    precondition(!MainThreadBridge.run { preconditionFailure("Inactive run executed") })
    let threwInactive = MainThreadAwaiter.wait {
      do {
        _ = try await MainThreadBridge.runAsync { 1 }
        return false
      } catch MainThreadBridge.Error.inactive {
        return true
      } catch {
        return false
      }
    }
    precondition(threwInactive, "Expected MainThreadBridge.runAsync to throw .inactive")
  }

  private static func runPrimaryLaunch(
    originThreadID: UInt64,
    driverOverride: String?,
    staleDelegate: StaleDelegateProbe
  ) throws -> DesktopWindowStats {
    let probe = Probe(originThreadID: originThreadID, videoDriverOverride: driverOverride)
    let hooks = DesktopLoopHooks(
      onWindowBootstrap: { handle in
        await MainActor.run { probe.mark(handle.windowID + " bootstrap") }
      },
      onBeforeEventLoopStart: { _, _ in
        await MainActor.run { probe.mark("start") }
      },
      onAfterEventLoopExit: {
        await MainActor.run { probe.mark("shutdown") }
        do {
          try await MainThreadBridge.runAsync {
            UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
            try await Task.sleep(for: .milliseconds(5))
            UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
            probe.mark("shutdown async SDK")
          }
        } catch {
          fatalError("Shutdown async SDK failed: \(error)")
        }
        let accepted = MainThreadBridge.run { probe.mark("final SDK") }
        precondition(accepted)
      })
    let stats = try DesktopAppLauncher.run(
      makeApp: {
        staleDelegate.registerInsideFirstLaunch()
        try await MainThreadBridge.runAsync { BusyTurnProbe().submit() }
        try await probe.exerciseResolvePhase()
        var app = ProbeApp()
        app.probe = probe
        return app
      },
      options: DesktopLaunchOptions(
        preferNativeWebGPU: false, visible: false, videoDriverOverride: driverOverride,
        enableAccessibility: false),
      hooks: hooks,
      windowFactory: { try probe.open($0) },
      onWindowsReady: { handles in
        let primary = handles[0]
        await MainActor.run { probe.mark("ready") }
        await primary.appHost.environment.openWindow(id: "detail")
        primary.host.enqueueSynthetic(.resize(width: 210, height: 120))
      })

    if let expectedDriver = driverOverride {
      precondition(stats.videoDriver == expectedDriver, "Unexpected driver: \(stats.videoDriver)")
    } else {
      #if os(macOS)
        precondition(stats.videoDriver == "cocoa", "Unexpected driver: \(stats.videoDriver)")
      #elseif os(Windows)
        precondition(stats.videoDriver == "windows", "Unexpected driver: \(stats.videoDriver)")
      #endif
    }
    precondition(stats.windowsOpened == 2)
    precondition(stats.eventsDispatched >= 5, "Received \(stats.eventsDispatched) events")
    precondition(probe.hosts.withLock { $0.allSatisfy { !$0.windowState.isOpen } })
    let expected = [
      "resolve", "resolve SDK", "launch SDK", "primary bootstrap", "start", "ready",
      "detail bootstrap", "detail", "detail SDK", "shutdown", "shutdown async SDK", "final SDK",
    ]
    let steps = probe.steps.withLock { $0 }
    precondition(steps == expected, "Unexpected lifecycle order: \(steps)")
    return stats
  }

  private static func runWindowlessSecondLaunch(
    originThreadID: UInt64,
    driverOverride: String?,
    staleDelegate: StaleDelegateProbe
  ) throws {
    let controller = DesktopAppController()
    let flags = SecondLaunchFlags()
    let reportValue: String = try DesktopAppLauncher.run(
      options: DesktopLaunchOptions(
        preferNativeWebGPU: false, visible: false, videoDriverOverride: driverOverride,
        enableAccessibility: false),
      controller: controller,
      windowFactory: nil
    ) {
      let sdk = await MainActor.run { UnrelatedMainActorSDK(originThreadID: originThreadID) }
      let reply = try await sdk.fetchWithRealSuspension(tag: "daemon")
      precondition(reply == "reply:daemon")
      var catalog = SceneCatalog(windows: [])
      catalog.isDaemonMode = true
      let hooks = DesktopLoopHooks(onBeforeEventLoopStart: { _, ctrl in
        await staleDelegate.fireAndVerifyRejected()
        try await MainThreadBridge.runAsync {
          UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
          await Task.yield()
          ctrl.requestStop()
        }
      })
      return DesktopLaunchPlan(catalog: catalog, hooks: hooks, onWindowsReady: nil) { _ in
        await Self.joinSuspendedCallAcrossClosure(originThreadID: originThreadID, flags: flags)
        return "second-launch-ok"
      }
    }
    precondition(reportValue == "second-launch-ok")
    precondition(flags.joinedSuspended.withLock { $0 }, "Suspended shutdown call was not joined")
    precondition(
      flags.nestedRejected.withLock { $0 }, "Nested post-closure submission was not rejected")
  }

  private static func joinSuspendedCallAcrossClosure(
    originThreadID: UInt64,
    flags: SecondLaunchFlags
  ) async {
    let entered = Mutex(false)
    Task {
      try? await MainThreadBridge.runAsync {
        UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
        entered.withLock { $0 = true }
        for _ in 0..<250 {
          if !MainThreadBridge.run({}) {
            let rejectedAgain = !MainThreadBridge.run {
              preconditionFailure("Post-closure nested call ran")
            }
            precondition(rejectedAgain)
            flags.nestedRejected.withLock { $0 = true }
            break
          }
          try? await Task.sleep(for: .milliseconds(2))
        }
        UnrelatedMainActorSDK.assertInitialMainThread(originThreadID)
        flags.joinedSuspended.withLock { $0 = true }
      }
    }
    for _ in 0..<250 where !entered.withLock({ $0 }) {
      try? await Task.sleep(for: .milliseconds(2))
    }
    precondition(entered.withLock { $0 }, "Suspended report-phase call did not enter")
  }
}
