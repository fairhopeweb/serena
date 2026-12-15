internal import CSDL3
internal import SerenaCore

#if canImport(CSerenaSDL3Bridge)
  internal import CSerenaSDL3Bridge
#endif

internal enum SDLWindowTag {}
internal enum SDLMetalViewTag {}
internal enum SDLCursorTag {}

/// Zero-cost `@safe` phantom-typed handle around an opaque SDL3 pointer.
@safe
internal struct SDLHandle<Tag>: BitwiseCopyable, @unchecked Sendable, Equatable, Hashable {
  private let raw: UnsafeMutableRawPointer

  @unsafe
  init(_ raw: UnsafeMutableRawPointer) {
    unsafe self.raw = unsafe raw
  }

  @unsafe
  var pointer: UnsafeMutableRawPointer {
    unsafe raw
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    unsafe lhs.raw == rhs.raw
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(UInt(bitPattern: unsafe raw))
  }
}

internal typealias SDLWindowHandle = SDLHandle<SDLWindowTag>
internal typealias SDLMetalViewHandle = SDLHandle<SDLMetalViewTag>
internal typealias SDLCursorHandle = SDLHandle<SDLCursorTag>

internal typealias SerenaSDLHitTestCallback =
  @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafePointer<Int32>?,
    UnsafeMutableRawPointer?
  ) -> Int32

internal typealias SerenaSDLEventFilterCallback =
  @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutablePointer<SerenaSDLEvent>?
  ) -> Bool

internal typealias SerenaSDLProcSetWindowMinimumSize =
  @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Bool
internal typealias SerenaSDLProcSetWindowMaximumSize =
  @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Bool
internal typealias SerenaSDLProcSetWindowResizable =
  @convention(c) (UnsafeMutableRawPointer?, Bool) -> Bool
internal typealias SerenaSDLProcGetWindowSafeArea =
  @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<SerenaSDLRect>?) -> Bool
internal typealias SerenaSDLProcSetWindowHitTest =
  @convention(c) (
    UnsafeMutableRawPointer?,
    SerenaSDLHitTestCallback?,
    UnsafeMutableRawPointer?
  ) -> Bool
internal typealias SerenaSDLProcAddEventWatch =
  @convention(c) (SerenaSDLEventFilterCallback?, UnsafeMutableRawPointer?) -> Bool
internal typealias SerenaSDLProcRemoveEventWatch =
  @convention(c) (SerenaSDLEventFilterCallback?, UnsafeMutableRawPointer?) -> Void
internal typealias SerenaSDLProcRaiseWindow =
  @convention(c) (UnsafeMutableRawPointer?) -> Bool
internal typealias SerenaSDLProcSetWindowSize =
  @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Bool
internal typealias SerenaSDLProcSetWindowPosition =
  @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Bool
internal typealias SerenaSDLProcGetWindowPosition =
  @convention(c) (
    UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int32>?
  ) -> Bool
internal typealias SerenaSDLProcSetWindowFullscreen =
  @convention(c) (UnsafeMutableRawPointer?, Bool) -> Bool
internal typealias SerenaSDLProcHasEvents =
  @convention(c) (UInt32, UInt32) -> Bool

/// `@safe` ref-counted leaf owning either a dynamically opened `libSDL3` handle via
/// `SerenaCore.DynamicLibrary` or a statically linked bundled `libSDL3.a` proc-table bridge.
///
/// Always kept alive via `withExtendedLifetime` across all C FFI invocations and released
/// strictly AFTER `SDL_Quit()` returns so handle teardown never races C execution.
@safe
internal final class SDL3LibraryBox: Sendable {
  static let bundledLibrarySentinel = "<bundled:SDL3>"

  let path: String
  private let dynamicLibrary: DynamicLibrary?

  static var isBundledStaticAvailable: Bool {
    #if canImport(CSerenaSDL3Bridge)
      return "SDL_Init".withCString { cName in
        unsafe serena_sdl3_bundled_symbol(cName) != nil
      }
    #else
      return false
    #endif
  }

  init(bundledPath: String) {
    self.path = bundledPath
    self.dynamicLibrary = nil
  }

  private init(library: DynamicLibrary) {
    self.path = library.path
    self.dynamicLibrary = library
  }

