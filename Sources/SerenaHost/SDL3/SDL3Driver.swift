internal import CSDL3
internal import SerenaCore
internal import SerenaHostSPI
import Synchronization

/// Process-global ref-counted SDL3 video subsystem session guarded by `Synchronization.Mutex`.
///
/// Ensures multiple sequential or overlapping `SDL3WindowHost` instances share one initialized
/// SDL3 video session, and guarantees `SDL_Quit()` runs strictly BEFORE `dlclose` (`libraryBox`
/// deallocation) once the final active lease releases.
@safe
private final class SDL3SessionRegistry: Sendable {
  private struct State: Sendable {
    var activeCount: Int = 0
    var libraryBox: SDL3LibraryBox?
    var procs: SDL3NativeProcs?
    var videoDriverName: String = ""
    var wakeEventType: UInt32 = 0
  }

  static let shared = SDL3SessionRegistry()

  private let state = Mutex(State())

  private init() {}

  func acquire(
    searchPaths: [String],
    videoDriverOverride: String?
  ) throws(SDL3HostError) -> SDL3SessionSnapshot {
    try state.withLock { current throws(SDL3HostError) in
      if current.activeCount > 0, let box = current.libraryBox, let procs = current.procs {
        if let requested = videoDriverOverride, !requested.isEmpty,
          requested != current.videoDriverName
        {
          throw .initializationFailed(
            "SDL3 video subsystem already active with driver '\(current.videoDriverName)', "
              + "cannot switch to '\(requested)' while another window is open"
          )
        }
        current.activeCount += 1
        return SDL3SessionSnapshot(
          box: box,
          procs: procs,
          videoDriverName: current.videoDriverName,
          wakeEventType: current.wakeEventType
        )
      }

      let (box, procs) = try SDL3LibraryDiscovery.openFirstAvailable(searchPaths: searchPaths)
      let initialized: Result<SDL3SessionSnapshot, SDL3HostError> = withExtendedLifetime(box) {
        if let override = videoDriverOverride, !override.isEmpty {
          _ = Self.setHint("SDL_VIDEO_DRIVER", value: override, procs: procs)
        }
        #if os(macOS)
          _ = Self.setHint("SDL_MAC_SCROLL_MOMENTUM", value: "1", procs: procs)
        #endif
        // Window lifetime belongs to the session. Only an explicit application quit
        // should produce the global SDL event.
        _ = Self.setHint(
          "SDL_QUIT_ON_LAST_WINDOW_CLOSE", value: "0",
          priority: UInt32(SERENA_SDL_HINT_OVERRIDE), procs: procs)
        // Keep the actual layout symbol in keyboard events. SDL would otherwise rewrite
        // French number rows and non-Latin letters before shortcut matching.
        _ = Self.setHint(
          "SDL_KEYCODE_OPTIONS", value: "none", priority: UInt32(SERENA_SDL_HINT_OVERRIDE),
          procs: procs
        )
        #if os(Linux)
          if videoDriverOverride?.isEmpty != false || videoDriverOverride == "wayland" {
            Self.shareWaylandConnection(procs)
          }
        #endif
        guard procs.`init`(UInt32(SERENA_SDL_INIT_VIDEO)) else {
          let detail = Self.readError(procs: procs)
          procs.quit()
          return .failure(.initializationFailed(detail))
        }
        let wakeType = procs.registerEvents(1)
        if wakeType == UInt32.max || wakeType < UInt32(SERENA_SDL_EVENT_USER) {
          procs.quit()
          return .failure(.initializationFailed("SDL_RegisterEvents(1) failed"))
        }
        let driverName = Self.readCurrentVideoDriver(procs: procs)
        return .success(
          SDL3SessionSnapshot(
            box: box,
            procs: procs,
            videoDriverName: driverName,
            wakeEventType: wakeType
          )
        )
      }

      switch initialized {
      case .success(let snapshot):
        current.activeCount = 1
        current.libraryBox = snapshot.box
        current.procs = snapshot.procs
        current.videoDriverName = snapshot.videoDriverName
        current.wakeEventType = snapshot.wakeEventType
        return snapshot
      case .failure(let error):
        throw error
      }
    }
  }

  func release() {
    var boxToClose: SDL3LibraryBox?
    state.withLock { current in
      guard current.activeCount > 0 else { return }
      current.activeCount -= 1
      if current.activeCount == 0 {
        if let box = current.libraryBox, let procs = current.procs {
          withExtendedLifetime(box) {
            procs.quit()
          }
          boxToClose = box
        }
        current.libraryBox = nil
        current.procs = nil
        current.videoDriverName = ""
        current.wakeEventType = 0
      }
    }
    // `boxToClose` drops here outside the lock, invoking `dlclose` strictly AFTER `SDL_Quit()`.
    boxToClose = nil
    _ = boxToClose
  }

