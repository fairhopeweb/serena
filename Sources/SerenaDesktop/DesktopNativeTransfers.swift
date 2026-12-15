internal import SerenaHostSPI

#if os(macOS)
  private import SerenaHost
  private import SerenaMacShell
#endif

extension DesktopWindowLoop {
  static func installNativeTransfers(_ host: any LiveWindowHost) -> (any NativeDropBridge)? {
    #if os(macOS)
      guard let window = host as? SDL3WindowHost, window.videoDriverName == "cocoa" else {
        return nil
      }
      window.installNativeClipboard(MacClipboardDriver())
      guard let handle = window.nativeWindowHandle,
        let bridge = MacDropBridge.install(
          window: handle,
          emit: { [weak window] event in
            window?.enqueueSynthetic(event)
          })
      else { return nil }
      window.installNativeDropBridge(bridge)
      return bridge
    #else
      return nil
    #endif
  }
}