  static func openDynamic(_ path: String) -> SDL3LibraryBox? {
    guard let library = DynamicLibrary(path: path) else { return nil }
    return SDL3LibraryBox(library: library)
  }

  func hasSymbol(_ name: String) -> Bool {
    if let dynamicLibrary { return dynamicLibrary.hasSymbol(named: name) }
    return unsafe loadSymbol(name, as: UnsafeRawPointer.self) != nil
  }

  /// `T` must match the symbol's C ABI, and this box must outlive all uses of the result.
  @unsafe
  func loadSymbol<T>(_ name: String, as type: T.Type = T.self) -> T? {
    if let dynamicLibrary {
      return unsafe dynamicLibrary.unsafeSymbol(named: name, as: type)
    }
    #if canImport(CSerenaSDL3Bridge)
      guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
      return name.withCString { cName in
        guard let ptr = unsafe serena_sdl3_bundled_symbol(cName) else { return nil }
        return unsafe unsafeBitCast(ptr, to: type)
      }
    #else
      return nil
    #endif
  }
}

/// `@safe` leaf storing resolved SDL3 C ABI function pointers loaded via `dlsym`.
@safe
internal struct SDL3NativeProcs: Sendable {
  let `init`: SerenaSDLProcInit
  let quit: SerenaSDLProcQuit
  let getVersion: SerenaSDLProcGetVersion
  let getError: SerenaSDLProcGetError
  let getCurrentVideoDriver: SerenaSDLProcGetCurrentVideoDriver
  let setHintWithPriority: SerenaSDLProcSetHintWithPriority
  let createWindow: SerenaSDLProcCreateWindow
  let destroyWindow: SerenaSDLProcDestroyWindow
  let getWindowID: SerenaSDLProcGetWindowID
  let getWindowSize: SerenaSDLProcGetWindowSize
  let getWindowSizeInPixels: SerenaSDLProcGetWindowSizeInPixels
  let getWindowDisplayScale: SerenaSDLProcGetWindowDisplayScale
  let setWindowTitle: SerenaSDLProcSetWindowTitle
  let showWindow: SerenaSDLProcShowWindow
  let hideWindow: SerenaSDLProcHideWindow
  let getWindowFlags: SerenaSDLProcGetWindowFlags
  let getWindowProperties: SerenaSDLProcGetWindowProperties
  let getGlobalProperties: SerenaSDLProcGetGlobalProperties
  let setPointerProperty: SerenaSDLProcSetPointerProperty
  let getPointerProperty: SerenaSDLProcGetPointerProperty
  let getNumberProperty: SerenaSDLProcGetNumberProperty
  let getSystemTheme: SerenaSDLProcGetSystemTheme
  let pollEvent: SerenaSDLProcPollEvent
  let waitEventTimeout: SerenaSDLProcWaitEventTimeout
  let registerEvents: SerenaSDLProcRegisterEvents
  let pushEvent: SerenaSDLProcPushEvent
  let getTicksNS: SerenaSDLProcGetTicksNS
  let clearComposition: SerenaSDLProcClearComposition
  let startTextInput: SerenaSDLProcStartTextInput
  let stopTextInput: SerenaSDLProcStopTextInput
  let setTextInputArea: SerenaSDLProcSetTextInputArea
  let getClipboardText: SerenaSDLProcGetClipboardText
  let getClipboardData: SerenaSDLProcGetClipboardData
  let setClipboardData: SerenaSDLProcSetClipboardData
  let hasClipboardData: SerenaSDLProcHasClipboardData
  let getClipboardMimeTypes: SerenaSDLProcGetClipboardMimeTypes
  let clearClipboardData: SerenaSDLProcClearClipboardData
  let setClipboardText: SerenaSDLProcSetClipboardText
  let free: SerenaSDLProcFree
  let createSystemCursor: SerenaSDLProcCreateSystemCursor
  let setCursor: SerenaSDLProcSetCursor
  let destroyCursor: SerenaSDLProcDestroyCursor
  let metalCreateView: SerenaSDLProcMetalCreateView?
  let metalGetLayer: SerenaSDLProcMetalGetLayer?
  let metalDestroyView: SerenaSDLProcMetalDestroyView?
  let setWindowMinimumSize: SerenaSDLProcSetWindowMinimumSize?
  let setWindowMaximumSize: SerenaSDLProcSetWindowMaximumSize?
  let setWindowResizable: SerenaSDLProcSetWindowResizable?
  let getWindowSafeArea: SerenaSDLProcGetWindowSafeArea?
  let setWindowHitTest: SerenaSDLProcSetWindowHitTest?
  let addEventWatch: SerenaSDLProcAddEventWatch?
  let removeEventWatch: SerenaSDLProcRemoveEventWatch?
  let raiseWindow: SerenaSDLProcRaiseWindow?
  let setWindowSize: SerenaSDLProcSetWindowSize?
  let setWindowPosition: SerenaSDLProcSetWindowPosition?
  let getWindowPosition: SerenaSDLProcGetWindowPosition?
  let setWindowFullscreen: SerenaSDLProcSetWindowFullscreen?
  let hasEvents: SerenaSDLProcHasEvents?

