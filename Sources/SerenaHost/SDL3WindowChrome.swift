internal import CSDL3
package import SerenaCore
package import SerenaLayout
import Synchronization

#if canImport(CSerenaMacScroll)
  internal import CSerenaMacScroll
#endif

/// `@safe` pure-Swift wrappers around the macOS `CSerenaMacScroll` NSWindow chrome helpers.
@safe
package enum SDL3MacWindowChrome {
  /// Configures the macOS `NSWindow` titlebar style while keeping traffic lights and drop shadow.
  package static func applyTitlebarStyle(
    _ style: TitlebarStyle,
    to nsWindow: NativeSurfaceHandle
  ) {
    #if os(macOS) && canImport(CSerenaMacScroll)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return
      }
      unsafe serena_mac_window_apply_titlebar_style(raw, style.rawValue)
    #else
      _ = style
      _ = nsWindow
    #endif
  }

  /// Reads real macOS titlebar and traffic-light safe-area insets in logical points, or `nil`
  /// when unavailable or `nsWindow` is null.
  package static func safeAreaInsets(for nsWindow: NativeSurfaceHandle) -> EdgeInsets? {
    #if os(macOS) && canImport(CSerenaMacScroll)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return nil
      }
      var top: Float = 0.0
      var leading: Float = 0.0
      var bottom: Float = 0.0
      var trailing: Float = 0.0
      let ok = unsafe serena_mac_window_get_safe_area_insets(
        raw, &top, &leading, &bottom, &trailing
      )
      guard ok != 0 else { return nil }
      return WindowConfig.sanitizeInsets(
        EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)
      )
    #else
      _ = nsWindow
      return nil
    #endif
  }

  /// Returns whether `nsWindow` is currently inside a macOS interactive live-resize loop.
  package static func isInLiveResize(nsWindow: NativeSurfaceHandle) -> Bool {
    #if os(macOS) && canImport(CSerenaMacScroll)
      guard !nsWindow.isNull,
        let raw = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_window_is_in_live_resize(raw) != 0
    #else
      _ = nsWindow
      return false
    #endif
  }

  #if os(macOS) && canImport(CSerenaMacScroll)
    /// Exercises the C bridge functions with a null pointer to verify defensive null handling.
    package static func verifyNullPointerSafety() -> Bool {
      serena_mac_window_apply_titlebar_style(nil, TitlebarStyle.unified.rawValue)
      var top: Float = -1.0
      var leading: Float = -1.0
      var bottom: Float = -1.0
      var trailing: Float = -1.0
      let safeOk = unsafe serena_mac_window_get_safe_area_insets(
        nil, &top, &leading, &bottom, &trailing
      )
      let live = serena_mac_window_is_in_live_resize(nil)
      return safeOk == 0 && live == 0
        && top == 0.0 && leading == 0.0 && bottom == 0.0 && trailing == 0.0
    }

    /// Exercises defensive rejection of non-`NSWindow` ObjC objects on the main thread.
    package static func verifyNonWindowSafety() -> Bool {
      serena_mac_window_verify_non_window_safety() != 0
    }

    /// Exercises main-thread guards with a non-null sentinel pointer from an off-main thread.
    package static func verifyOffMainThreadSafety() -> Bool {
      let sentinel = NativeSurfaceHandle(bitPattern: 0x1000)
      applyTitlebarStyle(.unified, to: sentinel)
      let insets = safeAreaInsets(for: sentinel)
      let live = isInLiveResize(nsWindow: sentinel)
      return insets == nil && !live
    }
  #endif
}

