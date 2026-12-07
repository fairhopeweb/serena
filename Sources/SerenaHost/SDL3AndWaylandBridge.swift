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
      guard !path.isEmpty && !path.utf8.contains(0) else { return nil }
      return path.withCString { unsafe dlopen($0, RTLD_NOW | RTLD_LOCAL) }
    }

    static func has(_ handle: UnsafeMutableRawPointer, _ name: String) -> Bool {
      guard !name.isEmpty && !name.utf8.contains(0) else { return false }
      return name.withCString { unsafe dlsym(handle, $0) != nil }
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
package struct SDL3ProcTable: BitwiseCopyable, Sendable, Equatable {
  package let hasGetVersion: Bool
  package let hasInit: Bool
  package let hasQuit: Bool
  package let hasCreateWindow: Bool
  package let hasDestroyWindow: Bool
  package let hasPollEvent: Bool
  package let hasGetClipboardText: Bool
  package let hasSetClipboardText: Bool

  package var isComplete: Bool {
    hasGetVersion && hasInit && hasQuit && hasCreateWindow && hasDestroyWindow && hasPollEvent
  }

  package var supportsClipboard: Bool {
    hasGetClipboardText && hasSetClipboardText
  }

  package init(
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
package struct SDL3ProbeResult: Sendable, Equatable {
  package let isAvailable: Bool
  package let libraryPath: String?
  package let version: SDL3Version?
  package let procTable: SDL3ProcTable?
  package let probedCandidates: [String]

  package init(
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

/// `@safe` loader for SDL3 supporting statically bundled `libSDL3.a` as well as dynamic
/// `dlopen`/`dlsym`/`dlclose` resolution of `libSDL3.so.0` / `libSDL3.dylib` / `SDL3.dll`.
@safe
package final class SDL3DynamicLoader: @unchecked Sendable {
  private typealias SDLGetVersionFn = @convention(c) () -> Int32

  package let probeResult: SDL3ProbeResult
  private let libraryBox: SDL3LibraryBox?
  private let getVersionFn: SDLGetVersionFn?

  package var isAvailable: Bool {
    probeResult.isAvailable
  }

  /// Default platform shared library names searched when probing SDL3 dynamically.
  package static var defaultCandidates: [String] {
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

  /// Opens the first valid SDL3 library using 4-tier resolution:
  /// 1) explicit `SERENA_SDL3_LIB` / `searchPaths`, 2) bundled static `libSDL3.a`,
  /// 3) `.serena-deps/sdl3/lib/` + system/Homebrew fallback, 4) unavailable.
  package init(searchPaths: [String] = [], includeDefaultCandidates: Bool = true) {
    let explicit = SDL3LibraryDiscovery.explicitCandidates(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    )
    let fallback = includeDefaultCandidates ? SDL3LibraryDiscovery.fallbackDynamicCandidates() : []
    let candidates = SDL3LibraryDiscovery.mergeCandidatePaths(
      explicit: explicit,
      includeDefaultCandidates: includeDefaultCandidates,
      fallback: fallback
    )

    var loaded = Self.openFirstValidDynamic(in: explicit)
    if loaded == nil, includeDefaultCandidates, SDL3LibraryBox.isBundledStaticAvailable {
      let bundledBox = SDL3LibraryBox(bundledPath: SDL3LibraryBox.bundledLibrarySentinel)
      let table = Self.inspectSymbols(box: bundledBox)
      if table.isComplete {
        loaded = (bundledBox, table)
      }
    }
    if loaded == nil, includeDefaultCandidates {
      let explicitSet = Set(explicit)
      let remaining = fallback.filter { !explicitSet.contains($0) }
      loaded = Self.openFirstValidDynamic(in: remaining)
    }

    if let loaded {
      let versionFn = Self.resolveGetVersion(from: loaded.box)
      let version = withExtendedLifetime(loaded.box) {
        versionFn.map { SDL3Version(packed: $0()) }
      }
      self.libraryBox = loaded.box
      self.getVersionFn = versionFn
      self.probeResult = SDL3ProbeResult(
        isAvailable: true,
        libraryPath: loaded.box.path,
        version: version,
        procTable: loaded.table,
        probedCandidates: candidates
      )
    } else {
      self.libraryBox = nil
      self.getVersionFn = nil
      self.probeResult = SDL3ProbeResult(
        isAvailable: false,
        libraryPath: nil,
        version: nil,
        procTable: nil,
        probedCandidates: candidates
      )
    }
  }

  /// Probes the host without retaining the library handle.
  package static func probe(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) -> SDL3ProbeResult {
    SDL3DynamicLoader(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates
    ).probeResult
  }

  /// Queries `SDL_GetVersion()` on the opened library, extending lifetime across the C call.
  package func queryVersion() -> SDL3Version? {
    withExtendedLifetime(self) {
      guard let versionFn = getVersionFn else { return nil }
      return SDL3Version(packed: versionFn())
    }
  }

  /// Checks whether the loaded SDL3 library exports a C symbol named `name`.
  package func hasSymbol(_ name: String) -> Bool {
    withExtendedLifetime(self) {
      libraryBox?.hasSymbol(name) ?? false
    }
  }

  private static func openFirstValidDynamic(
    in candidates: [String]
  ) -> (box: SDL3LibraryBox, table: SDL3ProcTable)? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      for path in candidates {
        guard let rawHandle = unsafe DLProbe.open(path) else { continue }
        let box = unsafe SDL3LibraryBox(path: path, handle: rawHandle)
        let table = inspectSymbols(box: box)
        if table.isComplete {
          return (box, table)
        }
      }
    #endif
    return nil
  }

  private static func resolveGetVersion(from box: SDL3LibraryBox) -> SDLGetVersionFn? {
    guard let raw = unsafe box.loadSymbol("SDL_GetVersion") else { return nil }
    return unsafe unsafeBitCast(raw, to: SDLGetVersionFn.self)
  }

  private static func inspectSymbols(box: SDL3LibraryBox) -> SDL3ProcTable {
    SDL3ProcTable(
      hasGetVersion: box.hasSymbol("SDL_GetVersion"),
      hasInit: box.hasSymbol("SDL_Init"),
      hasQuit: box.hasSymbol("SDL_Quit"),
      hasCreateWindow: box.hasSymbol("SDL_CreateWindow"),
      hasDestroyWindow: box.hasSymbol("SDL_DestroyWindow"),
      hasPollEvent: box.hasSymbol("SDL_PollEvent"),
      hasGetClipboardText: box.hasSymbol("SDL_GetClipboardText"),
      hasSetClipboardText: box.hasSymbol("SDL_SetClipboardText")
    )
  }
}

/// Resolved `libwayland-client` C ABI symbols needed for `xdg-shell` and `wlr-layer-shell`.
package struct WaylandClientSymbols: BitwiseCopyable, Sendable, Equatable {
  package let hasDisplayConnect: Bool
  package let hasDisplayDisconnect: Bool
  package let hasDisplayDispatch: Bool
  package let hasDisplayRoundtrip: Bool
  package let hasProxyMarshalFlags: Bool

  package var isComplete: Bool {
    hasDisplayConnect && hasDisplayDisconnect && hasDisplayDispatch && hasDisplayRoundtrip
      && hasProxyMarshalFlags
  }

  package init(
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
package struct XKBCommonSymbols: BitwiseCopyable, Sendable, Equatable {
  package let hasContextNew: Bool
  package let hasContextUnref: Bool
  package let hasKeymapNewFromString: Bool
  package let hasStateNew: Bool
  package let hasStateKeyGetUTF8: Bool

  package var isComplete: Bool {
    hasContextNew && hasContextUnref && hasKeymapNewFromString && hasStateNew
      && hasStateKeyGetUTF8
  }

  package init(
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
package enum WaylandReadiness: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case unsupportedPlatform = 0
  case missingDisplayEnvironment = 1
  case missingLibraries = 2
  case ready = 3
}

/// Result of probing Linux Wayland (`libwayland-client` + `libxkbcommon` + `WAYLAND_DISPLAY`).
package struct WaylandProbeResult: Sendable, Equatable {
  package let readiness: WaylandReadiness
  package let waylandDisplay: String?
  package let waylandClientPath: String?
  package let xkbCommonPath: String?
  package let waylandSymbols: WaylandClientSymbols?
  package let xkbSymbols: XKBCommonSymbols?
  package let supportsLayerShell: Bool
  package let probedCandidates: [String]

  package var isAvailable: Bool {
    readiness == .ready
  }

  package init(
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
package enum WaylandDynamicProbe {
  package static let defaultWaylandCandidates: [String] = [
    "libwayland-client.so.0", "libwayland-client.so",
  ]
  package static let defaultXKBCandidates: [String] = [
    "libxkbcommon.so.0", "libxkbcommon.so",
  ]

  /// Reads the `WAYLAND_DISPLAY` environment variable safely, returning `nil` when unset or empty.
  package static func readWaylandDisplayEnvironment() -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let raw = unsafe getenv("WAYLAND_DISPLAY") else { return nil }
      let value = unsafe String(cString: raw)
      return value.isEmpty ? nil : value
    #else
      return nil
    #endif
  }

  /// Pure readiness evaluator combining OS support, `WAYLAND_DISPLAY`, and probed symbol tables.
  package static func evaluateReadiness(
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
  package static func probe(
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