  static func load(from box: SDL3LibraryBox) throws(SDL3HostError) -> Self {
    let core = try loadCoreProcs(from: box)
    let window = try loadWindowProcs(from: box)
    let io = try loadEventAndIOProcs(from: box)
    return unsafe Self(
      init: core.initFn,
      quit: core.quit,
      getVersion: core.getVersion,
      getError: core.getError,
      getCurrentVideoDriver: core.getCurrentVideoDriver,
      setHintWithPriority: core.setHintWithPriority,
      createWindow: window.createWindow,
      destroyWindow: window.destroyWindow,
      getWindowID: window.getWindowID,
      getWindowSize: window.getWindowSize,
      getWindowSizeInPixels: window.getWindowSizeInPixels,
      getWindowDisplayScale: window.getWindowDisplayScale,
      setWindowTitle: window.setWindowTitle,
      showWindow: window.showWindow,
      hideWindow: window.hideWindow,
      getWindowFlags: window.getWindowFlags,
      getWindowProperties: window.getWindowProperties,
      getGlobalProperties: window.getGlobalProperties,
      setPointerProperty: window.setPointerProperty,
      getPointerProperty: window.getPointerProperty,
      getNumberProperty: window.getNumberProperty,
      getSystemTheme: window.getSystemTheme,
      pollEvent: io.pollEvent,
      waitEventTimeout: io.waitEventTimeout,
      registerEvents: io.registerEvents,
      pushEvent: io.pushEvent,
      getTicksNS: io.getTicksNS,
      clearComposition: io.clearComposition,
      startTextInput: io.startTextInput,
      stopTextInput: io.stopTextInput,
      setTextInputArea: io.setTextInputArea,
      getClipboardText: io.getClipboardText,
      getClipboardData: io.getClipboardData,
      setClipboardData: io.setClipboardData,
      hasClipboardData: io.hasClipboardData,
      getClipboardMimeTypes: io.getClipboardMimeTypes,
      clearClipboardData: io.clearClipboardData,
      setClipboardText: io.setClipboardText,
      free: io.free,
      createSystemCursor: io.createSystemCursor,
      setCursor: io.setCursor,
      destroyCursor: io.destroyCursor,
      metalCreateView: box.loadSymbol("SDL_Metal_CreateView"),
      metalGetLayer: box.loadSymbol("SDL_Metal_GetLayer"),
      metalDestroyView: box.loadSymbol("SDL_Metal_DestroyView"),
      setWindowMinimumSize: box.loadSymbol("SDL_SetWindowMinimumSize"),
      setWindowMaximumSize: box.loadSymbol("SDL_SetWindowMaximumSize"),
      setWindowResizable: box.loadSymbol("SDL_SetWindowResizable"),
      getWindowSafeArea: box.loadSymbol("SDL_GetWindowSafeArea"),
      setWindowHitTest: box.loadSymbol("SDL_SetWindowHitTest"),
      addEventWatch: box.loadSymbol("SDL_AddEventWatch"),
      removeEventWatch: box.loadSymbol("SDL_RemoveEventWatch"),
      raiseWindow: box.loadSymbol("SDL_RaiseWindow"),
      setWindowSize: box.loadSymbol("SDL_SetWindowSize"),
      setWindowPosition: box.loadSymbol("SDL_SetWindowPosition"),
      getWindowPosition: box.loadSymbol("SDL_GetWindowPosition"),
      setWindowFullscreen: box.loadSymbol("SDL_SetWindowFullscreen"),
      hasEvents: box.loadSymbol("SDL_HasEvents")
    )
  }

