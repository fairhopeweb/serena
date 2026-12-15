private import SerenaCore
private import SerenaDesktop
private import SerenaHost
private import SerenaHostSPI
private import SerenaRuntime
private import SerenaUI
private import Synchronization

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

private final class StaleDelegateProbe: Sendable {
  private let gate = OSConditionLock()
  private let armed = Mutex(false)
  private let shouldFire = Mutex(false)
  private let finished = Mutex(false)
  private let syncRejected = Mutex(false)
  private let asyncRejected = Mutex(false)

  /// Spawns an unstructured task inside Launch 1 so it inherits Launch 1's `@TaskLocal` sink.
  func registerInsideFirstLaunch() {
    Task {
      self.gate.withLock {
        self.armed.withLock { $0 = true }
        self.gate.signal()
      }
      while !self.shouldFire.withLock({ $0 }) {
        try? await Task.sleep(for: .milliseconds(2))
      }
      let syncAccepted = MainThreadBridge.run {
        preconditionFailure("Stale Launch 1 delegate executed during Launch 2")
      }
      self.syncRejected.withLock { $0 = !syncAccepted }
      do {
        _ = try await MainThreadBridge.runAsync {
          preconditionFailure("Stale Launch 1 async delegate executed during Launch 2")
        }
      } catch MainThreadBridge.Error.inactive {
        self.asyncRejected.withLock { $0 = true }
      } catch {
        preconditionFailure("Unexpected stale delegate error: \(error)")
      }
      self.finished.withLock { $0 = true }
    }
  }

  func waitUntilArmed() async {
    for _ in 0..<250 where !armed.withLock({ $0 }) {
      try? await Task.sleep(for: .milliseconds(2))
    }
    precondition(armed.withLock { $0 }, "Stale delegate failed to arm")
  }

  func fireAndVerifyRejected() async {
    shouldFire.withLock { $0 = true }
    for _ in 0..<250 where !finished.withLock({ $0 }) {
      try? await Task.sleep(for: .milliseconds(2))
    }
    precondition(finished.withLock { $0 }, "Stale delegate did not complete")
    precondition(syncRejected.withLock { $0 }, "Stale delegate sync run was not rejected")
    precondition(asyncRejected.withLock { $0 }, "Stale delegate async run was not rejected")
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
    let driverOverride = resolveVideoDriverOverride()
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
        await staleDelegate.waitUntilArmed()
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
