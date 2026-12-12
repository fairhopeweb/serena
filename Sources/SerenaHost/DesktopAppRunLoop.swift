#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Cross-platform daemon RunLoop and accessory-policy helpers bridging `SerenaMacWindow` on macOS.
package enum DesktopAppRunLoop {
  @discardableResult
  package static func setAccessoryPolicy(_ accessory: Bool) -> Bool {
    #if os(macOS)
      return MacOverlayPanel.setAccessoryPolicy(accessory)
    #else
      _ = accessory
      return false
    #endif
  }

  @discardableResult
  package static func waitAppEvents(timeoutMilliseconds: Int32) -> Bool {
    #if os(macOS)
      return MacOverlayPanel.waitAppEvents(timeoutMilliseconds: timeoutMilliseconds)
    #else
      _ = timeoutMilliseconds
      return false
    #endif
  }

  package static func wakeAppRunLoop() {
    #if os(macOS)
      MacOverlayPanel.wakeAppRunLoop()
    #endif
  }
}