  @unsafe
  private static func requireSym<T>(
    _ box: SDL3LibraryBox,
    _ name: String
  ) throws(SDL3HostError) -> T {
    guard let sym: T = unsafe box.loadSymbol(name) else {
      throw .missingSymbol(name)
    }
    return sym
  }
}

@safe
private struct SDL3CoreProcs: Sendable {
  let initFn: SerenaSDLProcInit
  let quit: SerenaSDLProcQuit
  let getVersion: SerenaSDLProcGetVersion
  let getError: SerenaSDLProcGetError
  let getCurrentVideoDriver: SerenaSDLProcGetCurrentVideoDriver
  let setHintWithPriority: SerenaSDLProcSetHintWithPriority
}

@safe
private struct SDL3WindowProcs: Sendable {
  let createWindow: SerenaSDLProcCreateWindow
  let destroyWindow: SerenaSDLProcDestroyWindow
  let getWindowID: SerenaSDLProcGetWindowID
  let getWindowSize: SerenaSDLProcGetWindowSize
  let getWindowSizeInPixels: SerenaSDLProcGetWindowSizeInPixels
  let getWindowDisplayScale: SerenaSDLProcGetWindowDisplayScale
  let setWindowTitle: SerenaSDLProcSetWindowTitle
  let showWindow: SerenaSDLProcShowWindow
  let hideWindow: SerenaSDLProcHideWindow
  let getWindowFlags: SerenaSDLProcGetWindowFlags
  let getWindowProperties: SerenaSDLProcGetWindowProperties
  let getGlobalProperties: SerenaSDLProcGetGlobalProperties
  let setPointerProperty: SerenaSDLProcSetPointerProperty
  let getPointerProperty: SerenaSDLProcGetPointerProperty
  let getNumberProperty: SerenaSDLProcGetNumberProperty
  let getSystemTheme: SerenaSDLProcGetSystemTheme
}

@safe
private struct SDL3EventAndIOProcs: Sendable {
  let pollEvent: SerenaSDLProcPollEvent
  let waitEventTimeout: SerenaSDLProcWaitEventTimeout
  let registerEvents: SerenaSDLProcRegisterEvents
  let pushEvent: SerenaSDLProcPushEvent
  let getTicksNS: SerenaSDLProcGetTicksNS
  let clearComposition: SerenaSDLProcClearComposition
  let startTextInput: SerenaSDLProcStartTextInput
  let stopTextInput: SerenaSDLProcStopTextInput
  let setTextInputArea: SerenaSDLProcSetTextInputArea
  let getClipboardText: SerenaSDLProcGetClipboardText
  let getClipboardData: SerenaSDLProcGetClipboardData
  let setClipboardData: SerenaSDLProcSetClipboardData
  let hasClipboardData: SerenaSDLProcHasClipboardData
  let getClipboardMimeTypes: SerenaSDLProcGetClipboardMimeTypes
  let clearClipboardData: SerenaSDLProcClearClipboardData
  let setClipboardText: SerenaSDLProcSetClipboardText
  let free: SerenaSDLProcFree
  let createSystemCursor: SerenaSDLProcCreateSystemCursor
  let setCursor: SerenaSDLProcSetCursor
  let destroyCursor: SerenaSDLProcDestroyCursor
}

extension SDL3NativeProcs {
  private static func loadCoreProcs(
    from box: SDL3LibraryBox
  ) throws(SDL3HostError) -> SDL3CoreProcs {
    try unsafe SDL3CoreProcs(
      initFn: requireSym(box, "SDL_Init"),
      quit: requireSym(box, "SDL_Quit"),
      getVersion: requireSym(box, "SDL_GetVersion"),
      getError: requireSym(box, "SDL_GetError"),
      getCurrentVideoDriver: requireSym(box, "SDL_GetCurrentVideoDriver"),
      setHintWithPriority: requireSym(box, "SDL_SetHintWithPriority")
    )
  }