  /// A Wayland subsurface and its parent must belong to the same display connection.
  /// The optional native provider owns this connection for the life of the process.
  private static func shareWaylandConnection(_ procs: SDL3NativeProcs) {
    let display = NativeEventLoopIntegration.shared.waylandDisplay()
    guard let pointer = unsafe UnsafeMutableRawPointer(bitPattern: display) else { return }
    let properties = procs.getGlobalProperties()
    guard properties != 0 else { return }
    "SDL.video.wayland.wl_display".withCString { key in
      guard unsafe procs.getPointerProperty(properties, key, nil) == nil else { return }
      _ = unsafe procs.setPointerProperty(properties, key, pointer)
    }
  }

  private static func setHint(
    _ name: String, value: String, priority: UInt32 = UInt32(SERENA_SDL_HINT_NORMAL),
    procs: SDL3NativeProcs
  ) -> Bool {
    value.withCString { cValue in
      name.withCString { cName in
        unsafe procs.setHintWithPriority(cName, cValue, priority)
      }
    }
  }

  private static func readError(procs: SDL3NativeProcs) -> String {
    guard let raw = unsafe procs.getError() else { return "unknown SDL3 error" }
    let text = unsafe String(cString: raw)
    return text.isEmpty ? "unknown SDL3 error" : text
  }

  private static func readCurrentVideoDriver(procs: SDL3NativeProcs) -> String {
    guard let raw = unsafe procs.getCurrentVideoDriver() else { return "unknown" }
    let text = unsafe String(cString: raw)
    return text.isEmpty ? "unknown" : text
  }
}

@safe
private struct SDL3SessionSnapshot: Sendable {
  let box: SDL3LibraryBox
  let procs: SDL3NativeProcs
  let videoDriverName: String
  let wakeEventType: UInt32
}

/// `@safe` owned lease on an initialized SDL3 video session.
///
/// Wraps every C FFI invocation in `withExtendedLifetime(box)` and guarantees `SDL_Quit()` +
/// `dlclose` only execute after this lease (and all peer leases) have been released.
@safe
internal final class SDL3Driver: Sendable {
  let libraryPath: String
  let videoDriverName: String
  let wakeEventType: UInt32

  internal let box: SDL3LibraryBox
  internal let procs: SDL3NativeProcs
  private let isReleased = Mutex(false)

  private init(snapshot: SDL3SessionSnapshot) {
    self.libraryPath = snapshot.box.path
    self.videoDriverName = snapshot.videoDriverName
    self.wakeEventType = snapshot.wakeEventType
    self.box = snapshot.box
    self.procs = snapshot.procs
  }

  static func acquire(
    searchPaths: [String] = [],
    videoDriverOverride: String? = nil
  ) throws(SDL3HostError) -> SDL3Driver {
    let snapshot = try SDL3SessionRegistry.shared.acquire(
      searchPaths: searchPaths,
      videoDriverOverride: videoDriverOverride
    )
    return SDL3Driver(snapshot: snapshot)
  }

  func release() {
    let shouldRelease = isReleased.withLock { flag -> Bool in
      if flag { return false }
      flag = true
      return true
    }
    if shouldRelease {
      SDL3SessionRegistry.shared.release()
    }
  }

  deinit {
    release()
  }

  var sdlVersion: SDL3Version {
    withExtendedLifetime(box) {
      SDL3Version(packed: procs.getVersion())
    }
  }

  func lastError() -> String {
    withExtendedLifetime(box) {
      guard let raw = unsafe procs.getError() else { return "unknown SDL3 error" }
      let text = unsafe String(cString: raw)
      return text.isEmpty ? "unknown SDL3 error" : text
    }
  }

  // MARK: - Window Lifecycle & Properties

  func createWindow(
    title: String,
    width: Int32,
    height: Int32,
    flags: UInt64
  ) throws(SDL3HostError) -> SDLWindowHandle {
    let created: SDLWindowHandle? = withExtendedLifetime(box) {
      title.withCString { cTitle in
        guard let raw = unsafe procs.createWindow(cTitle, width, height, flags) else {
          return nil
        }
        return unsafe SDLWindowHandle(raw)
      }
    }
    guard let created else {
      throw .windowCreationFailed(lastError())
    }
    return created
  }

  func destroyWindow(_ window: SDLWindowHandle) {
    withExtendedLifetime(box) {
      unsafe procs.destroyWindow(window.pointer)
    }
  }

  func windowID(for window: SDLWindowHandle) -> UInt32 {
    withExtendedLifetime(box) {
      unsafe procs.getWindowID(window.pointer)
    }
  }

