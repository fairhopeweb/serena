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

/// `@safe` C-ABI proc table for live `libwayland-client.so.0` display connection management.
@safe
private struct WaylandClientProcs: @unchecked Sendable {
  typealias DisplayConnectFn = @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
  typealias DisplayDisconnectFn = @convention(c) (UnsafeMutableRawPointer) -> Void
  typealias DisplayIntOpFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

  let displayConnect: DisplayConnectFn
  let displayDisconnect: DisplayDisconnectFn
  let displayDispatchPending: DisplayIntOpFn?
}

/// `@safe` live `wl_display` connection ensuring `wl_display_disconnect` always executes strictly
/// before `dlclose` (`WaylandLibraryBox` teardown), and honestly reporting `.protocolNotBound`
/// when `wl_compositor` and `zwlr_layer_shell_v1` protocol objects are not bound.
@safe
internal final class WaylandLiveConnection: Sendable {
  internal static let unboundProtocolReason =
    "wl_compositor and zwlr_layer_shell_v1 globals are not bound for live surface presentation"

  @safe
  private struct ConnectionState: @unchecked Sendable {
    var libraryBox: WaylandLibraryBox?
    var procs: WaylandClientProcs?
    var display: UnsafeMutableRawPointer?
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

  @unsafe
  private init(
    libraryBox: WaylandLibraryBox,
    procs: WaylandClientProcs,
    display: UnsafeMutableRawPointer
  ) {
    self.state = Mutex(
      unsafe ConnectionState(libraryBox: libraryBox, procs: procs, display: display)
    )
  }

  deinit {
    disconnect()
  }

  static func connect(
    probeResult: WaylandProbeResult
  ) throws(WaylandLayerShellError) -> WaylandLiveConnection {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      guard let libraryPath = probeResult.waylandClientPath, !libraryPath.isEmpty else {
        throw .waylandUnavailable
      }
      guard !libraryPath.utf8.contains(0) else {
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
        displayDispatchPending: box.resolve("wl_display_dispatch_pending")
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
      return unsafe WaylandLiveConnection(libraryBox: box, procs: procs, display: display)
    #else
      throw .waylandUnavailable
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
      current.hasBoundCompositor = false
      current.hasBoundLayerShell = false
      return snapshot
    }
    if let box = taken.libraryBox, let procs = taken.procs, let display = unsafe taken.display {
      withExtendedLifetime(box) {
        unsafe procs.displayDisconnect(display)
      }
    }
    // `taken.libraryBox` drops here strictly AFTER `wl_display_disconnect` returns.
  }
}
