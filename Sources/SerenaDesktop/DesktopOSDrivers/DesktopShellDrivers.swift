internal import SerenaHostSPI

/// Registers `SerenaDesktop`'s platform-native OS-shell driver factories into `SerenaHostSPI`'s
/// `DesktopShellDriverRegistry` so default coordinator initializers resolve live drivers.
package enum DesktopOSDrivers: Sendable {
  /// Idempotently registers all live OS-shell driver factories for the current platform.
  package static func registerDefaultFactories() {
    var factories = DesktopShellDriverRegistry.Factories()
    factories.fileDialog = { FileDialogDriverFactory.makeDefault() }
    factories.globalShortcut = { GlobalShortcutDriverFactory.makeDefault() }
    factories.nativeMenu = { NativeMenuDriverFactory.makeDefault() }
    factories.desktopLauncher = { DesktopLauncherDriverFactory.makeDefault() }
    factories.osNotification = { OSNotificationDriverFactory.makeDefault() }
    factories.systemTray = { SystemTrayDriverFactory.makeDefault() }
    DesktopShellDriverRegistry.install(factories)
  }
}
