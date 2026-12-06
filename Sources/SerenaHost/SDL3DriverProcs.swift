internal import CSDL3

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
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

/// `@safe` ref-counted leaf owning a dynamically opened `libSDL3` `dlopen` handle.
///
/// Always kept alive via `withExtendedLifetime` across all C FFI invocations and released
/// strictly AFTER `SDL_Quit()` returns so `dlclose` never races C execution.
@safe
internal final class SDL3LibraryBox: @unchecked Sendable {
  let path: String
  private let handle: UnsafeMutableRawPointer?

  @unsafe
  init(path: String, handle: UnsafeMutableRawPointer?) {
    self.path = path
    unsafe self.handle = unsafe handle
  }

  func loadSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return unsafe withExtendedLifetime(self) {
        guard let rawHandle = unsafe handle else { return nil }
        return name.withCString { cName in
          unsafe dlsym(rawHandle, cName)
        }
      }
    #else
      return nil
    #endif
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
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
      metalDestroyView: optionalSym(box, "SDL_Metal_DestroyView")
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

/// `@safe` path discovery and `dlopen` helper for locating `libSDL3.{dylib,so.0}`.
@safe
internal enum SDL3LibraryDiscovery {
  static var platformLibraryNames: [String] {
    #if os(macOS)
      return ["libSDL3.dylib", "libSDL3.0.dylib"]
    #elseif os(Linux) || os(Android)
      return ["libSDL3.so.0", "libSDL3.so"]
    #elseif os(Windows)
      return ["SDL3.dll"]
    #else
      return []
    #endif
  }

  static var defaultSystemPaths: [String] {
    #if os(macOS)
      return [
        "/opt/homebrew/opt/sdl3/lib/libSDL3.dylib",
        "/opt/homebrew/lib/libSDL3.dylib",
        "/usr/local/lib/libSDL3.dylib",
        "libSDL3.dylib",
        "libSDL3.0.dylib",
      ]
    #elseif os(Linux) || os(Android)
      return [
        "libSDL3.so.0",
        "libSDL3.so",
        "/usr/lib/x86_64-linux-gnu/libSDL3.so.0",
        "/usr/lib/aarch64-linux-gnu/libSDL3.so.0",
      ]
    #elseif os(Windows)
      return ["SDL3.dll"]
    #else
      return []
    #endif
  }

  static func candidatePaths(searchPaths: [String] = []) -> [String] {
    var list: [String] = []
    var seen: Set<String> = []
    func appendUnique(_ path: String) {
      if !path.isEmpty && seen.insert(path).inserted {
        list.append(path)
      }
    }

    if let envPath = envString("SERENA_SDL3_LIB"), !envPath.isEmpty {
      appendUnique(envPath)
      let sep = envPath.hasSuffix("/") ? "" : "/"
      for name in platformLibraryNames {
        appendUnique("\(envPath)\(sep)\(name)")
      }
    }

    for entry in searchPaths where !entry.isEmpty {
      if entry.hasSuffix(".dylib") || entry.hasSuffix(".so") || entry.contains(".so.")
        || entry.hasSuffix(".dll")
      {
        appendUnique(entry)
      } else {
        let sep = entry.hasSuffix("/") ? "" : "/"
        for name in platformLibraryNames {
          appendUnique("\(entry)\(sep)\(name)")
        }
      }
    }

    if let cwd = currentWorkingDirectory(), !cwd.isEmpty {
      var dir = cwd
      for level in 0...4 {
        let sep = dir.hasSuffix("/") ? "" : "/"
        for name in platformLibraryNames {
          appendUnique("\(dir)\(sep).serena-deps/sdl3/lib/\(name)")
        }
        if level < 4 {
          guard let parent = parentDirectory(of: dir) else { break }
          dir = parent
        }
      }
    }

    for path in defaultSystemPaths {
      appendUnique(path)
    }
    return list
  }

  static func openFirstAvailable(
    searchPaths: [String] = []
  ) throws(SDL3HostError) -> (box: SDL3LibraryBox, procs: SDL3NativeProcs) {
    let candidates = candidatePaths(searchPaths: searchPaths)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var firstMissingSymbolError: SDL3HostError?
      for path in candidates {
        guard let rawHandle = unsafe openRaw(path) else { continue }
        let box = unsafe SDL3LibraryBox(path: path, handle: rawHandle)
        do {
          let procs = try SDL3NativeProcs.load(from: box)
          return (box, procs)
        } catch {
          if firstMissingSymbolError == nil {
            firstMissingSymbolError = error
          }
        }
      }
      if let symbolError = firstMissingSymbolError {
        throw symbolError
      }
    #endif
    throw .libraryUnavailable(searchedPaths: candidates)
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openRaw(_ path: String) -> UnsafeMutableRawPointer? {
      path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }
  #endif

  internal static func envString(_ name: String) -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #else
      return nil
    #endif
  }

  private static func currentWorkingDirectory() -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var buffer = [CChar](repeating: 0, count: 4_096)
      return buffer.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return nil }
        guard unsafe getcwd(base, ptr.count) != nil else { return nil }
        return unsafe String(cString: base)
      }
    #else
      return nil
    #endif
  }

  private static func parentDirectory(of path: String) -> String? {
    var trimmed = path
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    guard let slash = trimmed.lastIndex(of: "/") else { return nil }
    if slash == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    return String(trimmed[..<slash])
  }
}
