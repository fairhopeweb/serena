internal import CSDL3
package import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
import Synchronization

extension SDL3WindowHost {
  // MARK: - Native Surface Extraction

  package func extractNativeSurface() throws(SDL3HostError) -> NativeSurfaceDescriptor {
    try state.withLock { current throws(SDL3HostError) in
      guard
        current.windowState.isOpen,
        !current.closeRequested,
        let driver = current.driver,
        let window = current.window
      else {
        throw .alreadyClosed
      }
      switch videoDriverName {
      case "cocoa":
        return try extractMetalSurface(driver: driver, window: window, state: &current)
      case "wayland":
        return try extractWaylandSurface(driver: driver, window: window)
      case "x11":
        return try extractX11Surface(driver: driver, window: window)
      case "windows":
        return try extractWin32Surface(driver: driver, window: window)
      case "android":
        return try extractAndroidSurface(driver: driver, window: window)
      default:
        throw .unsupportedVideoDriver(videoDriverName)
      }
    }
  }

  private func extractMetalSurface(
    driver: SDL3Driver,
    window: SDLWindowHandle,
    state current: inout InternalState
  ) throws(SDL3HostError) -> NativeSurfaceDescriptor {
    let view: SDLMetalViewHandle
    if let cached = current.metalView {
      view = cached
    } else {
      let created = try driver.metalCreateView(for: window)
      current.metalView = created
      view = created
    }
    let layer = try driver.metalGetLayer(for: view)
    return .metalLayer(layer)
  }

  private func extractWaylandSurface(
    driver: SDL3Driver,
    window: SDLWindowHandle
  ) throws(SDL3HostError) -> NativeSurfaceDescriptor {
    let props = driver.windowProperties(for: window)
    guard props != 0 else {
      throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for Wayland window")
    }
    guard
      let display = driver.pointerProperty(props, name: "SDL.window.wayland.display"),
      let surface = driver.pointerProperty(props, name: "SDL.window.wayland.surface")
    else {
      throw .surfaceExtractionFailed("Missing Wayland display or surface window property")
    }
    return .wayland(display: display, surface: surface)
  }

  private func extractX11Surface(
    driver: SDL3Driver,
    window: SDLWindowHandle
  ) throws(SDL3HostError) -> NativeSurfaceDescriptor {
    let props = driver.windowProperties(for: window)
    guard props != 0 else {
      throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for X11 window")
    }
    let display = driver.pointerProperty(props, name: "SDL.window.x11.display")
    let windowNumber = driver.numberProperty(props, name: "SDL.window.x11.window")
    guard let display, let x11Window = Self.decodeX11WindowID(windowNumber) else {
      throw .surfaceExtractionFailed("Missing X11 display or window ID property")
    }
    return .xlib(display: display, window: x11Window)
  }

  private func extractWin32Surface(
    driver: SDL3Driver,
    window: SDLWindowHandle
  ) throws(SDL3HostError) -> NativeSurfaceDescriptor {
    let props = driver.windowProperties(for: window)
    guard props != 0 else {
      throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for Win32 window")
    }
    guard
      let hinstance = driver.pointerProperty(props, name: "SDL.window.win32.instance"),
      let hwnd = driver.pointerProperty(props, name: "SDL.window.win32.hwnd")
    else {
      throw .surfaceExtractionFailed("Missing Win32 instance or HWND property")
    }
    return .win32(hinstance: hinstance, hwnd: hwnd)
  }

  private func extractAndroidSurface(
    driver: SDL3Driver,
    window: SDLWindowHandle
  ) throws(SDL3HostError) -> NativeSurfaceDescriptor {
    let props = driver.windowProperties(for: window)
    guard props != 0 else {
      throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for Android window")
    }
    guard let nativeWindow = driver.pointerProperty(props, name: "SDL.window.android.window") else {
      throw .surfaceExtractionFailed("Missing Android native window property")
    }
    return .androidNativeWindow(nativeWindow)
  }

  /// Extracts the native Cocoa `NSWindow*` handle when running on macOS with the `cocoa` video
  /// driver, or `nil` on headless/dummy/non-macOS backends.
  internal static func resolveCocoaWindowHandle(
    driver: SDL3Driver,
    window: SDLWindowHandle
  ) -> NativeSurfaceHandle? {
    #if os(macOS)
      guard driver.videoDriverName == "cocoa" else { return nil }
      let props = driver.windowProperties(for: window)
      guard props != 0 else { return nil }
      guard let nsWindow = driver.pointerProperty(props, name: "SDL.window.cocoa.window"),
        !nsWindow.isNull
      else {
        return nil
      }
      return nsWindow
    #else
      _ = driver
      _ = window
      return nil
    #endif
  }

