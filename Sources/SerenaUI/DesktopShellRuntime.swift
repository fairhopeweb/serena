internal import SerenaCore
internal import SerenaHost

/// Session-scoped native desktop shell services injected into `DesktopWindowLoop` scenes.
internal final class DesktopShellServicesRuntime: Sendable {
  let fileDialogs: FileDialogCenter
  let nativeMenus: NativeMenuCenter
  let notifications: OSNotificationCenter
  let desktopServices: OSDesktopServices
  let credentialStore: any SecureCredentialStore
  let appMetadata: AppMetadata
  let appStorageProvider: any AppStorageProvider
  let commandMenus: [CommandMenu]

  init(
    commandMenus: [CommandMenu],
    useLiveOSDrivers: Bool,
    explicitMetadata: AppMetadata? = nil,
    explicitStorageProvider: (any AppStorageProvider)? = nil
  ) {
    self.commandMenus = commandMenus
    let resolvedMetadata = AppMetadata.resolveDefault(explicit: explicitMetadata)
    self.appMetadata = resolvedMetadata
    if let explicitStorageProvider {
      self.appStorageProvider = explicitStorageProvider
    } else if useLiveOSDrivers {
      self.appStorageProvider = FileAppStorageProvider(metadata: resolvedMetadata)
    } else {
      self.appStorageProvider = MemoryAppStorageProvider()
    }
    if useLiveOSDrivers {
      self.fileDialogs = FileDialogCenter()
      self.nativeMenus = NativeMenuCenter()
      self.notifications = OSNotificationCenter()
      self.desktopServices = OSDesktopServices()
      self.credentialStore = SecureCredentialStoreFactory.makeDefault()
    } else {
      self.fileDialogs = FileDialogCenter(driver: MockFileDialogDriver())
      self.nativeMenus = NativeMenuCenter(driver: MockNativeMenuDriver())
      self.notifications = OSNotificationCenter(driver: MockOSNotificationDriver())
      self.desktopServices = OSDesktopServices(driver: MockDesktopLauncherDriver())
      self.credentialStore = InMemoryCredentialStore()
    }
  }

  func installDeclaredCommands(wake: @escaping @Sendable () -> Void) {
    notifications.setWakeHandler(wake)
    guard !commandMenus.isEmpty else { return }
    let lowered = CommandMenu.lowerToNativeSpec(commandMenus)
    _ = nativeMenus.installMainMenu(lowered.spec, wake: wake, handlers: lowered.handlers)
  }

  func apply(to env: inout EnvironmentValues) {
    env.fileDialogs = fileDialogs
    env.nativeMenus = nativeMenus
    env.notifications = notifications
    env.desktopServices = desktopServices
    env.credentialStore = credentialStore
    env.appMetadata = appMetadata
    env.appStorageProvider = appStorageProvider
  }

  func pollEvents() {
    _ = nativeMenus.pollEvents()
    _ = notifications.pollResponses()
  }

  func shutdown() {
    try? appStorageProvider.flush()
    nativeMenus.shutdown()
    notifications.shutdown()
  }
}
