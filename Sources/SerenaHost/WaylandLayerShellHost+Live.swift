import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// `@safe` ref-counted leaf owning a dynamically opened `libwayland-client` `dlopen` handle.
@safe
private final class WaylandLibraryBox: @unchecked Sendable {
  let path: String
  private let handle: UnsafeMutableRawPointer?

  @unsafe
  init(path: String, handle: UnsafeMutableRawPointer?) {
    self.path = path
    unsafe self.handle = unsafe handle
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let opened = unsafe handle {
        _ = unsafe dlclose(opened)
      }
    #endif
  }

  func resolve<T>(_ symbolName: String, as _: T.Type = T.self) -> T? {
    guard !symbolName.isEmpty && !symbolName.utf8.contains(0) else { return nil }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return withExtendedLifetime(self) {
        guard let opened = unsafe handle else { return nil }
        let raw: UnsafeMutableRawPointer? = symbolName.withCString { cName in
          unsafe dlsym(opened, cName)
        }
        guard let sym = unsafe raw else { return nil }
        return unsafe unsafeBitCast(sym, to: T.self)
      }
    #else
      return nil
    #endif
  }
}

/// `@safe` live `wl_display` connection binding `wl_registry`, `wl_compositor`, `wl_surface`,
/// `wl_region`, and `zwlr_layer_shell_v1` / `zwlr_layer_surface_v1` dynamically via
/// `libwayland-client.so.0`. Guarantees all `wl_proxy_destroy` calls execute strictly before
/// `wl_display_disconnect` and `dlclose`.
@safe
internal final class WaylandLiveConnection: Sendable {
  internal static let unboundProtocolReason =
    "wl_compositor and zwlr_layer_shell_v1 globals are not bound for live surface presentation"
  private static let wlMarshalFlagDestroy: UInt32 = 1

  @safe
  private struct ConnectionState: @unchecked Sendable {
    var libraryBox: WaylandLibraryBox?
    var procs: WaylandClientProcs?
    var display: UnsafeMutableRawPointer?
    var registry: UnsafeMutableRawPointer?
    var compositor: UnsafeMutableRawPointer?
    var layerShell: UnsafeMutableRawPointer?
    var surface: UnsafeMutableRawPointer?
    var layerSurface: UnsafeMutableRawPointer?
    var inputRegion: UnsafeMutableRawPointer?
    var compositorVersion: UInt32 = 0
    var layerShellVersion: UInt32 = 0
    var hasBoundCompositor = false
    var hasBoundLayerShell = false
  }

  private let state: Mutex<ConnectionState>

  /// `true` only when both `wl_compositor` and `zwlr_layer_shell_v1` protocol globals are bound.
  var isProtocolBound: Bool {
    state.withLock { current in
      current.libraryBox != nil && (unsafe current.display != nil)
        && current.hasBoundCompositor && current.hasBoundLayerShell
    }
  }

  /// Diagnostic confirming no `wl_registry` proxy outlives its stack-scoped listener table.
  var hasLiveRegistryProxy: Bool {
    state.withLock { unsafe $0.registry != nil }
  }

  @unsafe
  private init(initialState: ConnectionState) {
    self.state = Mutex(initialState)
  }

  deinit {
    disconnect()
  }

