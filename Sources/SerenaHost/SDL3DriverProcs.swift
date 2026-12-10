internal import CSDL3

#if canImport(CSerenaSDL3Bridge)
  internal import CSerenaSDL3Bridge
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  internal import WinSDK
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

/// `@safe` ref-counted leaf owning either a dynamically opened `libSDL3` handle (`dlopen` or
/// `LoadLibraryW`) or a statically linked bundled `libSDL3.a` proc-table bridge.
///
/// Always kept alive via `withExtendedLifetime` across all C FFI invocations and released
/// strictly AFTER `SDL_Quit()` returns so handle teardown never races C execution.
@safe
internal final class SDL3LibraryBox: @unchecked Sendable {
  static let bundledLibrarySentinel = "<bundled:SDL3>"

  let path: String
  private let isBundledStatic: Bool
  #if os(Windows)
    private let module: HMODULE?
  #else
    private let handle: UnsafeMutableRawPointer?
  #endif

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
    self.isBundledStatic = true
    #if os(Windows)
      unsafe self.module = nil
    #else
      unsafe self.handle = nil
    #endif
  }

  #if os(Windows)
    @unsafe
    init(path: String, module: HMODULE?) {
      self.path = path
      self.isBundledStatic = false
      unsafe self.module = unsafe module
    }
  #else
    @unsafe
    init(path: String, handle: UnsafeMutableRawPointer?) {
      self.path = path
      self.isBundledStatic = false
      unsafe self.handle = unsafe handle
    }
  #endif

  static func openDynamic(_ path: String) -> SDL3LibraryBox? {
    guard !path.isEmpty && !path.utf8.contains(0) else { return nil }
    #if os(Windows)
      let loaded: HMODULE? = path.withCString(encodedAs: UTF16.self) { cPath in
        unsafe LoadLibraryW(cPath)
      }
      guard let module = unsafe loaded else { return nil }
      return unsafe SDL3LibraryBox(path: path, module: module)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let opened: UnsafeMutableRawPointer? = path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
      guard let handle = unsafe opened else { return nil }
      return unsafe SDL3LibraryBox(path: path, handle: handle)
    #else
      return nil
    #endif
  }

  func hasSymbol(_ name: String) -> Bool {
    unsafe loadSymbol(name) != nil
  }

  func loadSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
    if isBundledStatic {
      #if canImport(CSerenaSDL3Bridge)
        return name.withCString { cName -> UnsafeMutableRawPointer? in
          guard let ptr = unsafe serena_sdl3_bundled_symbol(cName) else { return nil }
          return unsafe UnsafeMutableRawPointer(mutating: ptr)
        }
      #else
        return nil
      #endif
    }
    return unsafe withExtendedLifetime(self) {
      #if os(Windows)
        guard let loaded = unsafe module else { return nil }
        return name.withCString { cName in
          guard let proc = unsafe GetProcAddress(loaded, cName) else { return nil }
          return unsafe unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        }
      #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        guard let rawHandle = unsafe handle else { return nil }
        return name.withCString { cName in
          unsafe dlsym(rawHandle, cName)
        }
      #else
        return nil
      #endif
    }
  }

  deinit {
    guard !isBundledStatic else { return }
    #if os(Windows)
      if let loaded = unsafe module {
        _ = unsafe FreeLibrary(loaded)
      }
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let rawHandle = unsafe handle {
        _ = unsafe dlclose(rawHandle)
      }
    #endif
  }
}