  /// Applies initial min/max size constraints and resizability onto a freshly created SDL window.
  internal static func applyInitialWindowConstraints(
    driver: SDL3Driver,
    window: SDLWindowHandle,
    config: WindowConfig
  ) {
    if config.minSize.x > 0.0 || config.minSize.y > 0.0 {
      driver.setWindowMinimumSize(
        for: window,
        width: clampToInt32(config.minSize.x),
        height: clampToInt32(config.minSize.y)
      )
    }
    if let maxSize = config.maxSize, maxSize.x > 0.0 || maxSize.y > 0.0 {
      driver.setWindowMaximumSize(
        for: window,
        width: clampToInt32(maxSize.x),
        height: clampToInt32(maxSize.y)
      )
    }
    driver.setWindowResizable(for: window, resizable: config.resizable)
  }

  /// Installs the live-resize `SDL_AddEventWatch` watcher on macOS Cocoa windows.
  internal static func installLiveResizeWatcherIfSupported(
    driver: SDL3Driver,
    windowID: UInt32,
    nsWindow: NativeSurfaceHandle?,
    wakeShared: SDL3WakeHandle.SharedState
  ) -> SDL3LiveResizeWatcher? {
    guard let nsWindow, !nsWindow.isNull else { return nil }
    let watcher = SDL3LiveResizeWatcher(
      windowID: windowID,
      queryIsInLiveResize: { SDL3MacWindowChrome.isInLiveResize(nsWindow: nsWindow) },
      onWake: { wakeShared.wake() }
    )
    guard watcher.install(on: driver) else { return nil }
    return watcher
  }

  /// Queries real safe-area insets via macOS Cocoa chrome bridge or `SDL_GetWindowSafeArea`.
  internal static func querySafeAreaInsets(
    driver: SDL3Driver,
    window: SDLWindowHandle,
    nsWindow: NativeSurfaceHandle?,
    logicalWidth: Float,
    logicalHeight: Float
  ) -> EdgeInsets {
    if let nsWindow, let cocoaInsets = SDL3MacWindowChrome.safeAreaInsets(for: nsWindow) {
      return cocoaInsets
    }
    if let sdlInsets = driver.windowSafeAreaInsets(
      for: window,
      logicalWidth: logicalWidth,
      logicalHeight: logicalHeight
    ) {
      return sdlInsets
    }
    return .zero
  }

  /// Attaches the macOS native `NSEvent` scroll phase/momentum monitor to a real Cocoa `NSWindow*`.
  /// Returns `nil` for dummy/offscreen video drivers, non-macOS platforms, or null window handles.
  internal static func installMacScrollBridgeIfSupported(
    driver: SDL3Driver,
    window: SDLWindowHandle,
    drawsWhileInactive: Bool,
    wakeShared: SDL3WakeHandle.SharedState
  ) -> SDL3MacScrollBridge? {
    guard let nsWindow = resolveCocoaWindowHandle(driver: driver, window: window) else {
      return nil
    }
    return SDL3MacScrollBridge.install(
      nsWindow: nsWindow, drawsWhileInactive: drawsWhileInactive, wakeShared: wakeShared
    )
  }

  /// Reinterprets an SDL3 signed `Int64` X11 window property as an unsigned `UInt64` `Window` ID,
  /// preserving high-bit values without trapping and rejecting `0`.
  internal static func decodeX11WindowID(_ raw: Int64) -> UInt64? {
    guard raw != 0 else { return nil }
    return UInt64(bitPattern: raw)
  }
}

// MARK: - Window Configuration & State Effects

extension SDL3WindowHost {

  internal static func createWindowWithFallback(
    driver: SDL3Driver,
    title: String,
    width: Int32,
    height: Int32,
    flags: UInt64
  ) throws(SDL3HostError) -> SDLWindowHandle {
    do {
      return try driver.createWindow(title: title, width: width, height: height, flags: flags)
    } catch let firstError {
      let vulkanBit = UInt64(SERENA_SDL_WINDOW_VULKAN)
      guard (flags & vulkanBit) != 0 else {
        throw firstError
      }
      return try driver.createWindow(
        title: title,
        width: width,
        height: height,
        flags: flags & ~vulkanBit
      )
    }
  }

  internal static func validateWindowSize(
    config: WindowConfig
  ) throws(SDL3HostError) -> (Int32, Int32) {
    let w = config.width.isFinite ? config.width.rounded() : 0.0
    let h = config.height.isFinite ? config.height.rounded() : 0.0
    guard w >= 1.0 && h >= 1.0 && w <= 16_384.0 && h <= 16_384.0 else {
      throw .invalidSize(width: clampToInt32(w), height: clampToInt32(h))
    }
    return (Int32(w), Int32(h))
  }