  static func connect(
    probeResult: WaylandProbeResult,
    surfaceConfig: WaylandLayerSurfaceConfig? = nil,
    width: UInt32 = 0,
    height: UInt32 = 0
  ) throws(WaylandLayerShellError) -> WaylandLiveConnection {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      guard let libraryPath = probeResult.waylandClientPath, !libraryPath.isEmpty,
        !libraryPath.utf8.contains(0)
      else {
        throw .waylandUnavailable
      }
      let rawHandle: UnsafeMutableRawPointer? = libraryPath.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
      guard let opened = unsafe rawHandle else {
        throw .waylandUnavailable
      }
      let box = unsafe WaylandLibraryBox(path: libraryPath, handle: opened)
      guard
        let connectFn: WaylandClientProcs.DisplayConnectFn = unsafe box.resolve(
          "wl_display_connect"
        ),
        let disconnectFn: WaylandClientProcs.DisplayDisconnectFn = unsafe box.resolve(
          "wl_display_disconnect"
        )
      else {
        throw .waylandUnavailable
      }
      let procs = unsafe WaylandClientProcs(
        displayConnect: connectFn,
        displayDisconnect: disconnectFn,
        displayRoundtrip: box.resolve("wl_display_roundtrip"),
        displayDispatchPending: box.resolve("wl_display_dispatch_pending"),
        displayFlush: box.resolve("wl_display_flush"),
        proxyDestroy: box.resolve("wl_proxy_destroy"),
        proxyAddListener: box.resolve("wl_proxy_add_listener"),
        proxyMarshalArrayFlags: box.resolve("wl_proxy_marshal_array_flags")
      )
      let displayName = probeResult.waylandDisplay ?? ""
      guard !displayName.utf8.contains(0) else {
        throw .connectionFailed("WAYLAND_DISPLAY contains an interior NUL byte")
      }
      let rawDisplay: UnsafeMutableRawPointer? = unsafe withExtendedLifetime(box) {
        if displayName.isEmpty {
          return unsafe procs.displayConnect(nil)
        }
        return displayName.withCString { cDisplay in
          unsafe procs.displayConnect(cDisplay)
        }
      }
      guard let display = unsafe rawDisplay else {
        let label = displayName.isEmpty ? "<default>" : displayName
        throw .connectionFailed("wl_display_connect returned null for '\(label)'")
      }
      var initial = unsafe ConnectionState(libraryBox: box, procs: procs, display: display)
      Self.bindRegistryAndLayerSurface(
        state: &initial,
        surfaceConfig: surfaceConfig,
        width: width,
        height: height
      )
      return unsafe WaylandLiveConnection(initialState: initial)
    #else
      _ = probeResult
      _ = surfaceConfig
      _ = width
      _ = height
      throw .waylandUnavailable
    #endif
  }
}

extension WaylandLiveConnection {
  #if os(Linux) && (canImport(Glibc) || canImport(Musl))
    private static func bindRegistryAndLayerSurface(
      state current: inout ConnectionState,
      surfaceConfig: WaylandLayerSurfaceConfig?,
      width: UInt32,
      height: UInt32
    ) {
      guard let box = current.libraryBox,
        let procs = current.procs,
        let display = unsafe current.display,
        let marshal = unsafe procs.proxyMarshalArrayFlags,
        let addListener = unsafe procs.proxyAddListener,
        let roundtrip = unsafe procs.displayRoundtrip,
        let destroyProxy = unsafe procs.proxyDestroy
      else {
        return
      }
      let table = WaylandProtocolTable.shared
      withExtendedLifetime(box) {
        var regArgs: [WLArgument] = [.newID]
        let registry = regArgs.withUnsafeMutableBufferPointer { buf in
          unsafe marshal(display, 1, table.wlRegistry, 1, 0, buf.baseAddress)
        }
        guard let registry = unsafe registry else { return }

        let discovery = WaylandRegistryDiscoveryContext(procs: procs)
        var listener: [UnsafeMutableRawPointer?] = unsafe [
          unsafeBitCast(serenaWaylandRegistryGlobal, to: UnsafeMutableRawPointer?.self),
          unsafeBitCast(serenaWaylandRegistryRemove, to: UnsafeMutableRawPointer?.self),
        ]
        withExtendedLifetime(discovery) {
          let userData = unsafe Unmanaged.passUnretained(discovery).toOpaque()
          listener.withUnsafeMutableBufferPointer { lBuf in
            guard let base = lBuf.baseAddress else { return }
            _ = unsafe addListener(registry, base, userData)
            _ = unsafe roundtrip(display)
            // Destroy registry strictly before `listener` and `discovery` leave scope so no
            // future `wl_display_dispatch_pending` can fire callbacks through dangling pointers.
            unsafe destroyProxy(registry)
          }
        }
        unsafe current.registry = nil
        unsafe current.compositor = unsafe discovery.compositorProxy
        current.compositorVersion = discovery.compositorVersion
        unsafe current.layerShell = unsafe discovery.layerShellProxy
        current.layerShellVersion = discovery.layerShellVersion
        current.hasBoundCompositor = (unsafe current.compositor != nil)
        current.hasBoundLayerShell = (unsafe current.layerShell != nil)

        unsafe Self.createLayerSurfaceLocked(
          state: &current,
          procs: procs,
          display: display,
          marshal: marshal,
          roundtrip: roundtrip,
          surfaceConfig: surfaceConfig,
          width: width,
          height: height
        )
      }
    }

