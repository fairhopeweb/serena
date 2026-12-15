private import SerenaDesktop
private import SerenaHost
private import SerenaUI
private import Synchronization

private struct DriverApp: App {
  var body: some Scene {
    Window("Driver", id: "driver", width: 160, height: 100) { Text("Driver") }
  }
}

func verifyDriverAdmission() throws {
  let constructed = Mutex(false)
  do {
    try DesktopAppLauncher.run(
      makeApp: {
        constructed.withLock { $0 = true }
        return DriverApp()
      },
      options: DesktopLaunchOptions(videoDriverOverride: "unsupported-driver"))
    preconditionFailure("Unexpected native admission")
  } catch DesktopAppError.invalidConfiguration(let message) {
    precondition(message.contains("unsupported-driver"), message)
    precondition(!constructed.withLock { $0 })
  }

  #if os(macOS)
    // The custom factory only reveals its driver after the first acquisition.
    let host = Mutex<SDL3WindowHost?>(nil)
    do {
      try DesktopAppLauncher.run(
        makeApp: { DriverApp() },
        options: DesktopLaunchOptions(preferNativeWebGPU: false, visible: false),
        windowFactory: { config in
          let window = try SDL3WindowHost(
            config: config, visible: false, videoDriverOverride: "dummy")
          host.withLock { $0 = window }
          return window
        })
      preconditionFailure("Admitted a non-Cocoa SDL wait on macOS")
    } catch DesktopAppError.invalidConfiguration(let message) {
      precondition(message.contains("dummy") && message.contains("cocoa"), message)
      precondition(host.withLock { $0?.windowState.isOpen == false })
      precondition(!MainThreadBridge.run { preconditionFailure("Leaked session") })
    }
  #endif
}
