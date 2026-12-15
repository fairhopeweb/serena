import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaHostSPI
import SerenaUI
import Synchronization
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

private struct LifecycleSpikeApp: App {
  var body: some Scene {
    Window("Primary", id: "primary", width: 200, height: 140) { Text("Primary") }
    Window("Detail", id: "detail", width: 200, height: 140, autoOpen: false) { Text("Detail") }
  }
}

@Suite("Main-actor SDKs during live desktop transitions")
struct MainThreadLifecycleSpikeTests {
  @Test("SDL boots, opens a peer, handles concurrent close and resize, then joins SDK work")
  func lifecycle() async throws {
    guard SDL3DynamicLoader().isAvailable else { return }
    // SDL owns one process-wide driver. The watchdog also bounds any native wait regression.
    try await #require(processExitsWith: .success) {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = alarm(5)
      #endif
      try await Self.exercise()
    }
  }

  private static func exercise() async throws {
    let steps = Mutex<[String]>([])
    let hosts = Mutex<[SDL3WindowHost]>([])
    let thread = SpikeDedicatedShellThread(name: "test.lifecycle")
    defer { thread.executor.stop() }
    let hooks = DesktopLoopHooks(
      onWindowBootstrap: { handle in
        guard handle.windowID == "detail" else { return }
        await MainActor.run { steps.withLock { $0.append("detail") } }
        try await MainThreadBridge.runAsync {
          MainActor.preconditionIsolated()
          await Task.yield()
          steps.withLock { $0.append("SDK") }
        }
        for host in hosts.withLock({ $0 }) {
          host.enqueueSynthetic(.liveResizeChange(true))
          host.enqueueSynthetic(.resize(width: 242, height: 145))
          host.enqueueSynthetic(.liveResizeChange(false))
          host.enqueueSynthetic(.closeRequested)
        }
      },
      onBeforeEventLoopStart: { _, _ in
        await MainActor.run { steps.withLock { $0.append("start") } }
      },
      onAfterEventLoopExit: {
        await MainActor.run { steps.withLock { $0.append("exit") } }
        precondition(MainThreadBridge.run { steps.withLock { $0.append("joined") } })
      })
    let (_, stats) = try await thread.run {
      try DesktopAppLauncher.run(
        makeApp: {
          await MainActor.run { steps.withLock { $0.append("resolve") } }
          return LifecycleSpikeApp()
        },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, videoDriverOverride: "dummy",
          enableAccessibility: false),
        hooks: hooks,
        windowFactory: { config in
          let host = try SDL3WindowHost(
            config: config, visible: false, videoDriverOverride: "dummy")
          hosts.withLock { $0.append(host) }
          return host
        },
        onWindowsReady: { handles in
          await handles[0].appHost.environment.openWindow(id: "detail")
        })
    }
    precondition(stats.windowsOpened == 2 && stats.eventsDispatched >= 4)
    precondition(hosts.withLock { $0.allSatisfy { !$0.windowState.isOpen } })
    let expected = ["resolve", "start", "detail", "SDK", "exit", "joined"]
    precondition(steps.withLock { $0 } == expected)
  }
}