/// `@safe` thread-safe hit-test region store backing `SDL_SetWindowHitTest` window drag regions.
@safe
package final class SDL3DragRegionStore: Sendable {
  package static let hitTestNormal: Int32 = 0
  package static let hitTestDraggable: Int32 = 1

  private let regions: Mutex<[LayoutRect]>

  package init(_ initialRegions: [LayoutRect] = []) {
    self.regions = Mutex(Self.sanitize(initialRegions))
  }

  package var currentRegions: [LayoutRect] {
    regions.withLock { $0 }
  }

  package func setRegions(_ newRegions: [LayoutRect]) {
    let sanitized = Self.sanitize(newRegions)
    regions.withLock { $0 = sanitized }
  }

  package func clear() {
    regions.withLock { $0.removeAll(keepingCapacity: false) }
  }

  package func isDraggable(x: Float, y: Float) -> Bool {
    guard x.isFinite && y.isFinite else { return false }
    return regions.withLock { rects in
      for rect in rects {
        if x >= rect.x && x < (rect.x + rect.width)
          && y >= rect.y && y < (rect.y + rect.height)
        {
          return true
        }
      }
      return false
    }
  }

  package func hitTestResult(x: Int32, y: Int32) -> Int32 {
    isDraggable(x: Float(x), y: Float(y)) ? Self.hitTestDraggable : Self.hitTestNormal
  }

  internal static let sdlHitTestCallback: SerenaSDLHitTestCallback = { _, areaPtr, userData in
    guard let areaPtr = unsafe areaPtr, let userData = unsafe userData else {
      return SDL3DragRegionStore.hitTestNormal
    }
    let x = unsafe areaPtr[0]
    let y = unsafe areaPtr[1]
    let store = unsafe Unmanaged<SDL3DragRegionStore>.fromOpaque(userData).takeUnretainedValue()
    return store.hitTestResult(x: x, y: y)
  }

  private static func sanitize(_ raw: [LayoutRect]) -> [LayoutRect] {
    var result: [LayoutRect] = []
    result.reserveCapacity(raw.count)
    for rect in raw {
      guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
        rect.width > 0.0 && rect.height > 0.0
      else {
        continue
      }
      result.append(rect)
    }
    return result
  }
}

/// `@safe` lifetime fence owning the `Unmanaged`-retained `SDL3DragRegionStore` registered with
/// `SDL_SetWindowHitTest`, guaranteeing callback removal strictly before freeing or teardown.
@safe
internal final class SDL3HitTestRegistration: Sendable {
  private struct Storage: Sendable {
    var retainedUserDataBits: UInt = 0
  }

  internal let store = SDL3DragRegionStore()
  private let storage = Mutex(Storage())

  internal func updateRegions(
    _ regions: [LayoutRect],
    on window: SDLWindowHandle,
    driver: SDL3Driver
  ) {
    store.setRegions(regions)
    if store.currentRegions.isEmpty {
      uninstall(from: window, driver: driver)
      return
    }
    let alreadyInstalled = storage.withLock { $0.retainedUserDataBits != 0 }
    guard !alreadyInstalled else { return }
    let opaque = unsafe Unmanaged.passRetained(store).toOpaque()
    let registered = unsafe driver.setWindowHitTest(
      for: window,
      callback: SDL3DragRegionStore.sdlHitTestCallback,
      userData: opaque
    )
    if !registered {
      unsafe Unmanaged<SDL3DragRegionStore>.fromOpaque(opaque).release()
      return
    }
    let bits = UInt(bitPattern: opaque)
    let isDuplicate = storage.withLock { current -> Bool in
      if current.retainedUserDataBits != 0 {
        return true
      }
      current.retainedUserDataBits = bits
      return false
    }
    if isDuplicate {
      unsafe Unmanaged<SDL3DragRegionStore>.fromOpaque(opaque).release()
    }
  }

  /// Clears the SDL hit-test callback strictly before releasing the retained `SDL3DragRegionStore`.
  internal func uninstall(from window: SDLWindowHandle?, driver: SDL3Driver) {
    store.clear()
    let bits = storage.withLock { current -> UInt in
      let existing = current.retainedUserDataBits
      current.retainedUserDataBits = 0
      return existing
    }
    guard bits != 0, let ptr = unsafe UnsafeMutableRawPointer(bitPattern: bits) else { return }
    if let window {
      driver.clearWindowHitTest(for: window)
    }
    unsafe Unmanaged<SDL3DragRegionStore>.fromOpaque(ptr).release()
  }
}

