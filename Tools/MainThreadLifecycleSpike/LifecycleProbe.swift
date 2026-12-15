#if os(macOS)
  private import Darwin
  private import SerenaCore
  private import SerenaDesktop
  private import SerenaHost
  private import SerenaHostSPI
  private import SerenaUI
  private import Synchronization

  private final class Probe: Sendable {
    let hosts = Mutex<[SDL3WindowHost]>([])
    let steps = Mutex<[String]>([])

    @MainActor
    func mark(_ step: String) {
      precondition(pthread_main_np() != 0)
      steps.withLock { $0.append(step) }
    }

    func open(_ config: WindowConfig) throws -> any LiveWindowHost {
      precondition(pthread_main_np() != 0)
      let window = try SDL3WindowHost(config: config, visible: false)
      hosts.withLock { $0.append(window) }
      return window
    }

    func closeBoth() async throws {
      await MainActor.run { mark("detail") }
      try await MainThreadBridge.runAsync {
        await Task.yield()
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
    var probe = Probe()

    var body: some Scene {
      Window("Primary", id: "primary", width: 200, height: 110) { Text("Primary") }
      Window("Detail", id: "detail", width: 200, height: 110, autoOpen: false) {
        Text("Detail").task {
          do { try await probe.closeBoth() } catch { fatalError("Bridge failed: \(error)") }
        }
      }
    }
  }

  /// A process entry point runs outside the Swift Testing runner's main-actor callback.
  @main
  struct LifecycleProbe {
    static func main() throws {
      _ = alarm(5)
      let probe = Probe()
      let hooks = DesktopLoopHooks(
        onWindowBootstrap: { handle in
          await MainActor.run { probe.mark(handle.windowID + " bootstrap") }
        },
        onBeforeEventLoopStart: { _, _ in
          await MainActor.run { probe.mark("start") }
        },
        onAfterEventLoopExit: {
          await MainActor.run { probe.mark("shutdown") }
          let accepted = MainThreadBridge.run { probe.mark("final SDK") }
          precondition(accepted)
        })
      let stats = try DesktopAppLauncher.run(
        makeApp: {
          await MainActor.run { probe.mark("resolve") }
          try await MainThreadBridge.runAsync { probe.mark("launch SDK") }
          var app = ProbeApp()
          app.probe = probe
          return app
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, enableAccessibility: false),
        hooks: hooks, windowFactory: { try probe.open($0) },
        onWindowsReady: { handles in
          let primary = handles[0]
          await MainActor.run { probe.mark("ready") }
          await primary.appHost.environment.openWindow(id: "detail")
          primary.host.enqueueSynthetic(.resize(width: 210, height: 120))
        })
      precondition(stats.videoDriver == "cocoa" && stats.windowsOpened == 2)
      precondition(stats.eventsDispatched >= 5, "Received \(stats.eventsDispatched) events")
      precondition(probe.hosts.withLock { $0.allSatisfy { !$0.windowState.isOpen } })
      let expected = [
        "resolve", "launch SDK", "primary bootstrap", "start", "ready", "detail bootstrap",
        "detail", "detail SDK", "shutdown", "final SDK",
      ]
      let steps = probe.steps.withLock { $0 }
      precondition(steps == expected, "Unexpected lifecycle order: \(steps)")
      _ = alarm(0)
      print("Cocoa lifecycle passed with \(stats.eventsDispatched) events")
    }
  }
#else
  private import SerenaDesktop
  private import Synchronization

  #if canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  /// Verify the actual synchronous launch path without Swift Testing's main executor.
  @main
  struct LifecycleProbe {
    private enum Exit: Error { case verified }

    static func main() throws {
      #if canImport(Glibc) || canImport(Musl)
        _ = alarm(5)
      #endif
      let synchronous = Mutex(false)
      do {
        let _: Bool = try DesktopAppLauncher.run(
          controller: DesktopAppController(), windowFactory: nil
        ) {
          do {
            try await MainThreadBridge.runAsync { await Task.yield() }
            preconditionFailure("Unsupported async SDK work was accepted")
          } catch MainThreadBridge.Error.unsupportedPlatform {
            let accepted = MainThreadBridge.run { synchronous.withLock { $0 = true } }
            precondition(accepted)
          }
          throw Exit.verified
        }
      } catch Exit.verified {
        precondition(synchronous.withLock { $0 })
      }
      print("Synchronous SDL launch rejected suspended SDK work")
    }
  }
#endif
