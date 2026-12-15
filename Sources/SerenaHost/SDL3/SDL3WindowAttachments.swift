internal import CSDL3
internal import SerenaCore
internal import SerenaHostSPI

#if os(macOS)
  private import SerenaLayout
  private import SerenaMacWindow
#endif

/// SDL borrows an externally supplied panel. Keep the retained window alive through
/// SDL_DestroyWindow, including teardown deferred by a reentrant event pump.
internal struct SDL3WindowAttachments: Sendable {
  #if os(macOS)
    private var panel: NativeSurfaceHandle?
    private var lights: MacTrafficLights?
  #endif

  mutating func createWindow(
    driver: SDL3Driver, config: WindowConfig, spec: OverlaySpec?,
    width: Int32, height: Int32, flags: UInt64
  ) throws(SDL3HostError) -> SDLWindowHandle {
    #if os(macOS)
      if var chrome = spec, driver.videoDriverName == "cocoa", !config.decorations {
        chrome.behindWindowMaterial = .none
        let frame = LayoutRect(width: Float(width), height: Float(height))
        guard
          let native = MacOverlayPanel.createNativePanel(
            frame: frame, spec: chrome, forSDL: true)
        else { throw .windowCreationFailed("Cannot create overlay panel on Thread 0") }
        panel = native
        let hidden = flags | UInt64(SERENA_SDL_WINDOW_HIDDEN)
        guard let window = driver.wrapPanel(native, width: width, height: height, flags: hidden)
        else { throw .windowCreationFailed(driver.lastError()) }
        driver.setWindowTitle(config.title, for: window)
        return window
      }
    #endif
    return try SDL3WindowHost.createWindowWithFallback(
      driver: driver, title: config.title, width: width, height: height, flags: flags)
  }

  mutating func configure(
    _ handle: NativeSurfaceHandle?, config: WindowConfig, overlaySpec: OverlaySpec?,
    visible: Bool, driver: SDL3Driver, window: SDLWindowHandle
  ) {
    #if os(macOS)
      if let handle {
        if panel == nil {
          SDL3MacWindowChrome.applyTitlebarStyle(config.titlebarStyle, to: handle)
          lights = MacTrafficLights.install(config.chrome, on: handle)
        }
        if var chrome = overlaySpec {
          chrome.behindWindowMaterial = .none
          MacOverlayPanel.configureOverlay(chrome, on: handle)
          if panel != nil, visible {
            MacOverlayPanel.setVisible(
              true, nonActivating: chrome.nonActivating, canBecomeKey: chrome.canBecomeKey,
              on: handle)
          }
        }
        return
      }
    #endif
    if let alpha = overlaySpec?.alpha, alpha != 1 { driver.setOpacity(alpha, for: window) }
  }

  func invalidate() {
    #if os(macOS)
      lights?.invalidate()
      if let panel { MacOverlayPanel.destroyNativePanel(panel) }
    #endif
  }
}

#if os(macOS)
  extension SDL3Driver {
    /// SDL3's Cocoa window creation property borrows the NSWindow pointer and installs
    /// SDL's input and resize listener on it. The properties object is temporary.
    fileprivate func wrapPanel(
      _ handle: NativeSurfaceHandle, width: Int32, height: Int32, flags: UInt64
    ) -> SDLWindowHandle? {
      typealias Create = @convention(c) () -> UInt32
      typealias Destroy = @convention(c) (UInt32) -> Void
      typealias Wrap = @convention(c) (UInt32) -> UnsafeMutableRawPointer?
      typealias Number = @convention(c) (UInt32, UnsafePointer<CChar>?, Int64) -> Bool
      return withExtendedLifetime(box) {
        guard let create = unsafe box.loadSymbol("SDL_CreateProperties", as: Create.self),
          let destroy = unsafe box.loadSymbol("SDL_DestroyProperties", as: Destroy.self),
          let wrap = unsafe box.loadSymbol("SDL_CreateWindowWithProperties", as: Wrap.self),
          let number = unsafe box.loadSymbol("SDL_SetNumberProperty", as: Number.self)
        else { return nil }
        let props = create()
        guard props != 0 else { return nil }
        defer { destroy(props) }
        let set = "SDL.window.create.cocoa.window".withCString {
          unsafe procs.setPointerProperty(props, $0, handle.rawPointer)
        }
        func assign(_ key: String, _ value: Int64) -> Bool {
          key.withCString { unsafe number(props, $0, value) }
        }
        guard set, assign("SDL.window.create.flags", Int64(bitPattern: flags)),
          assign("SDL.window.create.width", Int64(width)),
          assign("SDL.window.create.height", Int64(height)),
          let raw = unsafe wrap(props)
        else { return nil }
        return unsafe SDLWindowHandle(raw)
      }
    }
  }
#endif
