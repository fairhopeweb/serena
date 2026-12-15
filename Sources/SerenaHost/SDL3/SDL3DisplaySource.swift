internal import SerenaCore
package import SerenaHostSPI

extension SDL3Driver {
  internal var supportsHasEvents: Bool {
    procs.hasEvents != nil
  }

  /// Returns `true` when SDL's event queue contains any event outside `wakeEventType`,
  /// ensuring a bare zero-ticket wake sentinel is never counted as perpetual work.
  internal func hasNonWakeEvents() -> Bool {
    guard let hasEventsFn = procs.hasEvents else { return false }
    return withExtendedLifetime(box) {
      Self.hasNonWakeEvents(wakeEventType: wakeEventType, queryRange: hasEventsFn)
    }
  }

  internal static func hasNonWakeEvents(
    wakeEventType: UInt32,
    queryRange: (UInt32, UInt32) -> Bool
  ) -> Bool {
    if wakeEventType > 0 && queryRange(0, wakeEventType - 1) {
      return true
    }
    if wakeEventType < UInt32.max && queryRange(wakeEventType + 1, UInt32.max) {
      return true
    }
    return false
  }
}

extension SDL3WindowHost {
  /// Returns the borrowed OS display-source descriptor used by `SerenaMainLoop` to wake Thread 0
  /// without reading or closing the underlying descriptor.
  package func displaySourceDescriptor() throws(SDL3HostError) -> DisplaySourceDescriptor {
    guard let lease = beginEventPump() else {
      throw .alreadyClosed
    }
    defer { endEventPump() }
    #if os(Linux)
      if videoDriverName == "x11" {
        return try Self.resolveX11DisplaySource(driver: lease.driver, window: lease.window)
      }
      if videoDriverName == "wayland" {
        return try Self.resolveWaylandDisplaySource(driver: lease.driver, window: lease.window)
      }
    #endif
    return try Self.nonPOSIXDisplaySource(for: videoDriverName)
  }

  /// Only explicitly supported drivers may sleep without a display read source.
  internal static func nonPOSIXDisplaySource(
    for driver: String
  ) throws(SDL3HostError) -> DisplaySourceDescriptor {
    switch driver {
    case "dummy":
      return DisplaySourceDescriptor(backend: driver, source: .none)
    #if os(macOS)
      case "cocoa":
        return DisplaySourceDescriptor(backend: driver, source: .none)
    #elseif os(Windows)
      case "windows":
        return DisplaySourceDescriptor(backend: driver, source: .win32MessageQueue)
    #endif
    default:
      throw .unsupportedVideoDriver(driver)
    }
  }

  /// Whether this window host has non-sentinel backlog ready to drain (buffered synthetic/inbox
  /// events, native input overflow, queued non-wake SDL events, or already-buffered Xlib events).
  package var hasNonEmptyDisplayBacklog: Bool {
    if hasBufferedEvents { return true }
    guard let lease = beginEventPump() else { return false }
    defer { endEventPump() }
    return hasNonEmptyDisplayBacklog(lease: lease)
  }

  internal func hasNonEmptyDisplayBacklog(lease: ActiveLease) -> Bool {
    if hasBufferedEvents { return true }
    if lease.macScrollBridge?.orderedInput.hasPendingOverflow == true { return true }
    if lease.driver.hasNonWakeEvents() { return true }
    #if os(Linux)
      if videoDriverName == "x11",
        Self.hasQueuedX11Events(driver: lease.driver, window: lease.window)
      {
        return true
      }
    #endif
    return false
  }

  internal static func validatePosixDisplayDescriptor(
    backend: String,
    fd: Int32?,
    displayIdentity: UInt,
    symbolName: String
  ) throws(SDL3HostError) -> DisplaySourceDescriptor {
    guard displayIdentity != 0 else {
      throw .surfaceExtractionFailed("Missing \(backend) display identity")
    }
    guard let fd else {
      throw .surfaceExtractionFailed("Missing \(symbolName) symbol for \(backend) display")
    }
    guard fd >= 0 else {
      throw .surfaceExtractionFailed("\(symbolName) returned invalid file descriptor \(fd)")
    }
    return DisplaySourceDescriptor(
      backend: backend,
      source: .posixReadDescriptor(fd, displayIdentity: displayIdentity)
    )
  }

  #if os(Linux)
    private static func resolveX11DisplaySource(
      driver: SDL3Driver,
      window: SDLWindowHandle
    ) throws(SDL3HostError) -> DisplaySourceDescriptor {
      let props = driver.windowProperties(for: window)
      guard props != 0 else {
        throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for X11 window")
      }
      guard let display = driver.pointerProperty(props, name: "SDL.window.x11.display"),
        !display.isNull
      else {
        throw .surfaceExtractionFailed("Missing X11 display window property")
      }
      let fd = SDL3LinuxDisplaySymbols.x11ConnectionNumber(for: display)
      return try validatePosixDisplayDescriptor(
        backend: "x11",
        fd: fd,
        displayIdentity: display.bitPattern,
        symbolName: "XConnectionNumber"
      )
    }

