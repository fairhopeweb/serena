public import SerenaCore

#if os(Linux) && canImport(Glibc)
  private import Glibc
#elseif os(Linux) && canImport(Musl)
  private import Musl
#endif

/// `@safe` Linux WebKitGTK `WebViewDriver` using dynamic `dlopen` runtime discovery with zero
/// hard link dependency so stock Linux apps stay portable when `WebView` is unused.
@safe
public final class LinuxWebKitGTKDriver: WebViewDriver {
  /// Result of probing the system for a loadable WebKitGTK shared library.
  public struct ProbeResult: Sendable, Equatable {
    public let isAvailable: Bool
    public let loadedLibraryName: String?
    public let hasCreateSymbol: Bool
    public let diagnostic: String

    public init(
      isAvailable: Bool,
      loadedLibraryName: String?,
      hasCreateSymbol: Bool,
      diagnostic: String
    ) {
      self.isAvailable = isAvailable
      self.loadedLibraryName = loadedLibraryName
      self.hasCreateSymbol = hasCreateSymbol
      self.diagnostic = diagnostic
    }
  }

  /// Ordered WebKitGTK SONAME candidates probed dynamically at runtime via `dlopen`.
  public static let candidateLibraryNames: [String] = [
    "libwebkitgtk-6.0.so.4",
    "libwebkitgtk-6.0.so",
    "libwebkit2gtk-4.1.so.0",
    "libwebkit2gtk-4.1.so",
  ]

  public static let unavailableMessage: String =
    "WebKitGTK runtime library not found (install libwebkitgtk-6.0 or libwebkit2gtk-4.1)"

  public init() {}

  public var backendName: String { "linux-webkitgtk" }

  public var isAvailable: Bool {
    Self.probeAvailability().isAvailable
  }

  /// Dynamically probes for a compatible WebKitGTK runtime library (`libwebkitgtk-6.0` or
  /// `libwebkit2gtk-4.1`) and verifies the `webkit_web_view_new` symbol without retaining the
  /// shared library open.
  public static func probeAvailability() -> ProbeResult {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      for name in candidateLibraryNames {
        let libBits = name.withCString { cName -> UInt in
          guard let handle = unsafe dlopen(cName, RTLD_LAZY | RTLD_LOCAL) else { return 0 }
          return UInt(bitPattern: handle)
        }
        guard libBits != 0, let lib = unsafe UnsafeMutableRawPointer(bitPattern: libBits) else {
          continue
        }
        defer { _ = unsafe dlclose(lib) }
        let hasSymbol = "webkit_web_view_new".withCString { cSym -> Bool in
          unsafe dlsym(lib, cSym) != nil
        }
        if hasSymbol {
          return ProbeResult(
            isAvailable: true,
            loadedLibraryName: name,
            hasCreateSymbol: true,
            diagnostic: "Loaded \(name) with webkit_web_view_new"
          )
        }
      }
      return ProbeResult(
        isAvailable: false,
        loadedLibraryName: nil,
        hasCreateSymbol: false,
        diagnostic: unavailableMessage
      )
    #else
      return ProbeResult(
        isAvailable: false,
        loadedLibraryName: nil,
        hasCreateSymbol: false,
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
    let lib = probe.loadedLibraryName ?? "libwebkitgtk"
    guard let parentWindow, !parentWindow.isNull else {
      throw .unavailable(
        "WebKitGTK requires an active GTK/Wayland or X11 parent window (probed \(lib))"
      )
    }
    throw .unavailable(
      "WebKitGTK child surface embedding requires an active GTK host loop (probed \(lib))"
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
