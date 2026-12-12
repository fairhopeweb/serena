private import Synchronization

/// Portable coordinators resolve defaults from a single factory set installed by `SerenaDesktop`.
package enum DesktopShellDriverRegistry {
  /// Construct and customize a set locally before publishing it to other threads.
  package struct Factories: Sendable {
    package var fileDialog: @Sendable () -> any FileDialogDriver = { UnsupportedFileDialogDriver() }
    package var globalShortcut: @Sendable () -> any GlobalShortcutDriver = {
      UnsupportedGlobalShortcutDriver()
    }
    package var nativeMenu: @Sendable () -> any NativeMenuDriver = { UnsupportedNativeMenuDriver() }
    package var desktopLauncher: @Sendable () -> any DesktopLauncherDriver = {
      UnsupportedDesktopLauncherDriver()
    }
    package var osNotification: @Sendable () -> any OSNotificationDriver = {
      UnsupportedOSNotificationDriver()
    }
    package var systemTray: @Sendable () -> any SystemTrayDriver = { UnsupportedSystemTrayDriver() }

    package init() {}
  }

  private static let storage = Mutex(Factories())

  package static func install(_ factories: Factories) {
    storage.withLock { $0 = factories }
  }

  // Copy the selected factory under the lock, then construct the driver outside the lock.
  package static func makeFileDialogDriver() -> any FileDialogDriver {
    storage.withLock { $0.fileDialog }()
  }

  package static func makeGlobalShortcutDriver() -> any GlobalShortcutDriver {
    storage.withLock { $0.globalShortcut }()
  }

  package static func makeNativeMenuDriver() -> any NativeMenuDriver {
    storage.withLock { $0.nativeMenu }()
  }

  package static func makeDesktopLauncherDriver() -> any DesktopLauncherDriver {
    storage.withLock { $0.desktopLauncher }()
  }

  package static func makeOSNotificationDriver() -> any OSNotificationDriver {
    storage.withLock { $0.osNotification }()
  }

  package static func makeSystemTrayDriver() -> any SystemTrayDriver {
    storage.withLock { $0.systemTray }()
  }
}
