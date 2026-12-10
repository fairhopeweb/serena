internal import SerenaLayout

/// X11 override-redirect fallback metadata synthesized when a Linux session lacks
/// `zwlr_layer_shell_v1` (such as X11 or XWayland compositors).
public struct X11OverrideRedirectFallbackSpec: Sendable, Equatable, Hashable {
  public let overrideRedirect: Bool
  public let windowTypeAtom: String
  public let stateAtoms: [String]
  public let acceptsInput: Bool
  public let inputRegions: InputRegionRects

  public init(from spec: OverlaySpec, inputRegions: InputRegionRects = InputRegionRects()) {
    self.overrideRedirect = spec.nonActivating
    switch spec.windowLevel {
    case .floating:
      self.windowTypeAtom = "_NET_WM_WINDOW_TYPE_UTILITY"
    case .status:
      self.windowTypeAtom = "_NET_WM_WINDOW_TYPE_DOCK"
    case .overlay:
      self.windowTypeAtom = "_NET_WM_WINDOW_TYPE_NOTIFICATION"
    }
    var atoms = ["_NET_WM_STATE_ABOVE", "_NET_WM_STATE_STICKY"]
    if spec.nonActivating {
      atoms.append("_NET_WM_STATE_SKIP_TASKBAR")
      atoms.append("_NET_WM_STATE_SKIP_PAGER")
    }
    self.stateAtoms = atoms
    self.acceptsInput = !spec.passThroughPointer || !inputRegions.isEmpty
    self.inputRegions = inputRegions
  }
}

/// Sanitized integer rectangle ready for Wayland `wl_region.add(x, y, width, height)`.
@frozen
public struct WaylandRegionRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let x: Int32
  public let y: Int32
  public let width: Int32
  public let height: Int32

  @inlinable
  public init(x: Int32, y: Int32, width: Int32, height: Int32) {
    self.x = x
    self.y = y
    self.width = max(width, 0)
    self.height = max(height, 0)
  }
}

/// Pure encoder translating Serena `OverlaySpec` and `InputRegionRects` into deterministic Wayland
/// `wl_region` integer rectangles and protocol argument words.
package enum WaylandRegionEncoder {
  /// Converts floating-point interactive rectangles into non-empty integer `wl_region` rectangles.
  /// Returns `nil` when the entire surface should accept pointer input (`set_input_region(NULL)`),
  /// an empty array when the entire surface should pass pointer events through, or a non-empty list
  /// for regional click-through.
  package static func encodeInputRegion(
    regions: InputRegionRects,
    passThroughPointer: Bool
  ) -> [WaylandRegionRect]? {
    if regions.isEmpty {
      return passThroughPointer ? [] : nil
    }
    var encoded: [WaylandRegionRect] = []
    encoded.reserveCapacity(regions.count)
    for rect in regions.rects {
      let x = clampInt32(rect.x.rounded(.down))
      let y = clampInt32(rect.y.rounded(.down))
      let w = clampInt32(rect.width.rounded(.up))
      let h = clampInt32(rect.height.rounded(.up))
      if w > 0 && h > 0 {
        encoded.append(WaylandRegionRect(x: x, y: y, width: w, height: h))
      }
    }
    return encoded
  }

  private static func clampInt32(_ value: Float) -> Int32 {
    guard value.isFinite else { return 0 }
    if value >= Float(Int32.max) { return Int32.max }
    if value <= Float(Int32.min) { return Int32.min }
    return Int32(value)
  }
}

/// C-ABI-compatible 8-byte `union wl_argument` word used with `wl_proxy_marshal_array_flags`.
@frozen
@safe
package struct WLArgument: BitwiseCopyable, Sendable, Equatable {
  package var raw: UInt64

  package init(raw: UInt64 = 0) {
    self.raw = raw
  }

  package static func uint(_ value: UInt32) -> Self {
    Self(raw: UInt64(value))
  }

  package static func int(_ value: Int32) -> Self {
    Self(raw: UInt64(UInt32(bitPattern: value)))
  }

  package static var newID: Self {
    Self(raw: 0)
  }

  @unsafe
  package static func object(_ pointer: UnsafeMutableRawPointer?) -> Self {
    Self(raw: UInt64(UInt(bitPattern: pointer)))
  }

  @unsafe
  package static func string(_ pointer: UnsafePointer<CChar>?) -> Self {
    Self(raw: UInt64(UInt(bitPattern: pointer)))
  }
}

/// C-ABI-frozen layout matching `struct wl_message` from `wayland-util.h`.
@frozen
@safe
package struct WLMessageC {
  package var name: UnsafePointer<CChar>?
  package var signature: UnsafePointer<CChar>?
  package var types: UnsafePointer<UnsafePointer<WLInterfaceC>?>?
}