/// `@safe` SDL3 event watch detecting interactive macOS live resize (`[NSWindow inLiveResize]`)
/// and emitting paired `.liveResizeChange(true)` / `.liveResizeChange(false)` host events.
@safe
package final class SDL3LiveResizeWatcher: Sendable {
  private struct Storage: Sendable {
    var retainedUserDataBits: UInt = 0
    var isLiveResizing: Bool = false
    var pendingEvents: [HostEvent] = []
    var isStopped: Bool = false
    var liveResizeHandler: (@Sendable (Bool, Float?, Float?) -> Void)?
  }

  private let windowID: UInt32
  private let queryIsInLiveResize: @Sendable () -> Bool
  private let wakeCallback: (@Sendable () -> Void)?
  private let storage = Mutex(Storage())

  package init(
    windowID: UInt32,
    queryIsInLiveResize: @escaping @Sendable () -> Bool,
    onWake: (@Sendable () -> Void)? = nil
  ) {
    self.windowID = windowID
    self.queryIsInLiveResize = queryIsInLiveResize
    self.wakeCallback = onWake
  }

  /// Registers or clears a synchronous callback fired directly from `SDL_AddEventWatch`
  /// during macOS modal live-resize tracking loops.
  package func setLiveResizeHandler(
    _ handler: (@Sendable (_ inLiveResize: Bool, _ width: Float?, _ height: Float?) -> Void)?
  ) {
    storage.withLock { current in
      current.liveResizeHandler = current.isStopped ? nil : handler
    }
  }

  /// Installs this watcher onto `driver` via `SDL_AddEventWatch`.
  internal func install(on driver: SDL3Driver) -> Bool {
    let opaque = unsafe Unmanaged.passRetained(self).toOpaque()
    let added = unsafe driver.addEventWatch(Self.eventWatchCallback, userData: opaque)
    if !added {
      unsafe Unmanaged<SDL3LiveResizeWatcher>.fromOpaque(opaque).release()
      return false
    }
    let bits = UInt(bitPattern: opaque)
    let isDuplicate = storage.withLock { current -> Bool in
      if current.isStopped || current.retainedUserDataBits != 0 {
        return true
      }
      current.retainedUserDataBits = bits
      return false
    }
    if isDuplicate {
      unsafe driver.removeEventWatch(Self.eventWatchCallback, userData: opaque)
      unsafe Unmanaged<SDL3LiveResizeWatcher>.fromOpaque(opaque).release()
      return false
    }
    return true
  }

  /// Records a live-resize transition and returns whether a new `.liveResizeChange` was queued.
  @discardableResult
  package func recordLiveResize(_ active: Bool) -> Bool {
    let changed = storage.withLock { current -> Bool in
      guard !current.isStopped, current.isLiveResizing != active else { return false }
      current.isLiveResizing = active
      current.pendingEvents.append(.liveResizeChange(active))
      return true
    }
    if changed {
      wakeCallback?()
    }
    return changed
  }

  /// Polls live-resize state once (catching modal-loop exit) and drains queued transitions.
  package func syncAndDrainEvents() -> [HostEvent] {
    _ = recordLiveResize(queryIsInLiveResize())
    return storage.withLock { current in
      guard !current.pendingEvents.isEmpty else { return [] }
      var drained: [HostEvent] = []
      swap(&drained, &current.pendingEvents)
      return drained
    }
  }

  /// Removes the SDL event watch strictly before releasing the retained callback context.
  internal func uninstall(from driver: SDL3Driver) {
    let bits = storage.withLock { current -> UInt in
      current.isStopped = true
      current.liveResizeHandler = nil
      current.pendingEvents.removeAll(keepingCapacity: false)
      let existing = current.retainedUserDataBits
      current.retainedUserDataBits = 0
      return existing
    }
    guard bits != 0, let ptr = unsafe UnsafeMutableRawPointer(bitPattern: bits) else { return }
    unsafe driver.removeEventWatch(Self.eventWatchCallback, userData: ptr)
    unsafe Unmanaged<SDL3LiveResizeWatcher>.fromOpaque(ptr).release()
  }

  /// Invokes the real `@convention(c)` event watch callback with a synthetic SDL window event.
  package static func invokeEventWatchForTesting(
    watcher: SDL3LiveResizeWatcher,
    eventType: UInt32 = UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED),
    windowID: UInt32,
    data1: Int32 = 0,
    data2: Int32 = 0
  ) {
    var raw = unsafe SerenaSDLEvent()
    unsafe raw.window = SerenaSDLWindowEvent(
      type: eventType,
      reserved: 0,
      timestamp: 0,
      windowID: windowID,
      data1: data1,
      data2: data2
    )
    withExtendedLifetime(watcher) {
      let opaque = unsafe Unmanaged.passUnretained(watcher).toOpaque()
      _ = unsafe eventWatchCallback(opaque, &raw)
    }
  }

  private func handleWatchedWindowEvent(
    windowID eventWindowID: UInt32,
    logicalWidth: Float?,
    logicalHeight: Float?
  ) {
    guard eventWindowID == windowID else { return }
    let active = queryIsInLiveResize()
    let (changed, handler): (Bool, (@Sendable (Bool, Float?, Float?) -> Void)?) =
      storage.withLock { current in
        guard !current.isStopped else { return (false, nil) }
        let transitioned = current.isLiveResizing != active
        if transitioned {
          current.isLiveResizing = active
          current.pendingEvents.append(.liveResizeChange(active))
        }
        let notify = active || transitioned
        return (transitioned, notify ? current.liveResizeHandler : nil)
      }
    handler?(active, logicalWidth, logicalHeight)
    if changed {
      wakeCallback?()
    }
  }

  private static let eventWatchCallback: SerenaSDLEventFilterCallback = { userData, eventPtr in
    guard let userData = unsafe userData, let eventPtr = unsafe eventPtr else { return true }
    let eventType = unsafe eventPtr.pointee.type
    let isResizeEvent =
      eventType == UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED)
      || eventType == UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED)
      || eventType == UInt32(SERENA_SDL_EVENT_WINDOW_METAL_VIEW_RESIZED)
      || eventType == UInt32(SERENA_SDL_EVENT_WINDOW_EXPOSED)
    guard isResizeEvent else { return true }
    let winEvent = unsafe eventPtr.pointee.window
    let logicalWidth: Float? =
      eventType == UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED)
      ? Float(max(winEvent.data1, 0)) : nil
    let logicalHeight: Float? =
      eventType == UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED)
      ? Float(max(winEvent.data2, 0)) : nil
    let watcher = unsafe Unmanaged<SDL3LiveResizeWatcher>.fromOpaque(userData)
      .takeUnretainedValue()
    watcher.handleWatchedWindowEvent(
      windowID: winEvent.windowID,
      logicalWidth: logicalWidth,
      logicalHeight: logicalHeight
    )
    return true
  }
}