  private static func loadWindowProcs(
    from box: SDL3LibraryBox
  ) throws(SDL3HostError) -> SDL3WindowProcs {
    try unsafe SDL3WindowProcs(
      createWindow: requireSym(box, "SDL_CreateWindow"),
      destroyWindow: requireSym(box, "SDL_DestroyWindow"),
      getWindowID: requireSym(box, "SDL_GetWindowID"),
      getWindowSize: requireSym(box, "SDL_GetWindowSize"),
      getWindowSizeInPixels: requireSym(box, "SDL_GetWindowSizeInPixels"),
      getWindowDisplayScale: requireSym(box, "SDL_GetWindowDisplayScale"),
      setWindowTitle: requireSym(box, "SDL_SetWindowTitle"),
      showWindow: requireSym(box, "SDL_ShowWindow"),
      hideWindow: requireSym(box, "SDL_HideWindow"),
      getWindowFlags: requireSym(box, "SDL_GetWindowFlags"),
      getWindowProperties: requireSym(box, "SDL_GetWindowProperties"),
      getGlobalProperties: requireSym(box, "SDL_GetGlobalProperties"),
      setPointerProperty: requireSym(box, "SDL_SetPointerProperty"),
      getPointerProperty: requireSym(box, "SDL_GetPointerProperty"),
      getNumberProperty: requireSym(box, "SDL_GetNumberProperty"),
      getSystemTheme: requireSym(box, "SDL_GetSystemTheme")
    )
  }

  private static func loadEventAndIOProcs(
    from box: SDL3LibraryBox
  ) throws(SDL3HostError) -> SDL3EventAndIOProcs {
    try unsafe SDL3EventAndIOProcs(
      pollEvent: requireSym(box, "SDL_PollEvent"),
      waitEventTimeout: requireSym(box, "SDL_WaitEventTimeout"),
      registerEvents: requireSym(box, "SDL_RegisterEvents"),
      pushEvent: requireSym(box, "SDL_PushEvent"),
      getTicksNS: requireSym(box, "SDL_GetTicksNS"),
      clearComposition: requireSym(box, "SDL_ClearComposition"),
      startTextInput: requireSym(box, "SDL_StartTextInput"),
      stopTextInput: requireSym(box, "SDL_StopTextInput"),
      setTextInputArea: requireSym(box, "SDL_SetTextInputArea"),
      getClipboardText: requireSym(box, "SDL_GetClipboardText"),
      getClipboardData: requireSym(box, "SDL_GetClipboardData"),
      setClipboardData: requireSym(box, "SDL_SetClipboardData"),
      hasClipboardData: requireSym(box, "SDL_HasClipboardData"),
      getClipboardMimeTypes: requireSym(box, "SDL_GetClipboardMimeTypes"),
      clearClipboardData: requireSym(box, "SDL_ClearClipboardData"),
      setClipboardText: requireSym(box, "SDL_SetClipboardText"),
      free: requireSym(box, "SDL_free"),
      createSystemCursor: requireSym(box, "SDL_CreateSystemCursor"),
      setCursor: requireSym(box, "SDL_SetCursor"),
      destroyCursor: requireSym(box, "SDL_DestroyCursor")
    )
  }
}

extension SDL3NativeProcs {
  func configureVideoHints(_ driver: String?) -> Bool {
    if let driver, !driver.isEmpty {
      _ = setHint("SDL_VIDEO_DRIVER", value: driver)
    }
    let required = UInt32(SERENA_SDL_HINT_OVERRIDE)
    #if os(macOS)
      _ = setHint("SDL_MAC_SCROLL_MOMENTUM", value: "1")
    #elseif os(Windows)
      // The owner waits without removing messages. A disabled SDL pump leaves the same
      // input ready on every turn, including WM_QUIT.
      guard setHint("SDL_WINDOWS_ENABLE_MESSAGELOOP", value: "1", priority: required) else {
        return false
      }
    #endif
    // Only an explicit application quit should produce the global SDL event.
    _ = setHint("SDL_QUIT_ON_LAST_WINDOW_CLOSE", value: "0", priority: required)
    // Preserve the layout symbol for French number rows and non-Latin shortcuts.
    _ = setHint("SDL_KEYCODE_OPTIONS", value: "none", priority: required)
    return true
  }

  private func setHint(
    _ name: String, value: String, priority: UInt32 = UInt32(SERENA_SDL_HINT_NORMAL)
  ) -> Bool {
    value.withCString { cValue in
      name.withCString { cName in
        unsafe setHintWithPriority(cName, cValue, priority)
      }
    }
  }
}