/// C-ABI-frozen layout matching `struct wl_interface` from `wayland-util.h`.
@frozen
@safe
package struct WLInterfaceC {
  package var name: UnsafePointer<CChar>?
  package var version: Int32
  package var methodCount: Int32
  package var methods: UnsafePointer<WLMessageC>?
  package var eventCount: Int32
  package var events: UnsafePointer<WLMessageC>?
}

/// `@safe` arena helper constructing immutable C-ABI `wl_interface` tables once at process init.
@safe
private final class WLArenaBuilder {
  var ownedBitPatterns: [UInt] = []

  func cstr(_ s: String) -> UnsafePointer<CChar> {
    let utf8 = Array(s.utf8) + [0]
    let buf = UnsafeMutablePointer<CChar>.allocate(capacity: utf8.count)
    for idx in utf8.indices {
      unsafe buf[idx] = CChar(bitPattern: utf8[idx])
    }
    ownedBitPatterns.append(UInt(bitPattern: buf))
    return unsafe UnsafePointer(buf)
  }

  func types(_ items: [UnsafePointer<WLInterfaceC>?])
    -> UnsafePointer<UnsafePointer<WLInterfaceC>?>
  {
    let count = max(unsafe items.count, 1)
    let buf = UnsafeMutablePointer<UnsafePointer<WLInterfaceC>?>.allocate(capacity: count)
    for idx in 0..<count {
      unsafe buf[idx] = idx < items.count ? items[idx] : nil
    }
    ownedBitPatterns.append(UInt(bitPattern: buf))
    return unsafe UnsafePointer(buf)
  }

  func messages(_ list: [WLMessageC]) -> UnsafePointer<WLMessageC>? {
    guard !list.isEmpty else { return nil }
    let buf = UnsafeMutablePointer<WLMessageC>.allocate(capacity: list.count)
    for (idx, msg) in list.enumerated() {
      unsafe buf[idx] = msg
    }
    ownedBitPatterns.append(UInt(bitPattern: buf))
    return unsafe UnsafePointer(buf)
  }

  func interface() -> UnsafeMutablePointer<WLInterfaceC> {
    let ptr = UnsafeMutablePointer<WLInterfaceC>.allocate(capacity: 1)
    unsafe ptr.initialize(
      to: WLInterfaceC(
        name: nil, version: 0, methodCount: 0, methods: nil, eventCount: 0, events: nil
      )
    )
    ownedBitPatterns.append(UInt(bitPattern: ptr))
    return unsafe ptr
  }

  func buildCoreInterfaces(
    regPtr: UnsafeMutablePointer<WLInterfaceC>,
    compPtr: UnsafeMutablePointer<WLInterfaceC>,
    surfPtr: UnsafeMutablePointer<WLInterfaceC>,
    regionPtr: UnsafeMutablePointer<WLInterfaceC>,
    null4: UnsafePointer<UnsafePointer<WLInterfaceC>?>
  ) {
    let surfTypes = unsafe types([UnsafePointer(surfPtr)])
    let regionTypes = unsafe types([UnsafePointer(regionPtr)])
    unsafe regPtr.pointee = WLInterfaceC(
      name: cstr("wl_registry"), version: 1, methodCount: 1,
      methods: messages([WLMessageC(name: cstr("bind"), signature: cstr("usun"), types: null4)]),
      eventCount: 2,
      events: messages([
        WLMessageC(name: cstr("global"), signature: cstr("usu"), types: null4),
        WLMessageC(name: cstr("global_remove"), signature: cstr("u"), types: null4),
      ])
    )
    unsafe compPtr.pointee = WLInterfaceC(
      name: cstr("wl_compositor"), version: 4, methodCount: 2,
      methods: messages([
        WLMessageC(name: cstr("create_surface"), signature: cstr("n"), types: surfTypes),
        WLMessageC(name: cstr("create_region"), signature: cstr("n"), types: regionTypes),
      ]),
      eventCount: 0, events: nil
    )
    unsafe regionPtr.pointee = WLInterfaceC(
      name: cstr("wl_region"), version: 1, methodCount: 3,
      methods: messages([
        WLMessageC(name: cstr("destroy"), signature: cstr(""), types: null4),
        WLMessageC(name: cstr("add"), signature: cstr("iiii"), types: null4),
        WLMessageC(name: cstr("subtract"), signature: cstr("iiii"), types: null4),
      ]),
      eventCount: 0, events: nil
    )
    unsafe surfPtr.pointee = WLInterfaceC(
      name: cstr("wl_surface"), version: 4, methodCount: 7,
      methods: messages([
        WLMessageC(name: cstr("destroy"), signature: cstr(""), types: null4),
        WLMessageC(name: cstr("attach"), signature: cstr("?oii"), types: null4),
        WLMessageC(name: cstr("damage"), signature: cstr("iiii"), types: null4),
        WLMessageC(name: cstr("frame"), signature: cstr("n"), types: null4),
        WLMessageC(name: cstr("set_opaque_region"), signature: cstr("?o"), types: regionTypes),
        WLMessageC(name: cstr("set_input_region"), signature: cstr("?o"), types: regionTypes),
        WLMessageC(name: cstr("commit"), signature: cstr(""), types: null4),
      ]),
      eventCount: 2,
      events: messages([
        WLMessageC(name: cstr("enter"), signature: cstr("o"), types: null4),
        WLMessageC(name: cstr("leave"), signature: cstr("o"), types: null4),
      ])
    )
  }

