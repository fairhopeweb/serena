internal import SerenaHost

#if os(macOS)
  @_exported public import SerenaMacShell
#endif

/// Registers `SerenaDesktop`'s platform-native OS-shell driver factories into `SerenaHost`'s
/// `DesktopShellDriverRegistry` so default coordinator initializers resolve live drivers.
public enum DesktopOSDrivers: Sendable {
  /// Idempotently registers all live OS-shell driver factories for the current platform.
  public static func registerDefaultFactories() {
    DesktopShellDriverRegistry.register(
      fileDialog: { FileDialogDriverFactory.makeDefault() },
      globalShortcut: { GlobalShortcutDriverFactory.makeDefault() },
      nativeMenu: { NativeMenuDriverFactory.makeDefault() },
      desktopLauncher: { DesktopLauncherDriverFactory.makeDefault() },
      osNotification: { OSNotificationDriverFactory.makeDefault() },
      systemTray: { SystemTrayDriverFactory.makeDefault() },
      credentialStore: { SecureCredentialStoreFactory.makeDefault() }
    )
  }
}
