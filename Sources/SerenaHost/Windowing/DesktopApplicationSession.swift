#if os(macOS)
  private import SerenaMacWindow
#endif

/// Thread-0 owner of the Cocoa delegate and the video lease bridging windowless intervals.
/// The SDL delegate and its observers must remain backed by the same loaded video driver.
package final class DesktopApplicationSession {
  #if os(macOS)
    private let session: MacApplicationSession?
    private let driver: SDL3Driver?
  #endif

  package init(
    accessory: Bool, keepAlive: Bool,
    reopen: @escaping @Sendable () -> Void, quit: @escaping @Sendable () -> Void
  ) {
    #if os(macOS)
      // Even a windowless tray app can open a window later. Let SDL establish its
      // delegate before Serena wraps it, and keep that driver loaded until uninstall.
      driver = try? SDL3Driver.acquire(videoDriverOverride: "cocoa")
      session = MacApplicationSession.install(
        accessory: accessory, keepAlive: keepAlive, reopen: reopen, quit: quit)
    #endif
  }

  package func setAccessory(_ accessory: Bool) {
    #if os(macOS)
      session?.setAccessory(accessory)
    #endif
  }

  /// SDLApplication may translate Quit directly into SDL_EVENT_QUIT without consulting
  /// NSApplicationDelegate. While windows are open, the regular host pump handles that event.
  package func pollWindowlessQuit() -> Bool {
    #if os(macOS)
      if let driver {
        for _ in 0..<SDL3WindowHost.maxDrainBatchCount {
          guard let event = driver.pollEvent() else { break }
          if case .quit = event { return true }
        }
      }
    #endif
    return false
  }

  package func shutdown() {
    #if os(macOS)
      session?.uninstall()
      driver?.release()
    #endif
  }

  #if os(macOS)
    @MainActor
    package static func registerPreviewResponder(
      accepts: @escaping @MainActor (AnyObject) -> Bool,
      begin: @escaping @MainActor (AnyObject) -> Void,
      end: @escaping @MainActor (AnyObject) -> Void
    ) -> @MainActor @Sendable () -> Void {
      MacPreviewPanelResponder.register(accepts: accepts, begin: begin, end: end)
    }
  #endif
}