  func windowSize(for window: SDLWindowHandle) -> (width: Int32, height: Int32)? {
    withExtendedLifetime(box) {
      var w: Int32 = 0
      var h: Int32 = 0
      guard unsafe procs.getWindowSize(window.pointer, &w, &h) else { return nil }
      return (w, h)
    }
  }

  func windowSizeInPixels(for window: SDLWindowHandle) -> (width: Int32, height: Int32)? {
    withExtendedLifetime(box) {
      var w: Int32 = 0
      var h: Int32 = 0
      guard unsafe procs.getWindowSizeInPixels(window.pointer, &w, &h) else { return nil }
      return (w, h)
    }
  }

  func windowDisplayScale(for window: SDLWindowHandle) -> Float {
    withExtendedLifetime(box) {
      unsafe procs.getWindowDisplayScale(window.pointer)
    }
  }

  func setWindowTitle(_ title: String, for window: SDLWindowHandle) {
    withExtendedLifetime(box) {
      _ = title.withCString { cTitle in
        unsafe procs.setWindowTitle(window.pointer, cTitle)
      }
    }
  }

  func showWindow(_ window: SDLWindowHandle) {
    withExtendedLifetime(box) {
      _ = unsafe procs.showWindow(window.pointer)
    }
  }

  func hideWindow(_ window: SDLWindowHandle) {
    withExtendedLifetime(box) {
      _ = unsafe procs.hideWindow(window.pointer)
    }
  }

  func windowFlags(for window: SDLWindowHandle) -> UInt64 {
    withExtendedLifetime(box) {
      unsafe procs.getWindowFlags(window.pointer)
    }
  }

  /// `SDL_WINDOW_FULLSCREEN` flag bit (`0x1` in SDL 3.0+).
  static let sdlWindowFullscreenFlag: UInt64 = 0x0000_0000_0000_0001

  @discardableResult
  func setWindowFullscreen(_ fullscreen: Bool, for window: SDLWindowHandle) -> Bool {
    guard let fn = unsafe procs.setWindowFullscreen else { return false }
    return withExtendedLifetime(box) {
      unsafe fn(window.pointer, fullscreen)
    }
  }

  func isWindowFullscreen(for window: SDLWindowHandle) -> Bool {
    (windowFlags(for: window) & Self.sdlWindowFullscreenFlag) != 0
  }

  func windowProperties(for window: SDLWindowHandle) -> UInt32 {
    withExtendedLifetime(box) {
      unsafe procs.getWindowProperties(window.pointer)
    }
  }

  func pointerProperty(_ props: UInt32, name: String) -> NativeSurfaceHandle? {
    withExtendedLifetime(box) {
      name.withCString { cName in
        guard let raw = unsafe procs.getPointerProperty(props, cName, nil) else {
          return nil
        }
        return unsafe NativeSurfaceHandle(raw)
      }
    }
  }

  func numberProperty(_ props: UInt32, name: String, defaultValue: Int64 = 0) -> Int64 {
    withExtendedLifetime(box) {
      name.withCString { cName in
        unsafe procs.getNumberProperty(props, cName, defaultValue)
      }
    }
  }

  func systemTheme() -> Int32 {
    withExtendedLifetime(box) {
      procs.getSystemTheme()
    }
  }
}

extension SDL3Driver {
  // MARK: - Events & Wakeup

  func pollEvent() -> SDL3DecodedEvent? {
    withExtendedLifetime(box) {
      var raw = unsafe SerenaSDLEvent()
      guard unsafe procs.pollEvent(&raw) else { return nil }
      return unsafe SDL3EventCodec.decode(raw)
    }
  }

  func waitEventTimeout(_ timeoutMilliseconds: Int32) -> SDL3DecodedEvent? {
    withExtendedLifetime(box) {
      var raw = unsafe SerenaSDLEvent()
      guard unsafe procs.waitEventTimeout(&raw, timeoutMilliseconds) else { return nil }
      return unsafe SDL3EventCodec.decode(raw)
    }
  }

  @discardableResult
  func pushWakeEvent(windowID: UInt32, code: Int32 = 0) -> Bool {
    withExtendedLifetime(box) {
      var raw = unsafe SerenaSDLEvent()
      unsafe raw.user = unsafe SerenaSDLUserEvent(
        type: wakeEventType,
        reserved: 0,
        timestamp: 0,
        windowID: windowID,
        code: code,
        data1: nil,
        data2: nil
      )
      return unsafe procs.pushEvent(&raw)
    }
  }

  /// Pushes a pointer-free scalar `SDL3DecodedEvent` onto the live SDL3 event queue via
  /// `SDL_PushEvent`. Returns `false` for pointer-bearing events or if SDL rejects the push.
  @discardableResult
  func pushDecodedEvent(_ event: SDL3DecodedEvent) -> Bool {
    withExtendedLifetime(box) {
      guard var raw = unsafe SDL3EventCodec.encodeScalarEvent(event) else { return false }
      return unsafe procs.pushEvent(&raw)
    }
  }