  func buildLayerShellInterfaces(
    surfPtr: UnsafeMutablePointer<WLInterfaceC>,
    shellPtr: UnsafeMutablePointer<WLInterfaceC>,
    layerSurfPtr: UnsafeMutablePointer<WLInterfaceC>,
    null4: UnsafePointer<UnsafePointer<WLInterfaceC>?>
  ) {
    let getLayerTypes = unsafe types([
      UnsafePointer(layerSurfPtr), UnsafePointer(surfPtr), nil, nil, nil,
    ])
    unsafe shellPtr.pointee = WLInterfaceC(
      name: cstr("zwlr_layer_shell_v1"), version: 4, methodCount: 2,
      methods: messages([
        WLMessageC(
          name: cstr("get_layer_surface"), signature: cstr("no?ous"), types: getLayerTypes),
        WLMessageC(name: cstr("destroy"), signature: cstr(""), types: null4),
      ]),
      eventCount: 0, events: nil
    )
    unsafe layerSurfPtr.pointee = WLInterfaceC(
      name: cstr("zwlr_layer_surface_v1"), version: 4, methodCount: 9,
      methods: messages([
        WLMessageC(name: cstr("set_size"), signature: cstr("uu"), types: null4),
        WLMessageC(name: cstr("set_anchor"), signature: cstr("u"), types: null4),
        WLMessageC(name: cstr("set_exclusive_zone"), signature: cstr("i"), types: null4),
        WLMessageC(name: cstr("set_margin"), signature: cstr("iiii"), types: null4),
        WLMessageC(name: cstr("set_keyboard_interactivity"), signature: cstr("u"), types: null4),
        WLMessageC(name: cstr("get_popup"), signature: cstr("o"), types: null4),
        WLMessageC(name: cstr("ack_configure"), signature: cstr("u"), types: null4),
        WLMessageC(name: cstr("destroy"), signature: cstr(""), types: null4),
        WLMessageC(name: cstr("set_layer"), signature: cstr("u"), types: null4),
      ]),
      eventCount: 2,
      events: messages([
        WLMessageC(name: cstr("configure"), signature: cstr("uuu"), types: null4),
        WLMessageC(name: cstr("closed"), signature: cstr(""), types: null4),
      ])
    )
  }

  func buildTable() -> (
    reg: UnsafePointer<WLInterfaceC>,
    comp: UnsafePointer<WLInterfaceC>,
    surf: UnsafePointer<WLInterfaceC>,
    region: UnsafePointer<WLInterfaceC>,
    shell: UnsafePointer<WLInterfaceC>,
    layerSurf: UnsafePointer<WLInterfaceC>
  ) {
    let regPtr = unsafe interface()
    let compPtr = unsafe interface()
    let surfPtr = unsafe interface()
    let regionPtr = unsafe interface()
    let shellPtr = unsafe interface()
    let layerSurfPtr = unsafe interface()
    let null4 = unsafe types([nil, nil, nil, nil])
    unsafe buildCoreInterfaces(
      regPtr: regPtr, compPtr: compPtr, surfPtr: surfPtr, regionPtr: regionPtr, null4: null4
    )
    unsafe buildLayerShellInterfaces(
      surfPtr: surfPtr, shellPtr: shellPtr, layerSurfPtr: layerSurfPtr, null4: null4
    )
    return unsafe (
      UnsafePointer(regPtr), UnsafePointer(compPtr), UnsafePointer(surfPtr),
      UnsafePointer(regionPtr), UnsafePointer(shellPtr), UnsafePointer(layerSurfPtr)
    )
  }
}

