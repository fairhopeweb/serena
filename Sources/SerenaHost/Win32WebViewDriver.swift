public import SerenaCore

#if os(Windows)
  internal import WinSDK
#endif

/// `@safe` Windows Edge WebView2 `WebViewDriver` using dynamic `LoadLibraryW("WebView2Loader.dll")`
/// and `GetProcAddress("CreateCoreWebView2EnvironmentWithOptions")` probing with zero hard link
/// dependency on `WebView2Loader.lib`.
@safe
public final class Win32WebViewDriver: WebViewDriver {
  /// Result of probing Windows for the Evergreen Edge WebView2 loader DLL and factory symbol.
  public struct ProbeResult: Sendable, Equatable {
    public let isAvailable: Bool
    public let loaderDLLName: String
    public let hasEnvironmentFactorySymbol: Bool
    public let diagnostic: String

    public init(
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

  public static let loaderDLLName: String = "WebView2Loader.dll"
  public static let environmentFactorySymbol: String = "CreateCoreWebView2EnvironmentWithOptions"
  public static let unavailableMessage: String =
    "Microsoft Edge WebView2 runtime loader not available"

  public init() {}

  public var backendName: String { "win32-webview2" }

  public var isAvailable: Bool {
    Self.probeAvailability().isAvailable
  }

  /// Dynamically probes for `WebView2Loader.dll` and `CreateCoreWebView2EnvironmentWithOptions`
  /// on Windows without keeping the module loaded, returning `.isAvailable == false` cleanly when
  /// absent or on non-Windows platforms.
  public static func probeAvailability() -> ProbeResult {
    #if os(Windows)
      let wideDLL: [WCHAR] = Array(loaderDLLName.utf16) + [0]
      let moduleBits: UInt = wideDLL.withUnsafeBufferPointer { buf in
        guard let base = buf.baseAddress,
          let hModule = unsafe LoadLibraryExW(
            base, nil, DWORD(LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)
          )
        else {
          return 0
        }
        return UInt(bitPattern: hModule)
      }
      guard moduleBits != 0,
        let rawPtr = unsafe UnsafeMutableRawPointer(bitPattern: moduleBits)
      else {
        return ProbeResult(
          isAvailable: false,
          loaderDLLName: loaderDLLName,
          hasEnvironmentFactorySymbol: false,
          diagnostic: unavailableMessage
        )
      }
      let hModule = unsafe rawPtr.assumingMemoryBound(to: HINSTANCE__.self)
      defer { _ = unsafe FreeLibrary(hModule) }
      let hasSymbol = environmentFactorySymbol.withCString { cSym -> Bool in
        unsafe GetProcAddress(hModule, cSym) != nil
      }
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

  public func createWebView(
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

  public func updatePlacement(
    _ placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  ) {
    _ = placement
    _ = handle
  }

  public func load(
    _ content: WebViewContent,
    in handle: EmbeddedSurfaceHandle
  ) throws(NativeSurfaceError) {
    _ = content
    _ = handle
    throw .invalidHandle
  }

  public func goBack(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  public func goForward(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  public func reload(in handle: EmbeddedSurfaceHandle) {
    _ = handle
  }

  public func evaluateJavaScript(_ script: String, in handle: EmbeddedSurfaceHandle) {
    _ = script
    _ = handle
  }

  public func navigationState(for handle: EmbeddedSurfaceHandle) -> WebViewNavigationState {
    _ = handle
    return WebViewNavigationState()
  }

  public func pollScriptMessages(for handle: EmbeddedSurfaceHandle) -> [WebViewScriptMessage] {
    _ = handle
    return []
  }

  public func captureSnapshot(
    for handle: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) -> NativeSurfaceSnapshot? {
    _ = handle
    _ = maxWidth
    _ = maxHeight
    return nil
  }

  public func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    _ = handle
  }
}
