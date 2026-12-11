/// Opaque, `Sendable`, C-header-free handle wrapping a native OS window or layer pointer.
@frozen
@safe
public struct NativeSurfaceHandle: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let bitPattern: UInt

  @inlinable
  public init(bitPattern: UInt) {
    self.bitPattern = bitPattern
  }

  @unsafe
  public init(_ pointer: UnsafeMutableRawPointer) {
    self.bitPattern = UInt(bitPattern: pointer)
  }

  @inlinable
  public var isNull: Bool { bitPattern == 0 }

  @unsafe
  package var rawPointer: UnsafeMutableRawPointer? {
    unsafe UnsafeMutableRawPointer(bitPattern: bitPattern)
  }
}

/// Cross-platform native surface descriptor for attaching a GPU swapchain target to a live window
/// without exposing C GPU headers or legacy Apple frameworks.
public enum NativeSurfaceDescriptor: Sendable, Equatable, Hashable {
  /// macOS / iOS `CAMetalLayer` pointer (extracted via SDL3 `SDL_Metal_GetLayer`).
  case metalLayer(NativeSurfaceHandle)
  /// Linux Wayland `(wl_display*, wl_surface*)`.
  case wayland(display: NativeSurfaceHandle, surface: NativeSurfaceHandle)
  /// Linux X11 Xlib `(Display*, Window)`.
  case xlib(display: NativeSurfaceHandle, window: UInt64)
  /// Linux X11 XCB `(xcb_connection_t*, xcb_window_t)`.
  case xcb(connection: NativeSurfaceHandle, window: UInt32)
  /// Windows Win32 `(HINSTANCE, HWND)`.
  case win32(hinstance: NativeSurfaceHandle, hwnd: NativeSurfaceHandle)
  /// Android `ANativeWindow*`.
  case androidNativeWindow(NativeSurfaceHandle)
}
