#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Cross-platform application RunLoop helpers bridging `SerenaMacWindow` on macOS.
package enum DesktopAppRunLoop {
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
