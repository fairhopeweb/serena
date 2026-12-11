public import SerenaCore
public import SerenaLayout

/// Semantic OS mouse cursor appearance requested by the host shell.
public enum CursorStyle: String, Sendable, Equatable, Hashable, CaseIterable {
  case `default`
  case text
  case pointer
  case wait
  case crosshair
  case ewResize
  case nsResize
  case move
  case notAllowed
  case grab
  case grabbing
  case colResize
  case rowResize
  case nwseResize
  case neswResize
}

/// Thread-safe handle used by background actors (`@AppActor`, `@RenderActor`, inspector UDS)
/// to wake OS Thread 0 from `LiveWindowHost.waitEvents(timeoutMilliseconds:)`.
public protocol WindowWakeHandle: Sendable {
  func wake()
}

/// Structured error diagnostics emitted by the live SDL3 window host backend.
public enum SDL3HostError: Error, Sendable, Equatable, CustomStringConvertible {
  case libraryUnavailable(searchedPaths: [String])
  case missingSymbol(String)
  case initializationFailed(String)
  case windowCreationFailed(String)
  case unsupportedVideoDriver(String)
  case surfaceExtractionFailed(String)
  case alreadyClosed
  case invalidSize(width: Int32, height: Int32)

  public var description: String {
    switch self {
    case .libraryUnavailable(let paths):
      return "SDL3 shared library unavailable (searched: \(paths.joined(separator: ", ")))"
    case .missingSymbol(let name):
      return "SDL3 shared library is missing required symbol '\(name)'"
    case .initializationFailed(let detail):
      return "SDL3 initialization failed: \(detail)"
    case .windowCreationFailed(let detail):
      return "SDL3 window creation failed: \(detail)"
    case .unsupportedVideoDriver(let driver):
      return "SDL3 video driver '\(driver)' does not support native WebGPU surface extraction"
    case .surfaceExtractionFailed(let detail):
      return "SDL3 native surface extraction failed: \(detail)"
    case .alreadyClosed:
      return "SDL3 window host has already been closed"
    case .invalidSize(let width, let height):
      return "Invalid window size: \(width)x\(height) (expected 1...16384)"
    }
  }
}

/// Interactive desktop window host extending `PlatformHost` with blocking event wait,
/// thread-safe wakeup, native WebGPU surface extraction, system cursors, and IME control.
public protocol LiveWindowHost: PlatformHost {
  var videoDriverName: String { get }
  var wakeHandle: any WindowWakeHandle { get }

  /// Blocks until at least one OS event or wake signal arrives (up to `timeoutMilliseconds`;
  /// negative values wait indefinitely), then drains all currently queued events.
  func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent]

  /// Extracts a platform-native handle (`CAMetalLayer`, Wayland, X11, Win32, or Android)
  /// suitable for constructing a WebGPU `GPUSurfaceTarget`.
  func extractNativeSurface() throws -> NativeSurfaceDescriptor

  func setCursor(_ style: CursorStyle)
  func setTitle(_ title: String)
  func startTextInput()
  func stopTextInput()
  func setTextInputArea(rect: LayoutRect, cursorOffset: Int32)
  func setMinSize(width: Float, height: Float)
  func setMaxSize(width: Float, height: Float)
  func setTitlebarStyle(_ style: TitlebarStyle)
  func setDragRegions(_ regions: [LayoutRect])
  func raise()
  func setLiveResizeHandler(
    _ handler: (@Sendable (_ inLiveResize: Bool, _ width: Float?, _ height: Float?) -> Void)?
  )
  func setFrame(_ frame: LayoutRect)
  func setVisible(_ visible: Bool)
  func setInputRegions(_ regions: [LayoutRect])
  func setOverlaySpec(_ spec: OverlaySpec)
  func setBehindWindowMaterial(_ material: BehindWindowMaterial, cornerRadius: Float)
  func windowFrame() -> LayoutRect
  func setFrameAutosaveName(_ name: String)
  func toggleFullScreen()
  var isFullScreen: Bool { get }
  /// Platform-native window handle (`NSWindow*` on macOS, `HWND` on Windows) for child surfaces.
  var nativeWindowHandle: NativeSurfaceHandle? { get }
}

extension LiveWindowHost {
  public func setMinSize(width _: Float, height _: Float) {}
  public func setMaxSize(width _: Float, height _: Float) {}
  public func setTitlebarStyle(_: TitlebarStyle) {}
  public func setDragRegions(_: [LayoutRect]) {}
  public func raise() {}
  public func setLiveResizeHandler(
    _: (@Sendable (_ inLiveResize: Bool, _ width: Float?, _ height: Float?) -> Void)?
  ) {}
  public func setFrame(_: LayoutRect) {}
  public func setVisible(_: Bool) {}
  public func setInputRegions(_: [LayoutRect]) {}
  public func setOverlaySpec(_: OverlaySpec) {}
  public func setBehindWindowMaterial(_: BehindWindowMaterial, cornerRadius _: Float) {}
  public func windowFrame() -> LayoutRect {
    windowState.frame
  }
  public func setFrameAutosaveName(_: String) {}
  public func toggleFullScreen() {}
  public var isFullScreen: Bool { false }
  public var nativeWindowHandle: NativeSurfaceHandle? { nil }
}

/// Multi-window Thread-0 capability allowing peer windows to drain already-routed inbox and
/// synthetic events without re-pumping the process-wide OS event queue.
package protocol BufferedMultiWindowHost: LiveWindowHost {
  /// Whether this window still has buffered routed or synthetic events awaiting drain.
  var hasBufferedEvents: Bool { get }

  /// Drains already-routed events for this window without pumping the process-wide OS queue.
  func drainBufferedEvents() -> [HostEvent]
}