  internal static func buildWindowFlags(
    config: WindowConfig,
    visible: Bool,
    overlaySpec: OverlaySpec?,
    videoDriverName: String
  ) -> UInt64 {
    var flags = UInt64(SERENA_SDL_WINDOW_HIGH_PIXEL_DENSITY)
    if config.resizable {
      flags |= UInt64(SERENA_SDL_WINDOW_RESIZABLE)
    }
    let isHeadlessDriver = videoDriverName == "dummy" || videoDriverName == "offscreen"
    if !visible || isHeadlessDriver {
      flags |= UInt64(SERENA_SDL_WINDOW_HIDDEN)
    }
    if !config.decorations {
      flags |= UInt64(SERENA_SDL_WINDOW_BORDERLESS)
    }
    if config.transparent {
      flags |= UInt64(SERENA_SDL_WINDOW_TRANSPARENT)
    }
    if let overlaySpec {
      if overlaySpec.layer == .overlay || overlaySpec.layer == .top {
        flags |= UInt64(SERENA_SDL_WINDOW_ALWAYS_ON_TOP)
      }
      if overlaySpec.nonActivating {
        flags |= UInt64(SERENA_SDL_WINDOW_UTILITY)
        if !overlaySpec.canBecomeKey {
          flags |= UInt64(SERENA_SDL_WINDOW_NOT_FOCUSABLE)
        }
      }
    }
    if !isHeadlessDriver {
      if videoDriverName == "cocoa" {
        flags |= UInt64(SERENA_SDL_WINDOW_METAL)
      } else if videoDriverName == "wayland" || videoDriverName == "x11" {
        flags |= UInt64(SERENA_SDL_WINDOW_VULKAN)
      }
    }
    return flags
  }

  internal static func buildInitialWindowState(
    driver: SDL3Driver,
    window: SDLWindowHandle,
    nsWindow: NativeSurfaceHandle? = nil,
    config: WindowConfig,
    overlaySpec: OverlaySpec?
  ) -> WindowState {
    var effectiveConfig = config
    if let actual = driver.windowSize(for: window), actual.width > 0, actual.height > 0 {
      effectiveConfig.width = Float(actual.width)
      effectiveConfig.height = Float(actual.height)
    }
    let displayScale = driver.windowDisplayScale(for: window)
    if displayScale.isFinite && displayScale > 0.0 {
      effectiveConfig.scaleFactor = WindowConfig.sanitizeScale(displayScale)
    } else if let pixels = driver.windowSizeInPixels(for: window),
      pixels.width > 0,
      effectiveConfig.width > 0.0
    {
      effectiveConfig.scaleFactor = WindowConfig.sanitizeScale(
        Float(pixels.width) / effectiveConfig.width
      )
    }
    let theme = SDL3EventTranslator.mapTheme(driver.systemTheme()) ?? .dark
    let flags = driver.windowFlags(for: window)
    let isFocused = (flags & UInt64(SERENA_SDL_WINDOW_INPUT_FOCUS)) != 0
    let safeArea = querySafeAreaInsets(
      driver: driver,
      window: window,
      nsWindow: nsWindow,
      logicalWidth: effectiveConfig.width,
      logicalHeight: effectiveConfig.height
    )
    return WindowState(
      config: effectiveConfig,
      overlaySpec: overlaySpec,
      theme: theme,
      isFocused: isFocused,
      safeAreaInsets: safeArea
    )
  }

  internal static func applyWindowEffects(
    of event: HostEvent,
    to windowState: inout WindowState
  ) {
    switch event {
    case .resize(let width, let height):
      guard width.isFinite && width >= 0.0 && height.isFinite && height >= 0.0 else { return }
      windowState.width = width
      windowState.height = height
      windowState.needsRedraw = width > 0.0 && height > 0.0
    case .scaleChange(let scale):
      guard scale.isFinite && scale > 0.0 else { return }
      windowState.scaleFactor = WindowConfig.sanitizeScale(scale)
      windowState.needsRedraw = true
    case .focusChange(let focused):
      windowState.isFocused = focused
    case .accessibilityDisplayChange:
      windowState.needsRedraw = true
    case .themeChange(let theme):
      windowState.theme = theme
      windowState.needsRedraw = true
    case .closeRequested:
      windowState.hasPendingCloseRequest = true
    case .safeAreaChange(let insets):
      windowState.safeAreaInsets = WindowConfig.sanitizeInsets(insets)
      windowState.needsRedraw = true
    case .liveResizeChange(let active):
      windowState.isInLiveResize = active
    case .nativeSurfaceFocused, .nativeSurfaceShortcut, .pointer, .key, .modifiersChanged,
      .scroll, .ime, .fileDragHover, .fileDragLeave, .fileDropBegan, .fileDropResolved,
      .fileDrop, .magnify, .scenePhaseChange, .systemWake, .displaysDidWake, .openURL:
      break
    }
  }

  internal static func clampToInt32(_ value: Float) -> Int32 {
    guard value.isFinite else { return 0 }
    let rounded = value.rounded()
    if rounded >= Float(Int32.max) { return Int32.max }
    if rounded <= Float(Int32.min) { return Int32.min }
    return Int32(rounded)
  }
}