/// `@safe` leaf storing resolved SDL3 C ABI function pointers loaded via `dlsym`.
@safe
internal struct SDL3NativeProcs: @unchecked Sendable {
  let `init`: SerenaSDLProcInit
  let quit: SerenaSDLProcQuit
  let getVersion: SerenaSDLProcGetVersion
  let getError: SerenaSDLProcGetError
  let getCurrentVideoDriver: SerenaSDLProcGetCurrentVideoDriver
  let setHint: SerenaSDLProcSetHint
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
  let getPointerProperty: SerenaSDLProcGetPointerProperty
  let getNumberProperty: SerenaSDLProcGetNumberProperty
  let getSystemTheme: SerenaSDLProcGetSystemTheme
  let pollEvent: SerenaSDLProcPollEvent
  let waitEventTimeout: SerenaSDLProcWaitEventTimeout
  let registerEvents: SerenaSDLProcRegisterEvents
  let pushEvent: SerenaSDLProcPushEvent
  let startTextInput: SerenaSDLProcStartTextInput
  let stopTextInput: SerenaSDLProcStopTextInput
  let setTextInputArea: SerenaSDLProcSetTextInputArea
  let getClipboardText: SerenaSDLProcGetClipboardText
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
      setHint: core.setHint,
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
      getPointerProperty: window.getPointerProperty,
      getNumberProperty: window.getNumberProperty,
      getSystemTheme: window.getSystemTheme,
      pollEvent: io.pollEvent,
      waitEventTimeout: io.waitEventTimeout,
      registerEvents: io.registerEvents,
      pushEvent: io.pushEvent,
      startTextInput: io.startTextInput,
      stopTextInput: io.stopTextInput,
      setTextInputArea: io.setTextInputArea,
      getClipboardText: io.getClipboardText,
      setClipboardText: io.setClipboardText,
      free: io.free,
      createSystemCursor: io.createSystemCursor,
      setCursor: io.setCursor,
      destroyCursor: io.destroyCursor,
      metalCreateView: optionalSym(box, "SDL_Metal_CreateView"),
      metalGetLayer: optionalSym(box, "SDL_Metal_GetLayer"),
      metalDestroyView: optionalSym(box, "SDL_Metal_DestroyView"),
      setWindowMinimumSize: optionalSym(box, "SDL_SetWindowMinimumSize"),
      setWindowMaximumSize: optionalSym(box, "SDL_SetWindowMaximumSize"),
      setWindowResizable: optionalSym(box, "SDL_SetWindowResizable"),
      getWindowSafeArea: optionalSym(box, "SDL_GetWindowSafeArea"),
      setWindowHitTest: optionalSym(box, "SDL_SetWindowHitTest"),
      addEventWatch: optionalSym(box, "SDL_AddEventWatch"),
      removeEventWatch: optionalSym(box, "SDL_RemoveEventWatch"),
      raiseWindow: optionalSym(box, "SDL_RaiseWindow"),
      setWindowSize: optionalSym(box, "SDL_SetWindowSize"),
      setWindowPosition: optionalSym(box, "SDL_SetWindowPosition"),
      getWindowPosition: optionalSym(box, "SDL_GetWindowPosition"),
      setWindowFullscreen: optionalSym(box, "SDL_SetWindowFullscreen")
    )
  }

  private static func requireSym<T>(
    _ box: SDL3LibraryBox,
    _ name: String,
    as _: T.Type = T.self
  ) throws(SDL3HostError) -> T {
    guard let sym: T = optionalSym(box, name) else {
      throw .missingSymbol(name)
    }
    return sym
  }

  private static func optionalSym<T>(
    _ box: SDL3LibraryBox,
    _ name: String,
    as _: T.Type = T.self
  ) -> T? {
    guard let raw = unsafe box.loadSymbol(name) else { return nil }
    return unsafe unsafeBitCast(raw, to: T.self)
  }
}

@safe
private struct SDL3CoreProcs: @unchecked Sendable {
  let initFn: SerenaSDLProcInit
  let quit: SerenaSDLProcQuit
  let getVersion: SerenaSDLProcGetVersion
  let getError: SerenaSDLProcGetError
  let getCurrentVideoDriver: SerenaSDLProcGetCurrentVideoDriver
  let setHint: SerenaSDLProcSetHint
}

@safe
private struct SDL3WindowProcs: @unchecked Sendable {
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
  let getPointerProperty: SerenaSDLProcGetPointerProperty
  let getNumberProperty: SerenaSDLProcGetNumberProperty
  let getSystemTheme: SerenaSDLProcGetSystemTheme
}

@safe
private struct SDL3EventAndIOProcs: @unchecked Sendable {
  let pollEvent: SerenaSDLProcPollEvent
  let waitEventTimeout: SerenaSDLProcWaitEventTimeout
  let registerEvents: SerenaSDLProcRegisterEvents
  let pushEvent: SerenaSDLProcPushEvent
  let startTextInput: SerenaSDLProcStartTextInput
  let stopTextInput: SerenaSDLProcStopTextInput
  let setTextInputArea: SerenaSDLProcSetTextInputArea
  let getClipboardText: SerenaSDLProcGetClipboardText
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
      setHint: requireSym(box, "SDL_SetHint")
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
      startTextInput: requireSym(box, "SDL_StartTextInput"),
      stopTextInput: requireSym(box, "SDL_StopTextInput"),
      setTextInputArea: requireSym(box, "SDL_SetTextInputArea"),
      getClipboardText: requireSym(box, "SDL_GetClipboardText"),
      setClipboardText: requireSym(box, "SDL_SetClipboardText"),
      free: requireSym(box, "SDL_free"),
      createSystemCursor: requireSym(box, "SDL_CreateSystemCursor"),
      setCursor: requireSym(box, "SDL_SetCursor"),
      destroyCursor: requireSym(box, "SDL_DestroyCursor")
    )
  }
}