    private static func createLayerSurfaceLocked(
      state current: inout ConnectionState,
      procs: WaylandClientProcs,
      display: UnsafeMutableRawPointer,
      marshal: WaylandClientProcs.ProxyMarshalArrayFlagsFn,
      roundtrip: WaylandClientProcs.DisplayIntOpFn,
      surfaceConfig: WaylandLayerSurfaceConfig?,
      width: UInt32,
      height: UInt32
    ) {
      let table = WaylandProtocolTable.shared
      guard let comp = unsafe current.compositor, let shell = unsafe current.layerShell else {
        return
      }
      var surfArgs: [WLArgument] = [.newID]
      let surface = surfArgs.withUnsafeMutableBufferPointer { buf in
        unsafe marshal(comp, 0, table.wlSurface, current.compositorVersion, 0, buf.baseAddress)
      }
      unsafe current.surface = unsafe surface
      guard let surface = unsafe surface, let cfg = surfaceConfig else { return }
      let layerSurf = cfg.namespace.withCString { cNs -> UnsafeMutableRawPointer? in
        var lsArgs: [WLArgument] = [
          .newID,
          unsafe .object(surface),
          unsafe .object(nil),
          .uint(cfg.layerProtocolValue),
          unsafe .string(cNs),
        ]
        return lsArgs.withUnsafeMutableBufferPointer { buf in
          unsafe marshal(
            shell, 0, table.wlrLayerSurface, current.layerShellVersion, 0, buf.baseAddress
          )
        }
      }
      unsafe current.layerSurface = unsafe layerSurf
      if let layerSurf = unsafe layerSurf {
        unsafe Self.applyLayerConfigLocked(
          procs: procs,
          layerSurface: layerSurf,
          surface: surface,
          version: current.layerShellVersion,
          config: cfg,
          width: width,
          height: height
        )
        _ = unsafe roundtrip(display)
      }
    }

    private static func applyLayerConfigLocked(
      procs: WaylandClientProcs,
      layerSurface: UnsafeMutableRawPointer,
      surface: UnsafeMutableRawPointer,
      version: UInt32,
      config: WaylandLayerSurfaceConfig,
      width: UInt32,
      height: UInt32
    ) {
      guard let marshal = unsafe procs.proxyMarshalArrayFlags else { return }
      if width > 0 || height > 0 {
        var sizeArgs: [WLArgument] = [.uint(width), .uint(height)]
        sizeArgs.withUnsafeMutableBufferPointer { buf in
          _ = unsafe marshal(layerSurface, 0, nil, version, 0, buf.baseAddress)
        }
      }
      var anchorArgs: [WLArgument] = [.uint(config.anchorBitmask)]
      anchorArgs.withUnsafeMutableBufferPointer { buf in
        _ = unsafe marshal(layerSurface, 1, nil, version, 0, buf.baseAddress)
      }
      var zoneArgs: [WLArgument] = [.int(config.exclusiveZone)]
      zoneArgs.withUnsafeMutableBufferPointer { buf in
        _ = unsafe marshal(layerSurface, 2, nil, version, 0, buf.baseAddress)
      }
      var marginArgs: [WLArgument] = [
        .int(config.margins.top), .int(config.margins.right),
        .int(config.margins.bottom), .int(config.margins.left),
      ]
      marginArgs.withUnsafeMutableBufferPointer { buf in
        _ = unsafe marshal(layerSurface, 3, nil, version, 0, buf.baseAddress)
      }
      var kbArgs: [WLArgument] = [.uint(config.keyboardInteractivityValue)]
      kbArgs.withUnsafeMutableBufferPointer { buf in
        _ = unsafe marshal(layerSurface, 4, nil, version, 0, buf.baseAddress)
      }
      _ = unsafe marshal(surface, 6, nil, 1, 0, nil)
    }
  #endif

