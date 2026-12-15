#if os(Linux) || os(Windows)
  private import SerenaCore
  private import SerenaDesktop
  private import SerenaUI
  #if os(Windows)
    private import CSerenaWindowsProbe
  #endif

  private struct IdleApp: App {
    var body: some Scene {
      Window("Shutdown", id: "shutdown", width: 160, height: 100) { Text("Waiting") }
    }
  }

  /// This launch has no deadline or periodic task. Only the external signal or posted
  /// thread message can terminate it after the initial frame settles.
  func runIdleStopProbe(driver: String?) throws {
    #if os(Windows)
      precondition(serena_probe_queue_isolation())
    #endif
    let controller = DesktopAppController()
    let stats = try DesktopAppLauncher.run(
      makeApp: {
        #if os(Windows)
          try await verifyWindowsMessages(windowless: true)
        #endif
        return IdleApp()
      },
      options: DesktopLaunchOptions(
        preferNativeWebGPU: false, visible: false, videoDriverOverride: driver,
        enableAccessibility: false),
      controller: controller,
      onWindowsReady: { _ in
        #if os(Windows)
          try await verifyWindowsMessages(windowless: false)
          let tid = await MainActor.run { NativeWorker.currentThreadID }
          try await Task.sleep(for: .milliseconds(300))
          precondition(serena_probe_post_quit(UInt32(tid)))
        #else
          print("Waiting for termination signal")
        #endif
      })
    precondition(stats.windowsOpened == 1 && stats.idleWaits > 0)
    precondition(controller.isStopRequested)
    precondition(stats.videoDriver == (driver ?? "windows"))
    print("Idle stop verified on \(stats.videoDriver)")
  }

  #if os(Windows)
    @MainActor
    private func verifyWindowsMessages(windowless: Bool) async throws {
      precondition(serena_probe_begin())
      defer { serena_probe_end() }
      for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(5))
        if serena_probe_delivered() {
          print("Unicode and thread message delivery verified, windowless = \(windowless)")
          return
        }
      }
      preconditionFailure("Win32 message was lost or corrupted")
    }
  #endif
#endif