/// Process-lifetime immutable table of static `wl_interface` descriptors for `wl_registry`,
/// `wl_compositor`, `wl_surface`, `wl_region`, `zwlr_layer_shell_v1`, and `zwlr_layer_surface_v1`.
@safe
package final class WaylandProtocolTable: @unchecked Sendable {
  package static let shared = WaylandProtocolTable()

  package let wlRegistry: UnsafePointer<WLInterfaceC>
  package let wlCompositor: UnsafePointer<WLInterfaceC>
  package let wlSurface: UnsafePointer<WLInterfaceC>
  package let wlRegion: UnsafePointer<WLInterfaceC>
  package let wlrLayerShell: UnsafePointer<WLInterfaceC>
  package let wlrLayerSurface: UnsafePointer<WLInterfaceC>
  private let ownedBitPatterns: [UInt]

  private init() {
    let builder = WLArenaBuilder()
    let built = unsafe builder.buildTable()
    unsafe self.wlRegistry = built.reg
    unsafe self.wlCompositor = built.comp
    unsafe self.wlSurface = built.surf
    unsafe self.wlRegion = built.region
    unsafe self.wlrLayerShell = built.shell
    unsafe self.wlrLayerSurface = built.layerSurf
    self.ownedBitPatterns = builder.ownedBitPatterns
  }
}

/// `@safe` C-ABI proc table for live `libwayland-client.so.0` display and proxy marshalling.
@safe
internal struct WaylandClientProcs: @unchecked Sendable {
  typealias DisplayConnectFn = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
  typealias DisplayDisconnectFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias DisplayIntOpFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
  typealias ProxyDestroyFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias ProxyAddListenerFn =
    @convention(c) (
      UnsafeMutableRawPointer,
      UnsafeMutablePointer<UnsafeMutableRawPointer?>,
      UnsafeMutableRawPointer?
    ) -> Int32
  typealias ProxyMarshalArrayFlagsFn =
    @convention(c) (
      UnsafeMutableRawPointer,
      UInt32,
      UnsafeRawPointer?,
      UInt32,
      UInt32,
      UnsafeMutableRawPointer?
    ) -> UnsafeMutableRawPointer?

  let displayConnect: DisplayConnectFn
  let displayDisconnect: DisplayDisconnectFn
  let displayRoundtrip: DisplayIntOpFn?
  let displayDispatchPending: DisplayIntOpFn?
  let displayFlush: DisplayIntOpFn?
  let proxyDestroy: ProxyDestroyFn?
  let proxyAddListener: ProxyAddListenerFn?
  let proxyMarshalArrayFlags: ProxyMarshalArrayFlagsFn?
}

@safe
internal final class WaylandRegistryDiscoveryContext: @unchecked Sendable {
  let procs: WaylandClientProcs
  let table = WaylandProtocolTable.shared
  var compositorProxy: UnsafeMutableRawPointer?
  var compositorVersion: UInt32 = 0
  var layerShellProxy: UnsafeMutableRawPointer?
  var layerShellVersion: UInt32 = 0

  init(procs: WaylandClientProcs) {
    self.procs = procs
  }
}

#if os(Linux) && (canImport(Glibc) || canImport(Musl))
  internal typealias WLRegistryGlobalCB =
    @convention(c) (
      UnsafeMutableRawPointer?,
      UnsafeMutableRawPointer?,
      UInt32,
      UnsafePointer<CChar>?,
      UInt32
    ) -> Void
  internal typealias WLRegistryRemoveCB =
    @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UInt32) -> Void

  internal let serenaWaylandRegistryGlobal: WLRegistryGlobalCB = {
    userData, registry, name, interfacePtr, version in
    guard let userData = unsafe userData,
      let registry = unsafe registry,
      let interfacePtr = unsafe interfacePtr
    else {
      return
    }
    let ctx = unsafe Unmanaged<WaylandRegistryDiscoveryContext>.fromOpaque(userData)
      .takeUnretainedValue()
    guard let marshal = unsafe ctx.procs.proxyMarshalArrayFlags else { return }
    let ifaceName = unsafe String(cString: interfacePtr)
    if ifaceName == "wl_compositor" && (unsafe ctx.compositorProxy == nil) {
      let bindVersion = min(version, 4)
      var args: [WLArgument] = [
        .uint(name), unsafe .string(interfacePtr), .uint(bindVersion), .newID,
      ]
      let bound = args.withUnsafeMutableBufferPointer { buf in
        unsafe marshal(registry, 0, ctx.table.wlCompositor, bindVersion, 0, buf.baseAddress)
      }
      unsafe ctx.compositorProxy = unsafe bound
      ctx.compositorVersion = bindVersion
    } else if ifaceName == "zwlr_layer_shell_v1" && (unsafe ctx.layerShellProxy == nil) {
      let bindVersion = min(version, 4)
      var args: [WLArgument] = [
        .uint(name), unsafe .string(interfacePtr), .uint(bindVersion), .newID,
      ]
      let bound = args.withUnsafeMutableBufferPointer { buf in
        unsafe marshal(registry, 0, ctx.table.wlrLayerShell, bindVersion, 0, buf.baseAddress)
      }
      unsafe ctx.layerShellProxy = unsafe bound
      ctx.layerShellVersion = bindVersion
    }
  }

  internal let serenaWaylandRegistryRemove: WLRegistryRemoveCB = { _, _, _ in }
#endif
