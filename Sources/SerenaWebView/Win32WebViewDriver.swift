#if os(Windows)
  private import CSerenaWebView
#endif

/// Windows Edge WebView2 driver. The probe and factory share a single restricted
/// DLL search, so a successful probe pins the same loader used during initialization.
package final class Win32WebViewDriver: NativeBrowserDriver {
  /// Result of probing Windows for the Evergreen Edge WebView2 loader DLL and factory symbol.
  package struct ProbeResult: Sendable, Equatable {
    package let isAvailable: Bool
    package let loaderDLLName: String
    package let hasEnvironmentFactorySymbol: Bool
    package let diagnostic: String

    package init(
      isAvailable: Bool,
      loaderDLLName: String,
      hasEnvironmentFactorySymbol: Bool,
      diagnostic: String
    ) {
      self.isAvailable = isAvailable
      self.loaderDLLName = loaderDLLName
      self.hasEnvironmentFactorySymbol = hasEnvironmentFactorySymbol
      self.diagnostic = diagnostic
    }
  }

  package static let loaderDLLName: String = "WebView2Loader.dll"
  package static let environmentFactorySymbol: String = "CreateCoreWebView2EnvironmentWithOptions"
  package static let unavailableMessage: String =
    "Microsoft Edge WebView2 runtime loader not available"

  package init() {}

  package var backendName: String { "win32-webview2" }

  package var isAvailable: Bool {
    Self.probeAvailability().isAvailable
  }

  package static func probeAvailability() -> ProbeResult { probe }

  private static let probe: ProbeResult = {
    #if os(Windows)
      let hasSymbol = serena_web_probe_windows()
      return ProbeResult(
        isAvailable: hasSymbol,
        loaderDLLName: loaderDLLName,
        hasEnvironmentFactorySymbol: hasSymbol,
        diagnostic: hasSymbol
          ? "Loaded \(loaderDLLName) with \(environmentFactorySymbol)"
          : unavailableMessage
      )
    #else
      return ProbeResult(
        isAvailable: false,
        loaderDLLName: loaderDLLName,
        hasEnvironmentFactorySymbol: false,
        diagnostic: unavailableMessage
      )
    #endif
  }()

  package let browser = NativeBrowserBackend()
}
