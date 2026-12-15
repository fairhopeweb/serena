#if os(Linux)
  private import SerenaCore
#endif

/// Linux WebKitGTK `WebViewDriver` using `SerenaCore.DynamicLibrary` runtime discovery with zero
/// hard link dependency so stock Linux apps stay portable when `WebView` is unused.
package final class LinuxWebKitGTKDriver: NativeBrowserDriver {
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
    "libwebkit2gtk-4.1.so.0",
    "libwebkit2gtk-4.1.so",
    "libwebkitgtk-6.0.so.4",
    "libwebkitgtk-6.0.so",
  ]

  package static let unavailableMessage: String =
    "WebKitGTK runtime library not found (install libwebkitgtk-6.0 or libwebkit2gtk-4.1)"

  package init() {}

  package var backendName: String { "linux-webkitgtk" }

  package var isAvailable: Bool {
    Self.probeAvailability().isAvailable
  }

  /// Dynamically probes for a compatible WebKitGTK runtime library (`libwebkitgtk-6.0` or
  /// `libwebkit2gtk-4.1`). The process retains GTK because its GType registry stores function
  /// pointers into the loaded libraries.
  package static func probeAvailability() -> ProbeResult { probe }

  private static let probe: ProbeResult = {
    #if os(Linux)
      for name in candidateLibraryNames {
        guard let library = DynamicLibrary(path: name, closeOnDeinit: false) else {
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
  }()

  package let browser = NativeBrowserBackend()
}