  // MARK: - Text Input / IME

  func startTextInput(for window: SDLWindowHandle) {
    withExtendedLifetime(box) {
      _ = unsafe procs.startTextInput(window.pointer)
    }
  }

  /// Use SDL's event clock to fence packets already queued at cancellation, including any
  /// synchronous callbacks the input method generated while dismissing its marked text.
  func stopTextInput(for window: SDLWindowHandle) -> UInt64 {
    withExtendedLifetime(box) {
      _ = unsafe procs.clearComposition(window.pointer)
      _ = unsafe procs.stopTextInput(window.pointer)
      return procs.getTicksNS()
    }
  }

  func setTextInputArea(for window: SDLWindowHandle, rect: SerenaSDLRect, cursor: Int32) {
    withExtendedLifetime(box) {
      var localRect = rect
      _ = unsafe procs.setTextInputArea(window.pointer, &localRect, cursor)
    }
  }

  // MARK: - OS Clipboard

  func getClipboardText() -> String? {
    withExtendedLifetime(box) {
      guard let raw = unsafe procs.getClipboardText() else { return nil }
      defer { unsafe procs.free(raw) }
      let value = unsafe String(cString: raw)
      return value.isEmpty ? nil : value
    }
  }

  @discardableResult
  func setClipboardText(_ text: String) -> Bool {
    withExtendedLifetime(box) {
      text.withCString { cText in
        unsafe procs.setClipboardText(cText)
      }
    }
  }

  // MARK: - System Cursors

  func createSystemCursor(_ style: CursorStyle) -> SDLCursorHandle? {
    let cursorID = Self.sdlCursorID(for: style)
    return withExtendedLifetime(box) {
      guard let raw = unsafe procs.createSystemCursor(cursorID) else { return nil }
      return unsafe SDLCursorHandle(raw)
    }
  }

  func setCursor(_ cursor: SDLCursorHandle) {
    withExtendedLifetime(box) {
      _ = unsafe procs.setCursor(cursor.pointer)
    }
  }

  func destroyCursor(_ cursor: SDLCursorHandle) {
    withExtendedLifetime(box) {
      unsafe procs.destroyCursor(cursor.pointer)
    }
  }

  package static func sdlCursorID(for style: CursorStyle) -> Int32 {
    switch style {
    case .default:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_DEFAULT)
    case .text:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_TEXT)
    case .wait:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_WAIT)
    case .crosshair:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_CROSSHAIR)
    case .nwseResize:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_NWSE_RESIZE)
    case .neswResize:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_NESW_RESIZE)
    case .ewResize, .colResize:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_EW_RESIZE)
    case .nsResize, .rowResize:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_NS_RESIZE)
    case .move, .grabbing:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_MOVE)
    case .notAllowed:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_NOT_ALLOWED)
    case .pointer, .grab:
      return Int32(SERENA_SDL_SYSTEM_CURSOR_POINTER)
    }
  }

  // MARK: - Metal View / Layer Extraction (macOS Cocoa)

  func metalCreateView(for window: SDLWindowHandle) throws(SDL3HostError) -> SDLMetalViewHandle {
    guard let createFn = unsafe procs.metalCreateView else {
      throw .missingSymbol("SDL_Metal_CreateView")
    }
    let view: SDLMetalViewHandle? = withExtendedLifetime(box) {
      guard let raw = unsafe createFn(window.pointer) else { return nil }
      return unsafe SDLMetalViewHandle(raw)
    }
    guard let view else {
      throw .surfaceExtractionFailed("SDL_Metal_CreateView failed: \(lastError())")
    }
    return view
  }

  func metalGetLayer(for view: SDLMetalViewHandle) throws(SDL3HostError) -> NativeSurfaceHandle {
    guard let getLayerFn = unsafe procs.metalGetLayer else {
      throw .missingSymbol("SDL_Metal_GetLayer")
    }
    let layer: NativeSurfaceHandle? = withExtendedLifetime(box) {
      guard let raw = unsafe getLayerFn(view.pointer) else { return nil }
      return unsafe NativeSurfaceHandle(raw)
    }
    guard let layer, !layer.isNull else {
      throw .surfaceExtractionFailed("SDL_Metal_GetLayer returned null: \(lastError())")
    }
    return layer
  }

  func metalDestroyView(_ view: SDLMetalViewHandle) {
    guard let destroyFn = unsafe procs.metalDestroyView else { return }
    withExtendedLifetime(box) {
      unsafe destroyFn(view.pointer)
    }
  }
}