// MARK: - Optional SDL3 Chrome, Constraints, Hit-Test, & Event Watch Wrappers

extension SDL3Driver {
  func setWindowMinimumSize(for window: SDLWindowHandle, width: Int32, height: Int32) {
    guard let fn = unsafe procs.setWindowMinimumSize else { return }
    withExtendedLifetime(box) {
      _ = unsafe fn(window.pointer, max(width, 0), max(height, 0))
    }
  }

  func setWindowMaximumSize(for window: SDLWindowHandle, width: Int32, height: Int32) {
    guard let fn = unsafe procs.setWindowMaximumSize else { return }
    withExtendedLifetime(box) {
      _ = unsafe fn(window.pointer, max(width, 0), max(height, 0))
    }
  }

  func setWindowResizable(for window: SDLWindowHandle, resizable: Bool) {
    guard let fn = unsafe procs.setWindowResizable else { return }
    withExtendedLifetime(box) {
      _ = unsafe fn(window.pointer, resizable)
    }
  }

  func windowSafeArea(for window: SDLWindowHandle) -> SerenaSDLRect? {
    guard let fn = unsafe procs.getWindowSafeArea else { return nil }
    return withExtendedLifetime(box) {
      var rect = SerenaSDLRect(x: 0, y: 0, w: 0, h: 0)
      guard unsafe fn(window.pointer, &rect) else { return nil }
      return rect
    }
  }

