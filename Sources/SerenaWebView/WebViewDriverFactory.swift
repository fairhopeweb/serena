package import SerenaHostSPI

#if os(macOS)
  internal import SerenaMacWebView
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
