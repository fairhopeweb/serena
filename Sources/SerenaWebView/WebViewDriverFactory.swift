package import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacWebView
#elseif os(Linux)
  private import CSerenaWebView
#endif

/// Platform factory constructing the active live or headless `WebViewDriver`.
package enum WebViewDriverFactory {
  internal static let sharedHeadlessDriver = HeadlessWebViewDriver()
  internal static let sharedLiveDriver: any WebViewDriver = makeLiveDefault()

  /// Returns the live OS `WebViewDriver` for the current platform (`MacWebViewDriver` on macOS,
  /// `LinuxWebKitGTKDriver` on Linux, `Win32WebViewDriver` on Windows, or `HeadlessWebViewDriver`
  /// on headless targets).
  package static func makeLiveDefault() -> any WebViewDriver {
    #if os(macOS)
      return MacWebViewDriver()
    #elseif os(Linux)
      WebView.installPlatformIntegration()
      return LinuxWebKitGTKDriver()
    #elseif os(Windows)
      return Win32WebViewDriver()
    #else
      return HeadlessWebViewDriver()
    #endif
  }

  /// Returns a fresh isolated `HeadlessWebViewDriver` suitable for deterministic tests.
  package static func makeHeadless() -> HeadlessWebViewDriver {
    HeadlessWebViewDriver()
  }
}

extension WebView {
  /// Call in your app initializer before creating the first window on Wayland. This lets
  /// WebKitGTK supply the display connection SDL uses for the parent window and child views.
  /// Other platforms need no early registration.
  public nonisolated static func installPlatformIntegration() {
    #if os(Linux)
      NativeEventLoopIntegration.shared.install(
        waylandDisplay: { serena_web_wayland_display() }, pump: { serena_web_pump() },
        prepareWindowClose: { serena_web_drain_retired() }
      )
    #endif
  }
}