    private static func resolveWaylandDisplaySource(
      driver: SDL3Driver,
      window: SDLWindowHandle
    ) throws(SDL3HostError) -> DisplaySourceDescriptor {
      let props = driver.windowProperties(for: window)
      guard props != 0 else {
        throw .surfaceExtractionFailed("SDL_GetWindowProperties returned 0 for Wayland window")
      }
      guard let display = driver.pointerProperty(props, name: "SDL.window.wayland.display"),
        !display.isNull
      else {
        throw .surfaceExtractionFailed("Missing Wayland display window property")
      }
      let fd = SDL3LinuxDisplaySymbols.waylandDisplayFD(for: display)
      return try validatePosixDisplayDescriptor(
        backend: "wayland",
        fd: fd,
        displayIdentity: display.bitPattern,
        symbolName: "wl_display_get_fd"
      )
    }

    private static func hasQueuedX11Events(
      driver: SDL3Driver,
      window: SDLWindowHandle
    ) -> Bool {
      let props = driver.windowProperties(for: window)
      guard props != 0 else { return false }
      guard let display = driver.pointerProperty(props, name: "SDL.window.x11.display"),
        !display.isNull
      else {
        return false
      }
      guard let queued = SDL3LinuxDisplaySymbols.x11QueuedAlready(for: display) else {
        return false
      }
      return queued > 0
    }
  #endif
}

#if os(Linux)
  /// `@safe` lazily resolved dynamic symbols for Linux Xlib and Wayland display descriptors.
  /// Opens each library with `closeOnDeinit: false` first so cached function pointers retain a
  /// real `dlopen` refcount independent of `SDL_Quit()`, and resolves via `static let` outside
  /// any mutex.
  @safe
  private enum SDL3LinuxDisplaySymbols {
    private typealias DisplayIntFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias XEventsQueuedFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32

    /// Xlib `QueuedAlready` (`0`): inspects only already-buffered events without socket reads.
    private static let xQueuedAlready: Int32 = 0

    @safe
    private struct X11Cache: Sendable {
      let library: DynamicLibrary?
      let connectionNumber: DisplayIntFn?
      let eventsQueued: XEventsQueuedFn?
    }

    @safe
    private struct WaylandCache: Sendable {
      let library: DynamicLibrary?
      let displayGetFD: DisplayIntFn?
    }

    private enum X11 {
      static let cache = SDL3LinuxDisplaySymbols.loadX11()
    }

    private enum Wayland {
      static let cache = SDL3LinuxDisplaySymbols.loadWayland()
    }

    static func x11ConnectionNumber(for display: NativeSurfaceHandle) -> Int32? {
      guard let ptr = unsafe display.rawPointer else { return nil }
      let x11 = X11.cache
      guard let fn = unsafe x11.connectionNumber else { return nil }
      return withExtendedLifetime(x11.library) {
        unsafe fn(ptr)
      }
    }

    static func x11QueuedAlready(for display: NativeSurfaceHandle) -> Int32? {
      guard let ptr = unsafe display.rawPointer else { return nil }
      let x11 = X11.cache
      guard let fn = unsafe x11.eventsQueued else { return nil }
      return withExtendedLifetime(x11.library) {
        unsafe fn(ptr, xQueuedAlready)
      }
    }

    static func waylandDisplayFD(for display: NativeSurfaceHandle) -> Int32? {
      guard let ptr = unsafe display.rawPointer else { return nil }
      let wayland = Wayland.cache
      guard let fn = unsafe wayland.displayGetFD else { return nil }
      return withExtendedLifetime(wayland.library) {
        unsafe fn(ptr)
      }
    }

    @unsafe
    private static func resolveProcessSymbol<T>(_ name: String, as type: T.Type) -> T? {
      #if canImport(Glibc)
        return unsafe DynamicLibrary.unsafeProcessSymbol(named: name, as: type)
      #else
        _ = name
        _ = type
        return nil
      #endif
    }

    private static func loadX11() -> X11Cache {
      let lib = DynamicLibrary.openFirst(
        in: ["libX11.so.6", "libX11.so"],
        closeOnDeinit: false
      )
      let conn: DisplayIntFn? =
        unsafe lib?.unsafeSymbol(named: "XConnectionNumber", as: DisplayIntFn.self)
        ?? resolveProcessSymbol("XConnectionNumber", as: DisplayIntFn.self)
      let queued: XEventsQueuedFn? =
        unsafe lib?.unsafeSymbol(named: "XEventsQueued", as: XEventsQueuedFn.self)
        ?? resolveProcessSymbol("XEventsQueued", as: XEventsQueuedFn.self)
      return unsafe X11Cache(library: lib, connectionNumber: conn, eventsQueued: queued)
    }

    private static func loadWayland() -> WaylandCache {
      let lib = DynamicLibrary.openFirst(
        in: ["libwayland-client.so.0", "libwayland-client.so"],
        closeOnDeinit: false
      )
      let fdFn: DisplayIntFn? =
        unsafe lib?.unsafeSymbol(named: "wl_display_get_fd", as: DisplayIntFn.self)
        ?? resolveProcessSymbol("wl_display_get_fd", as: DisplayIntFn.self)
      return unsafe WaylandCache(library: lib, displayGetFD: fdFn)
    }
  }
#endif