  func windowSafeAreaInsets(
    for window: SDLWindowHandle,
    logicalWidth: Float,
    logicalHeight: Float
  ) -> EdgeInsets? {
    guard logicalWidth.isFinite && logicalWidth > 0.0,
      logicalHeight.isFinite && logicalHeight > 0.0,
      let safe = windowSafeArea(for: window),
      safe.w > 0 && safe.h > 0
    else {
      return nil
    }
    let top = max(Float(safe.y), 0.0)
    let leading = max(Float(safe.x), 0.0)
    let bottom = max(logicalHeight - Float(safe.y + safe.h), 0.0)
    let trailing = max(logicalWidth - Float(safe.x + safe.w), 0.0)
    return WindowConfig.sanitizeInsets(
      EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)
    )
  }

  @unsafe
  func setWindowHitTest(
    for window: SDLWindowHandle,
    callback: SerenaSDLHitTestCallback?,
    userData: UnsafeMutableRawPointer?
  ) -> Bool {
    guard let fn = unsafe procs.setWindowHitTest else { return false }
    return withExtendedLifetime(box) {
      unsafe fn(window.pointer, callback, userData)
    }
  }

  func clearWindowHitTest(for window: SDLWindowHandle) {
    guard let fn = unsafe procs.setWindowHitTest else { return }
    withExtendedLifetime(box) {
      _ = unsafe fn(window.pointer, nil, nil)
    }
  }

  @unsafe
  func addEventWatch(
    _ callback: SerenaSDLEventFilterCallback,
    userData: UnsafeMutableRawPointer?
  ) -> Bool {
    guard let fn = unsafe procs.addEventWatch else { return false }
    return withExtendedLifetime(box) {
      unsafe fn(callback, userData)
    }
  }

  @unsafe
  func removeEventWatch(
    _ callback: SerenaSDLEventFilterCallback,
    userData: UnsafeMutableRawPointer?
  ) {
    guard let fn = unsafe procs.removeEventWatch else { return }
    withExtendedLifetime(box) {
      unsafe fn(callback, userData)
    }
  }

  func raiseWindow(_ window: SDLWindowHandle) {
    guard let fn = unsafe procs.raiseWindow else { return }
    withExtendedLifetime(box) {
      _ = unsafe fn(window.pointer)
    }
  }

  @discardableResult
  func setWindowSize(for window: SDLWindowHandle, width: Int32, height: Int32) -> Bool {
    guard let fn = unsafe procs.setWindowSize else { return false }
    return withExtendedLifetime(box) {
      unsafe fn(window.pointer, max(width, 1), max(height, 1))
    }
  }

  @discardableResult
  func setWindowPosition(for window: SDLWindowHandle, x: Int32, y: Int32) -> Bool {
    guard let fn = unsafe procs.setWindowPosition else { return false }
    return withExtendedLifetime(box) {
      unsafe fn(window.pointer, x, y)
    }
  }

  func windowPosition(for window: SDLWindowHandle) -> (x: Int32, y: Int32)? {
    guard let fn = unsafe procs.getWindowPosition else { return nil }
    return withExtendedLifetime(box) {
      var x: Int32 = 0
      var y: Int32 = 0
      guard unsafe fn(window.pointer, &x, &y) else { return nil }
      return (x, y)
    }
  }
}
