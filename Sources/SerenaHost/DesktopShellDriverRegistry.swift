package import SerenaHostSPI
private import Synchronization

/// Thread-safe registry allowing `SerenaDesktop` to supply platform-native OS-shell driver
/// factories to `SerenaHost` coordinators without linking `SerenaMacShell` or `Subprocess` into
/// `SerenaHost`.
///
/// When no live factories are registered, every accessor returns an honest `Unsupported*` driver.
package enum DesktopShellDriverRegistry: Sendable {
  private struct Storage: Sendable {
    var fileDialog: (@Sendable () -> any FileDialogDriver)?
    var globalShortcut: (@Sendable () -> any GlobalShortcutDriver)?
    var nativeMenu: (@Sendable () -> any NativeMenuDriver)?
    var desktopLauncher: (@Sendable () -> any DesktopLauncherDriver)?
    var osNotification: (@Sendable () -> any OSNotificationDriver)?
    var systemTray: (@Sendable () -> any SystemTrayDriver)?
    var credentialStore: (@Sendable () -> any SecureCredentialStore)?
  }

  private static let storage = Mutex(Storage())

  /// Registers live OS-shell driver factories provided by a desktop shell module.
  package static func register(
    fileDialog: (@Sendable () -> any FileDialogDriver)? = nil,
    globalShortcut: (@Sendable () -> any GlobalShortcutDriver)? = nil,
    nativeMenu: (@Sendable () -> any NativeMenuDriver)? = nil,
    desktopLauncher: (@Sendable () -> any DesktopLauncherDriver)? = nil,
    osNotification: (@Sendable () -> any OSNotificationDriver)? = nil,
    systemTray: (@Sendable () -> any SystemTrayDriver)? = nil,
    credentialStore: (@Sendable () -> any SecureCredentialStore)? = nil
  ) {
    storage.withLock { current in
      if let fileDialog { current.fileDialog = fileDialog }
      if let globalShortcut { current.globalShortcut = globalShortcut }
      if let nativeMenu { current.nativeMenu = nativeMenu }
      if let desktopLauncher { current.desktopLauncher = desktopLauncher }
      if let osNotification { current.osNotification = osNotification }
      if let systemTray { current.systemTray = systemTray }
      if let credentialStore { current.credentialStore = credentialStore }
    }
  }

  /// Clears all registered factories (primarily for unit tests).
  package static func reset() {
    storage.withLock { $0 = Storage() }
  }

  package static func makeFileDialogDriver() -> any FileDialogDriver {
    storage.withLock { $0.fileDialog }?() ?? UnsupportedFileDialogDriver()
  }

  package static func makeGlobalShortcutDriver() -> any GlobalShortcutDriver {
    storage.withLock { $0.globalShortcut }?() ?? UnsupportedGlobalShortcutDriver()
  }

  package static func makeNativeMenuDriver() -> any NativeMenuDriver {
    storage.withLock { $0.nativeMenu }?() ?? UnsupportedNativeMenuDriver()
  }

  package static func makeDesktopLauncherDriver() -> any DesktopLauncherDriver {
    storage.withLock { $0.desktopLauncher }?() ?? UnsupportedDesktopLauncherDriver()
  }

  package static func makeOSNotificationDriver() -> any OSNotificationDriver {
    storage.withLock { $0.osNotification }?() ?? UnsupportedOSNotificationDriver()
  }

  package static func makeSystemTrayDriver() -> any SystemTrayDriver {
    storage.withLock { $0.systemTray }?() ?? UnsupportedSystemTrayDriver()
  }

  package static func makeCredentialStore() -> any SecureCredentialStore {
    storage.withLock { $0.credentialStore }?() ?? UnsupportedCredentialStore()
  }
}
