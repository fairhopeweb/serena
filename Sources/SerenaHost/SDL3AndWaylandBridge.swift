#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// `@safe` internal POSIX dynamic-loader helpers shared by `SDL3DynamicLoader` and
/// `WaylandDynamicProbe`.
@safe
private enum DLProbe {
  static func candidates(
    baseNames: [String],
    searchPaths: [String],
    defaults: [String],
    includeDefaults: Bool
  ) -> [String] {
    var list: [String] = []
    for dir in searchPaths where !dir.isEmpty {
      let sep = dir.hasSuffix("/") ? "" : "/"
      for name in baseNames {
        list.append("\(dir)\(sep)\(name)")
      }
    }
    if includeDefaults {
      list.append(contentsOf: defaults)
    }
    return list
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    static func open(_ path: String) -> UnsafeMutableRawPointer? {
      path.withCString { unsafe dlopen($0, RTLD_NOW | RTLD_LOCAL) }
    }

    static func has(_ handle: UnsafeMutableRawPointer, _ name: String) -> Bool {
      name.withCString { unsafe dlsym(handle, $0) != nil }
    }

    static func resolve<T>(_ handle: UnsafeMutableRawPointer, _ name: String) -> T? {
      let raw: UnsafeMutableRawPointer? = name.withCString { unsafe dlsym(handle, $0) }
      guard let sym = unsafe raw else { return nil }
      return unsafe unsafeBitCast(sym, to: T.self)
    }
  #endif
}

/// Decoded SDL3 semantic version unpacked from `SDL_GetVersion()`.
@frozen
public struct SDL3Version: BitwiseCopyable, Sendable, Equatable, Hashable, CustomStringConvertible {
  public let major: Int32
  public let minor: Int32
  public let micro: Int32

  @inlinable
  public init(major: Int32, minor: Int32, micro: Int32) {
    self.major = major
    self.minor = minor
    self.micro = micro
  }

  /// Decodes SDL3's decimal-packed integer (`major * 1_000_000 + minor * 1_000 + micro`).
  @inlinable
  public init(packed: Int32) {
    let clamped = max(packed, 0)
    self.major = clamped / 1_000_000
    self.minor = (clamped / 1_000) % 1_000
    self.micro = clamped % 1_000
  }

  public var description: String {
    "\(major).\(minor).\(micro)"
  }
}

/// Resolved SDL3 C ABI function presence snapshot from a dynamically opened shared library.
@frozen
public struct SDL3ProcTable: BitwiseCopyable, Sendable, Equatable {
  public let hasGetVersion: Bool
  public let hasInit: Bool
  public let hasQuit: Bool
  public let hasCreateWindow: Bool
  public let hasDestroyWindow: Bool
  public let hasPollEvent: Bool
  public let hasGetClipboardText: Bool
  public let hasSetClipboardText: Bool

  public var isComplete: Bool {
    hasGetVersion && hasInit && hasQuit && hasCreateWindow && hasDestroyWindow && hasPollEvent
  }

  public var supportsClipboard: Bool {
    hasGetClipboardText && hasSetClipboardText
  }

  public init(
    hasGetVersion: Bool,
    hasInit: Bool,
    hasQuit: Bool,
    hasCreateWindow: Bool,
    hasDestroyWindow: Bool,
    hasPollEvent: Bool,
    hasGetClipboardText: Bool,
    hasSetClipboardText: Bool
  ) {
    self.hasGetVersion = hasGetVersion
    self.hasInit = hasInit
    self.hasQuit = hasQuit
    self.hasCreateWindow = hasCreateWindow
    self.hasDestroyWindow = hasDestroyWindow
    self.hasPollEvent = hasPollEvent
    self.hasGetClipboardText = hasGetClipboardText
    self.hasSetClipboardText = hasSetClipboardText
  }
}

/// Result of probing the host machine for a dynamically loadable SDL3 shared library.
public struct SDL3ProbeResult: Sendable, Equatable {
  public let isAvailable: Bool
  public let libraryPath: String?
  public let version: SDL3Version?
  public let procTable: SDL3ProcTable?
  public let probedCandidates: [String]

