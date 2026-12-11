package import SerenaCore
package import SerenaHostSPI

/// Windows Edge WebView2 `WebViewDriver` using `SerenaCore.DynamicLibrary` probing for
/// `WebView2Loader.dll` and `CreateCoreWebView2EnvironmentWithOptions` with zero hard link
/// dependency on `WebView2Loader.lib`.
package final class Win32WebViewDriver: WebViewDriver {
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

  /// Dynamically probes for `WebView2Loader.dll` and `CreateCoreWebView2EnvironmentWithOptions`
  /// on Windows without keeping the module loaded, returning `.isAvailable == false` cleanly when
  /// absent or on non-Windows platforms.
  package static func probeAvailability() -> ProbeResult {
    #if os(Windows)
      guard let library = DynamicLibrary(path: loaderDLLName, closeOnDeinit: true) else {
        return ProbeResult(
          isAvailable: false,
          loaderDLLName: loaderDLLName,
          hasEnvironmentFactorySymbol: false,
          diagnostic: unavailableMessage
        )
      }
      let hasSymbol = library.hasSymbol(named: environmentFactorySymbol)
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
  }

  package func createWebView(
    parentWindow: NativeSurfaceHandle?,
    configuration: WebViewConfiguration,
    wake: (@Sendable () -> Void)?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    _ = configuration
    _ = wake
    let probe = Self.probeAvailability()
    guard probe.isAvailable else {
      throw .unavailable(Self.unavailableMessage)
    }
    guard let parentWindow, !parentWindow.isNull else {
      throw .unavailable("WebView2 requires an active Win32 HWND parent window")
    }
    throw .unavailable(
      "WebView2 COM host initialization requires an active STA Win32 message loop"
    )
  }

  package func updatePlacement(
    _ placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  ) {
    _ = placement
    _ = handle
  }

  package func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    _ = content
    _ = handle
    throw .invalidHandle
  }

  package func goBack(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  package func goForward(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  package func reload(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  package func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    _ = script
    _ = handle
  }

  package func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    _ = handle
    return WebViewNavigationState()
  }

  package func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    _ = handle
    return []
  }

  package func captureSnapshot(
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    _ = handle
    _ = maxWidth
    _ = maxHeight
    return nil
  }

  package func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    _ = handle
  }
}