  /// Updates the Wayland `wl_surface` input region (`wl_region`) for regional click-through.
  func updateInputRegions(_ regions: InputRegionRects, passThroughPointer: Bool) {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      let encoded = WaylandRegionEncoder.encodeInputRegion(
        regions: regions, passThroughPointer: passThroughPointer
      )
      state.withLock { current in
        guard let box = current.libraryBox,
          let procs = current.procs,
          let marshal = unsafe procs.proxyMarshalArrayFlags,
          let compositor = unsafe current.compositor,
          let surface = unsafe current.surface
        else {
          return
        }
        let table = WaylandProtocolTable.shared
        withExtendedLifetime(box) {
          if let oldRegion = unsafe current.inputRegion {
            _ = unsafe marshal(oldRegion, 0, nil, 1, Self.wlMarshalFlagDestroy, nil)
            unsafe current.inputRegion = nil
          }
          if let rects = encoded {
            var createArgs: [WLArgument] = [.newID]
            let newRegion = createArgs.withUnsafeMutableBufferPointer { buf in
              unsafe marshal(compositor, 1, table.wlRegion, 1, 0, buf.baseAddress)
            }
            if let region = unsafe newRegion {
              for rect in rects {
                var addArgs: [WLArgument] = [
                  .int(rect.x), .int(rect.y), .int(rect.width), .int(rect.height),
                ]
                addArgs.withUnsafeMutableBufferPointer { buf in
                  _ = unsafe marshal(region, 1, nil, 1, 0, buf.baseAddress)
                }
              }
              var setArgs: [WLArgument] = [unsafe .object(region)]
              setArgs.withUnsafeMutableBufferPointer { buf in
                _ = unsafe marshal(surface, 5, nil, 1, 0, buf.baseAddress)
              }
              unsafe current.inputRegion = unsafe region
            }
          } else {
            var setArgs: [WLArgument] = [unsafe .object(nil)]
            setArgs.withUnsafeMutableBufferPointer { buf in
              _ = unsafe marshal(surface, 5, nil, 1, 0, buf.baseAddress)
            }
          }
          _ = unsafe marshal(surface, 6, nil, 1, 0, nil)
          if let flush = unsafe procs.displayFlush, let display = unsafe current.display {
            _ = unsafe flush(display)
          }
        }
      }
    #else
      _ = regions
      _ = passThroughPointer
    #endif
  }

  /// Validates that a live Wayland connection has active `wl_compositor` and
  /// `zwlr_layer_shell_v1` protocol bindings before permitting framebuffer presentation.
  internal static func validateProtocolBinding(
    isConnected: Bool,
    hasBoundCompositor: Bool,
    hasBoundLayerShell: Bool
  ) throws(WaylandLayerShellError) {
    guard isConnected else {
      throw .alreadyClosed
    }
    guard hasBoundCompositor && hasBoundLayerShell else {
      throw .protocolNotBound(Self.unboundProtocolReason)
    }
  }

  func dispatchPending() {
    state.withLock { current in
      guard let box = current.libraryBox,
        let procs = current.procs,
        let dispatchPending = unsafe procs.displayDispatchPending,
        let display = unsafe current.display
      else {
        return
      }
      withExtendedLifetime(box) {
        _ = unsafe dispatchPending(display)
      }
    }
  }

  /// Verifies protocol bindings before presenting a framebuffer on a live Wayland connection.
  func present() throws(WaylandLayerShellError) {
    let snapshot = state.withLock { current in
      (
        isConnected: current.libraryBox != nil && (unsafe current.display != nil),
        hasBoundCompositor: current.hasBoundCompositor,
        hasBoundLayerShell: current.hasBoundLayerShell
      )
    }
    try Self.validateProtocolBinding(
      isConnected: snapshot.isConnected,
      hasBoundCompositor: snapshot.hasBoundCompositor,
      hasBoundLayerShell: snapshot.hasBoundLayerShell
    )
  }

  func disconnect() {
    let taken = state.withLock { current -> ConnectionState in
      let snapshot = current
      current.libraryBox = nil
      current.procs = nil
      unsafe current.display = nil
      unsafe current.registry = nil
      unsafe current.compositor = nil
      unsafe current.layerShell = nil
      unsafe current.surface = nil
      unsafe current.layerSurface = nil
      unsafe current.inputRegion = nil
      current.hasBoundCompositor = false
      current.hasBoundLayerShell = false
      return snapshot
    }
    if let box = taken.libraryBox, let procs = taken.procs {
      withExtendedLifetime(box) {
        if let destroyProxy = unsafe procs.proxyDestroy {
          if let region = unsafe taken.inputRegion { unsafe destroyProxy(region) }
          if let layerSurf = unsafe taken.layerSurface { unsafe destroyProxy(layerSurf) }
          if let surf = unsafe taken.surface { unsafe destroyProxy(surf) }
          if let shell = unsafe taken.layerShell { unsafe destroyProxy(shell) }
          if let comp = unsafe taken.compositor { unsafe destroyProxy(comp) }
          if let reg = unsafe taken.registry { unsafe destroyProxy(reg) }
        }
        if let display = unsafe taken.display {
          unsafe procs.displayDisconnect(display)
        }
      }
    }
    // `taken.libraryBox` drops strictly AFTER all `wl_proxy_destroy` + `wl_display_disconnect`.
  }
}
