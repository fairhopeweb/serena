package import SerenaCore
package import SerenaHostSPI

/// Linux WebKitGTK `WebViewDriver` using `SerenaCore.DynamicLibrary` runtime discovery with zero
/// hard link dependency so stock Linux apps stay portable when `WebView` is unused.
package final class LinuxWebKitGTKDriver: WebViewDriver {
  /// Result of probing the system for a loadable WebKitGTK shared library.
  package struct ProbeResult: Sendable, Equatable {
    package let isAvailable: Bool
    package let loadedLibraryName: String?
    package let hasCreateSymbol: Bool
    package let diagnostic: String

    package init(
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

  /// Ordered WebKitGTK SONAME candidates probed dynamically at runtime via `DynamicLibrary`.
  package static let candidateLibraryNames: [String] = [
    "libwebkitgtk-6.0.so.4",
    "libwebkitgtk-6.0.so",
    "libwebkit2gtk-4.1.so.0",
    "libwebkit2gtk-4.1.so",
  ]

  package static let unavailableMessage: String =
    "WebKitGTK runtime library not found (install libwebkitgtk-6.0 or libwebkit2gtk-4.1)"

  package init() {}

  package var backendName: String { "linux-webkitgtk" }

  package var isAvailable: Bool {
    Self.probeAvailability().isAvailable
  }

  /// Dynamically probes for a compatible WebKitGTK runtime library (`libwebkitgtk-6.0` or
  /// `libwebkit2gtk-4.1`) and verifies the `webkit_web_view_new` symbol without retaining the
  /// shared library open.
  package static func probeAvailability() -> ProbeResult {
    #if os(Linux)
      for name in candidateLibraryNames {
        guard let library = DynamicLibrary(path: name, closeOnDeinit: true) else {
          continue
        }
        if library.hasSymbol(named: "webkit_web_view_new") {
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
