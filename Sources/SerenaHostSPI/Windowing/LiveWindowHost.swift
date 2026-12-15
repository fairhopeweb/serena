package import SerenaCore
package import SerenaLayout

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
package protocol WindowWakeHandle: Sendable {
  func wake()
}

/// Interactive desktop window host extending `PlatformHost` with blocking event wait,
/// thread-safe wakeup, native WebGPU surface extraction, system cursors, and IME control.
package protocol LiveWindowHost: PlatformHost {
  var nativeSurfaceMonitor: (any MacScrollMonitorHandle)? { get }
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
  func setFrame(_ frame: LayoutRect, animated: Bool)
  var hasActiveOverlayFade: Bool { get }
  func setOverlayAlpha(_ alpha: Float, animated: Bool)
  func setParentWindow(_ parent: (any LiveWindowHost)?)
  /// Publish a successful reveal through windowState.isVisible before returning.
  func bringToFront(unhide: Bool, deminiaturize: Bool)
  func endEditing()
  func windowGeometry() -> WindowGeometry
  var hasAttachedSheet: Bool { get }
  func setVisible(_ visible: Bool)
  func setInputRegions(_ regions: [LayoutRect])
  func setOverlaySpec(_ spec: OverlaySpec)
  /// Returns whether the native material was installed. Hosts without backdrop support
  /// decline the request so the renderer can supply an opaque tint instead.
  func setBehindWindowMaterial(
    _ material: BehindWindowMaterial, cornerRadius: Float, mask: BackdropMask?, transparent: Bool
  ) -> Bool
  func windowFrame() -> LayoutRect
  func setFrameAutosaveName(_ name: String)
  func toggleFullScreen()
  var isFullScreen: Bool { get }
  /// Platform-native window handle (`NSWindow*` on macOS, `HWND` on Windows) for child surfaces.
  var nativeWindowHandle: NativeSurfaceHandle? { get }
}

extension LiveWindowHost {
  package var nativeSurfaceMonitor: (any MacScrollMonitorHandle)? { nil }
  package func setMinSize(width _: Float, height _: Float) {}
  package func setMaxSize(width _: Float, height _: Float) {}
  package func setTitlebarStyle(_: TitlebarStyle) {}
  package func setDragRegions(_: [LayoutRect]) {}
  package func raise() {}
  package func setLiveResizeHandler(
    _: (@Sendable (_ inLiveResize: Bool, _ width: Float?, _ height: Float?) -> Void)?
  ) {}
  package func setFrame(_: LayoutRect) {}
  package func setFrame(_ frame: LayoutRect, animated _: Bool) { setFrame(frame) }
  package var hasActiveOverlayFade: Bool { false }
  package func setOverlayAlpha(_ alpha: Float, animated _: Bool) {
    guard var spec = windowState.overlaySpec else { return }
    spec.alpha = alpha
    setOverlaySpec(spec)
  }
  package func setParentWindow(_: (any LiveWindowHost)?) {}
  package func bringToFront(unhide: Bool, deminiaturize _: Bool) {
    if !windowState.isVisible {
      guard unhide else { return }
      setVisible(true)
    }
    raise()
  }
  package func endEditing() {}
  package func windowGeometry() -> WindowGeometry {
    WindowGeometry(
      frame: windowFrame(), isFullScreen: isFullScreen, isKeyWindow: windowState.isFocused,
      hasAttachedSheet: hasAttachedSheet)
  }
  package var hasAttachedSheet: Bool { false }
  package func setVisible(_: Bool) {}
  package func setInputRegions(_: [LayoutRect]) {}
  package func setOverlaySpec(_: OverlaySpec) {}
  package func setBehindWindowMaterial(
    _: BehindWindowMaterial, cornerRadius _: Float, mask _: BackdropMask?, transparent _: Bool
  ) -> Bool { false }
  package func windowFrame() -> LayoutRect {
    windowState.frame
  }
  package func setFrameAutosaveName(_: String) {}
  package func toggleFullScreen() {}
  package var isFullScreen: Bool { false }
  package var nativeWindowHandle: NativeSurfaceHandle? { nil }
}

/// Multi-window Thread-0 capability allowing peer windows to drain already-routed inbox and
/// synthetic events without re-pumping the process-wide OS event queue.
package protocol BufferedMultiWindowHost: LiveWindowHost {
  /// Whether this window still has buffered routed or synthetic events awaiting drain.
  var hasBufferedEvents: Bool { get }

  /// Drains already-routed events for this window without pumping the process-wide OS queue.
  func drainBufferedEvents() -> [HostEvent]
}