  public init(
    isAvailable: Bool,
    libraryPath: String?,
    version: SDL3Version?,
    procTable: SDL3ProcTable?,
    probedCandidates: [String]
  ) {
    self.isAvailable = isAvailable
    self.libraryPath = libraryPath
    self.version = version
    self.procTable = procTable
    self.probedCandidates = probedCandidates
  }
}

/// `@safe` dynamic `dlopen`/`dlsym`/`dlclose` loader for `libSDL3.so.0` / `libSDL3.dylib` /
/// `SDL3.dll` with zero link-time dependency on headless servers or CI containers.
@safe
public final class SDL3DynamicLoader: @unchecked Sendable {
  private typealias SDLGetVersionFn = @convention(c) () -> Int32

  public let probeResult: SDL3ProbeResult
  private let handle: UnsafeMutableRawPointer?
  private let getVersionFn: SDLGetVersionFn?

  public var isAvailable: Bool {
    probeResult.isAvailable
  }

  /// Default platform shared library names searched when probing SDL3.
  public static var defaultCandidates: [String] {
    #if os(macOS)
      return [
        "libSDL3.dylib",
        "libSDL3.0.dylib",
        "/opt/homebrew/opt/sdl3/lib/libSDL3.dylib",
        "/opt/homebrew/lib/libSDL3.dylib",
        "/usr/local/lib/libSDL3.dylib",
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

  /// Opens the first valid SDL3 shared library found across `searchPaths` and default candidates.
  public init(searchPaths: [String] = [], includeDefaultCandidates: Bool = true) {
    let baseNames = Self.defaultCandidates.filter { !$0.hasPrefix("/") }
    let candidates =
      includeDefaultCandidates
      ? SDL3LibraryDiscovery.candidatePaths(searchPaths: searchPaths)
      : DLProbe.candidates(
        baseNames: baseNames,
        searchPaths: searchPaths,
        defaults: Self.defaultCandidates,
        includeDefaults: false
      )
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var loadedHandle: UnsafeMutableRawPointer?
      var loadedPath: String?
      var loadedTable: SDL3ProcTable?
      var loadedVersionFn: SDLGetVersionFn?
      var loadedVersion: SDL3Version?

      for path in candidates {
        guard let rawHandle = unsafe DLProbe.open(path) else { continue }
        let table = unsafe Self.inspectSymbols(handle: rawHandle)
        if table.isComplete {
          unsafe loadedHandle = rawHandle
          loadedPath = path
          loadedTable = table
          let versionFn: SDLGetVersionFn? = unsafe DLProbe.resolve(rawHandle, "SDL_GetVersion")
          loadedVersionFn = versionFn
          if let versionFn {
            loadedVersion = SDL3Version(packed: versionFn())
          }
          break
        }
        _ = unsafe dlclose(rawHandle)
      }

      unsafe self.handle = loadedHandle
      self.getVersionFn = loadedVersionFn
      self.probeResult = SDL3ProbeResult(
        isAvailable: loadedTable != nil,
        libraryPath: loadedPath,
        version: loadedVersion,
        procTable: loadedTable,
        probedCandidates: candidates
      )
    #else
      unsafe self.handle = nil
      self.getVersionFn = nil
      self.probeResult = SDL3ProbeResult(
        isAvailable: false,
        libraryPath: nil,
        version: nil,
        procTable: nil,
        probedCandidates: candidates
      )
    #endif
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let rawHandle = unsafe handle {
        _ = unsafe dlclose(rawHandle)
      }
    #endif
  }

  /// Probes the host without retaining the shared library handle.
  public static func probe(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) -> SDL3ProbeResult {
    SDL3DynamicLoader(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    ).probeResult
  }

  /// Queries `SDL_GetVersion()` on the opened library, extending lifetime across the C call.
  public func queryVersion() -> SDL3Version? {
    withExtendedLifetime(self) {
      guard let versionFn = getVersionFn else { return nil }
      return SDL3Version(packed: versionFn())
    }
  }

  /// Checks whether the loaded SDL3 library exports a C symbol named `name`.
  public func hasSymbol(_ name: String) -> Bool {
    withExtendedLifetime(self) {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        guard let rawHandle = unsafe handle else { return false }
        return unsafe DLProbe.has(rawHandle, name)
      #else
        return false
      #endif
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func inspectSymbols(handle: UnsafeMutableRawPointer) -> SDL3ProcTable {
      SDL3ProcTable(
        hasGetVersion: unsafe DLProbe.has(handle, "SDL_GetVersion"),
        hasInit: unsafe DLProbe.has(handle, "SDL_Init"),
        hasQuit: unsafe DLProbe.has(handle, "SDL_Quit"),
        hasCreateWindow: unsafe DLProbe.has(handle, "SDL_CreateWindow"),
        hasDestroyWindow: unsafe DLProbe.has(handle, "SDL_DestroyWindow"),
        hasPollEvent: unsafe DLProbe.has(handle, "SDL_PollEvent"),
        hasGetClipboardText: unsafe DLProbe.has(handle, "SDL_GetClipboardText"),
        hasSetClipboardText: unsafe DLProbe.has(handle, "SDL_SetClipboardText")
      )
    }
  #endif
}

/// Resolved `libwayland-client` C ABI symbols needed for `xdg-shell` and `wlr-layer-shell`.
@frozen
public struct WaylandClientSymbols: BitwiseCopyable, Sendable, Equatable {
  public let hasDisplayConnect: Bool
  public let hasDisplayDisconnect: Bool
  public let hasDisplayDispatch: Bool
  public let hasDisplayRoundtrip: Bool
  public let hasProxyMarshalFlags: Bool

  public var isComplete: Bool {
    hasDisplayConnect && hasDisplayDisconnect && hasDisplayDispatch && hasDisplayRoundtrip
      && hasProxyMarshalFlags
  }

  public init(
    hasDisplayConnect: Bool,
    hasDisplayDisconnect: Bool,
    hasDisplayDispatch: Bool,
    hasDisplayRoundtrip: Bool,
    hasProxyMarshalFlags: Bool
  ) {
    self.hasDisplayConnect = hasDisplayConnect
    self.hasDisplayDisconnect = hasDisplayDisconnect
    self.hasDisplayDispatch = hasDisplayDispatch
    self.hasDisplayRoundtrip = hasDisplayRoundtrip
    self.hasProxyMarshalFlags = hasProxyMarshalFlags
  }
}

/// Resolved `libxkbcommon` C ABI symbols needed for native Wayland keymap translation.
@frozen
public struct XKBCommonSymbols: BitwiseCopyable, Sendable, Equatable {
  public let hasContextNew: Bool
  public let hasContextUnref: Bool
  public let hasKeymapNewFromString: Bool
  public let hasStateNew: Bool
  public let hasStateKeyGetUTF8: Bool

  public var isComplete: Bool {
    hasContextNew && hasContextUnref && hasKeymapNewFromString && hasStateNew
      && hasStateKeyGetUTF8
  }

  public init(
    hasContextNew: Bool,
    hasContextUnref: Bool,
    hasKeymapNewFromString: Bool,
    hasStateNew: Bool,
    hasStateKeyGetUTF8: Bool
  ) {
    self.hasContextNew = hasContextNew
    self.hasContextUnref = hasContextUnref
    self.hasKeymapNewFromString = hasKeymapNewFromString
    self.hasStateNew = hasStateNew
    self.hasStateKeyGetUTF8 = hasStateKeyGetUTF8
  }
}

/// Readiness classification for Linux native Wayland + `wlr-layer-shell` overlay hosting.
@frozen
public enum WaylandReadiness: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case unsupportedPlatform = 0
  case missingDisplayEnvironment = 1
  case missingLibraries = 2
  case ready = 3
}

/// Result of probing Linux Wayland (`libwayland-client` + `libxkbcommon` + `WAYLAND_DISPLAY`).
public struct WaylandProbeResult: Sendable, Equatable {
  public let readiness: WaylandReadiness
  public let waylandDisplay: String?
  public let waylandClientPath: String?
  public let xkbCommonPath: String?
  public let waylandSymbols: WaylandClientSymbols?
  public let xkbSymbols: XKBCommonSymbols?
  public let supportsLayerShell: Bool
  public let probedCandidates: [String]

  public var isAvailable: Bool {
    readiness == .ready
  }

  public init(
    readiness: WaylandReadiness,
    waylandDisplay: String?,
    waylandClientPath: String?,
    xkbCommonPath: String?,
    waylandSymbols: WaylandClientSymbols?,
    xkbSymbols: XKBCommonSymbols?,
    supportsLayerShell: Bool,
    probedCandidates: [String]
  ) {
    self.readiness = readiness
    self.waylandDisplay = waylandDisplay
    self.waylandClientPath = waylandClientPath
    self.xkbCommonPath = xkbCommonPath
    self.waylandSymbols = waylandSymbols
    self.xkbSymbols = xkbSymbols
    self.supportsLayerShell = supportsLayerShell
    self.probedCandidates = probedCandidates
  }
}

/// `@safe` dynamic prober on Linux for `libwayland-client.so.0`, `libxkbcommon.so.0`,
/// `WAYLAND_DISPLAY`, and `wlr-layer-shell` marshalling readiness.
@safe
public enum WaylandDynamicProbe {
  public static let defaultWaylandCandidates: [String] = [
    "libwayland-client.so.0", "libwayland-client.so",
  ]
  public static let defaultXKBCandidates: [String] = [
    "libxkbcommon.so.0", "libxkbcommon.so",
  ]

  /// Reads the `WAYLAND_DISPLAY` environment variable safely, returning `nil` when unset or empty.
  public static func readWaylandDisplayEnvironment() -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let raw = unsafe getenv("WAYLAND_DISPLAY") else { return nil }
      let value = unsafe String(cString: raw)
      return value.isEmpty ? nil : value
    #else
      return nil
    #endif
  }

  /// Pure readiness evaluator combining OS support, `WAYLAND_DISPLAY`, and probed symbol tables.
  public static func evaluateReadiness(
    isLinux: Bool,
    waylandDisplay: String?,
    waylandSymbols: WaylandClientSymbols?,
    xkbSymbols: XKBCommonSymbols?
  ) -> (readiness: WaylandReadiness, supportsLayerShell: Bool) {
    guard isLinux else { return (.unsupportedPlatform, false) }
    guard let display = waylandDisplay, !display.isEmpty else {
      return (.missingDisplayEnvironment, false)
    }
    guard let wl = waylandSymbols, wl.isComplete, let xkb = xkbSymbols, xkb.isComplete else {
      return (.missingLibraries, false)
    }
    return (.ready, wl.hasProxyMarshalFlags)
  }

  /// Probes `WAYLAND_DISPLAY`, `libwayland-client.so.0`, and `libxkbcommon.so.0` without crashing
  /// on headless containers or non-Linux hosts.
  public static func probe(
    waylandDisplayOverride: String? = nil,
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true,
    forceLibraryProbe: Bool = false
  ) -> WaylandProbeResult {
    let display = normalizeDisplay(waylandDisplayOverride ?? readWaylandDisplayEnvironment())
    let wlCandidates = DLProbe.candidates(
      baseNames: defaultWaylandCandidates,
      searchPaths: searchPaths,
      defaults: defaultWaylandCandidates,
      includeDefaults: includeDefaultCandidates
    )
    let xkbCandidates = DLProbe.candidates(
      baseNames: defaultXKBCandidates,
      searchPaths: searchPaths,
      defaults: defaultXKBCandidates,
      includeDefaults: includeDefaultCandidates
    )
    let allCandidates = wlCandidates + xkbCandidates

    #if os(Linux)
      let isLinux = true
    #else
      let isLinux = false
    #endif

    guard isLinux || forceLibraryProbe else {
      return WaylandProbeResult(
        readiness: .unsupportedPlatform,
        waylandDisplay: display,
        waylandClientPath: nil,
        xkbCommonPath: nil,
        waylandSymbols: nil,
        xkbSymbols: nil,
        supportsLayerShell: false,
        probedCandidates: allCandidates
      )
    }

    let (wlPath, wlSymbols) = probeWaylandClient(candidates: wlCandidates)
    let (xkbPath, xkbSymbols) = probeXKBCommon(candidates: xkbCandidates)
    let verdict = evaluateReadiness(
      isLinux: true,
      waylandDisplay: display,
      waylandSymbols: wlSymbols,
      xkbSymbols: xkbSymbols
    )
    return WaylandProbeResult(
      readiness: verdict.readiness,
      waylandDisplay: display,
      waylandClientPath: wlPath,
      xkbCommonPath: xkbPath,
      waylandSymbols: wlSymbols,
      xkbSymbols: xkbSymbols,
      supportsLayerShell: verdict.supportsLayerShell,
      probedCandidates: allCandidates
    )
  }

  private static func normalizeDisplay(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
  }

  private static func probeWaylandClient(
    candidates: [String]
  ) -> (path: String?, symbols: WaylandClientSymbols?) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var partial: (String, WaylandClientSymbols)?
      for path in candidates {
        guard let handle = unsafe DLProbe.open(path) else { continue }
        defer { _ = unsafe dlclose(handle) }
        let symbols = WaylandClientSymbols(
          hasDisplayConnect: unsafe DLProbe.has(handle, "wl_display_connect"),
          hasDisplayDisconnect: unsafe DLProbe.has(handle, "wl_display_disconnect"),
          hasDisplayDispatch: unsafe DLProbe.has(handle, "wl_display_dispatch"),
          hasDisplayRoundtrip: unsafe DLProbe.has(handle, "wl_display_roundtrip"),
          hasProxyMarshalFlags: unsafe DLProbe.has(handle, "wl_proxy_marshal_flags")
        )
        if symbols.isComplete { return (path, symbols) }
        if partial == nil { partial = (path, symbols) }
      }
      if let partial { return (partial.0, partial.1) }
    #endif
    return (nil, nil)
  }

  private static func probeXKBCommon(
    candidates: [String]
  ) -> (path: String?, symbols: XKBCommonSymbols?) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var partial: (String, XKBCommonSymbols)?
      for path in candidates {
        guard let handle = unsafe DLProbe.open(path) else { continue }
        defer { _ = unsafe dlclose(handle) }
        let symbols = XKBCommonSymbols(
          hasContextNew: unsafe DLProbe.has(handle, "xkb_context_new"),
          hasContextUnref: unsafe DLProbe.has(handle, "xkb_context_unref"),
          hasKeymapNewFromString: unsafe DLProbe.has(handle, "xkb_keymap_new_from_string"),
          hasStateNew: unsafe DLProbe.has(handle, "xkb_state_new"),
          hasStateKeyGetUTF8: unsafe DLProbe.has(handle, "xkb_state_key_get_utf8")
        )
        if symbols.isComplete { return (path, symbols) }
        if partial == nil { partial = (path, symbols) }
      }
      if let partial { return (partial.0, partial.1) }
    #endif
    return (nil, nil)
  }
}
