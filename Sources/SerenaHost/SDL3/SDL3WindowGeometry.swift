private import CSDL3
private import SerenaCore
package import SerenaHostSPI
internal import SerenaLayout

#if os(macOS)
  private import SerenaMacWindow
#endif

extension SDL3WindowHost {
  package var hasAttachedSheet: Bool {
    #if os(macOS)
      guard let lease = beginEventPump() else { return false }
      defer { endEventPump() }
      if let window = lease.nsWindow {
        return MacWindowChrome.geometry(of: window)?.hasAttachedSheet ?? false
      }
    #endif
    return false
  }

  package func windowGeometry() -> WindowGeometry {
    guard let lease = beginEventPump() else { return .init() }
    defer { endEventPump() }
    #if os(macOS)
      if let window = lease.nsWindow, let snapshot = MacWindowChrome.geometry(of: window) {
        return snapshot
      }
    #endif
    var geometry = WindowGeometry(
      frame: windowFrame(), isFullScreen: isFullScreen, isKeyWindow: windowState.isFocused)
    lease.driver.readDisplays(for: lease.window, into: &geometry)
    return geometry
  }

  package func setParentWindow(_ parent: (any LiveWindowHost)?) {
    #if os(macOS)
      guard let lease = beginEventPump() else { return }
      defer { endEventPump() }
      if let panel = lease.nsWindow {
        MacOverlayPanel.setParentWindow(parent?.nativeWindowHandle, on: panel)
      }
    #endif
  }

  package func bringToFront(unhide: Bool, deminiaturize: Bool) {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    let snapshot = windowState
    guard unhide || snapshot.isVisible else { return }
    #if os(macOS)
      if let window = lease.nsWindow {
        if MacWindowChrome.bringToFront(
          window, unhide: unhide, deminiaturize: deminiaturize, overlay: snapshot.overlaySpec)
        {
          publishVisibility(true)
        }
        return
      }
    #endif
    let hidden = UInt64(SERENA_SDL_WINDOW_HIDDEN)
    let flags = lease.driver.windowFlags(for: lease.window)
    let action = Self.raiseAction(flags: flags, deminiaturize: deminiaturize)
    guard action != .skip, unhide || flags & hidden == 0 else { return }
    if unhide { lease.driver.showWindow(lease.window) }
    if action == .restoreAndRaise { lease.driver.restoreWindow(lease.window) }
    lease.driver.raiseWindow(lease.window)
    if lease.driver.windowFlags(for: lease.window) & hidden == 0 {
      publishVisibility(true)
    }
  }

  internal enum RaiseAction { case skip, raise, restoreAndRaise }

  /// SDL_RestoreWindow also clears maximization. Only a minimized window needs it.
  internal static func raiseAction(flags: UInt64, deminiaturize: Bool) -> RaiseAction {
    guard flags & UInt64(SERENA_SDL_WINDOW_MINIMIZED) != 0 else { return .raise }
    return deminiaturize ? .restoreAndRaise : .skip
  }

  package func endEditing() {
    #if os(macOS)
      guard let lease = beginEventPump() else { return }
      defer { endEventPump() }
      if let window = lease.nsWindow { MacWindowChrome.endEditing(window) }
    #endif
  }
}

extension SDL3Driver {
  internal func setOpacity(_ alpha: Float, for window: SDLWindowHandle) {
    typealias SetOpacity = @convention(c) (UnsafeMutableRawPointer?, Float) -> Bool
    withExtendedLifetime(box) {
      let set = unsafe box.loadSymbol("SDL_SetWindowOpacity", as: SetOpacity.self)
      _ = unsafe set?(window.pointer, alpha)
    }
  }

  fileprivate func restoreWindow(_ window: SDLWindowHandle) {
    typealias Restore = @convention(c) (UnsafeMutableRawPointer?) -> Bool
    withExtendedLifetime(box) {
      let restore = unsafe box.loadSymbol("SDL_RestoreWindow", as: Restore.self)
      _ = unsafe restore?(window.pointer)
    }
  }

  fileprivate func readDisplays(for window: SDLWindowHandle, into geometry: inout WindowGeometry) {
    typealias Display = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
    typealias List = @convention(c) (UnsafeMutablePointer<Int32>?) -> UnsafeMutablePointer<UInt32>?
    typealias Bounds = @convention(c) (UInt32, UnsafeMutablePointer<SerenaSDLRect>?) -> Bool
    typealias Mouse =
      @convention(c) (UnsafeMutablePointer<Float>?, UnsafeMutablePointer<Float>?) ->
      UInt32
    withExtendedLifetime(box) {
      guard let getDisplay = unsafe box.loadSymbol("SDL_GetDisplayForWindow", as: Display.self),
        let list = unsafe box.loadSymbol("SDL_GetDisplays", as: List.self),
        let bounds = unsafe box.loadSymbol("SDL_GetDisplayBounds", as: Bounds.self),
        let usable = unsafe box.loadSymbol("SDL_GetDisplayUsableBounds", as: Bounds.self),
        let mouse = unsafe box.loadSymbol("SDL_GetGlobalMouseState", as: Mouse.self)
      else { return }
      let target = unsafe getDisplay(window.pointer)
      var count: Int32 = 0
      guard let ids = unsafe list(&count) else { return }
      defer { unsafe procs.free(ids) }
      var x: Float = 0
      var y: Float = 0
      _ = unsafe mouse(&x, &y)
      func rect(_ raw: SerenaSDLRect) -> LayoutRect {
        LayoutRect(x: Float(raw.x), y: Float(raw.y), width: Float(raw.w), height: Float(raw.h))
      }
      var desktop = LayoutRect.zero
      for index in 0..<max(Int(count), 0) {
        let id = unsafe ids[index]
        var raw = SerenaSDLRect()
        guard unsafe bounds(id, &raw) else { continue }
        let frame = rect(raw)
        let visible = unsafe usable(id, &raw) ? rect(raw) : frame
        if id == target { geometry.screenVisibleFrame = visible }
        if (x >= frame.x && x < frame.x + frame.width && y >= frame.y && y < frame.y + frame.height)
          || (id == target && geometry.pointerScreenFrame == .zero)
        {
          geometry.pointerScreenFrame = frame
          geometry.pointerScreenVisibleFrame = visible
        }
        if desktop == .zero { desktop = frame }
        let right = max(desktop.x + desktop.width, frame.x + frame.width)
        let bottom = max(desktop.y + desktop.height, frame.y + frame.height)
        desktop.x = min(desktop.x, frame.x)
        desktop.y = min(desktop.y, frame.y)
        desktop.width = right - desktop.x
        desktop.height = bottom - desktop.y
      }
      geometry.desktopFrame = desktop
    }
  }
}
