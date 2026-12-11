internal import SerenaCore
package import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// `@safe` zero-CPU OS blocking wake gate used by `DesktopWindowLoop` when running in windowless
/// daemon mode (`slots.isEmpty`), woken immediately by tray clicks, global shortcuts, panel
/// toggles, or explicit shutdown requests.
@safe
internal final class DaemonWakeGate: WindowWakeHandle, @unchecked Sendable {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private let mutexPtr: UnsafeMutablePointer<pthread_mutex_t>
    private let condPtr: UnsafeMutablePointer<pthread_cond_t>
    private let signalled = Mutex(false)

    init() {
      let m = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
      let c = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
      unsafe m.initialize(to: pthread_mutex_t())
      unsafe c.initialize(to: pthread_cond_t())
      _ = unsafe pthread_mutex_init(m, nil)
      _ = unsafe pthread_cond_init(c, nil)
      unsafe self.mutexPtr = m
      unsafe self.condPtr = c
    }

    deinit {
      _ = unsafe pthread_cond_destroy(condPtr)
      _ = unsafe pthread_mutex_destroy(mutexPtr)
      unsafe condPtr.deallocate()
      unsafe mutexPtr.deallocate()
    }

    func wake() {
      _ = unsafe pthread_mutex_lock(mutexPtr)
      signalled.withLock { $0 = true }
      _ = unsafe pthread_cond_broadcast(condPtr)
      _ = unsafe pthread_mutex_unlock(mutexPtr)
    }

    func wait(timeoutMilliseconds: Int32) {
      _ = unsafe pthread_mutex_lock(mutexPtr)
      defer { _ = unsafe pthread_mutex_unlock(mutexPtr) }
      if signalled.withLock({ current -> Bool in
        if current {
          current = false
          return true
        }
        return false
      }) {
        return
      }
      if timeoutMilliseconds == 0 {
        return
      }
      if timeoutMilliseconds < 0 {
        while !signalled.withLock({ $0 }) {
          _ = unsafe pthread_cond_wait(condPtr, mutexPtr)
        }
        signalled.withLock { $0 = false }
        return
      }
      var ts = timespec()
      _ = unsafe clock_gettime(CLOCK_REALTIME, &ts)
      let addNs = Int64(timeoutMilliseconds) * 1_000_000
      let totalNs = Int64(ts.tv_nsec) + addNs
      ts.tv_sec += Int(totalNs / 1_000_000_000)
      ts.tv_nsec = Int(totalNs % 1_000_000_000)
      while !signalled.withLock({ $0 }) {
        let rc = unsafe pthread_cond_timedwait(condPtr, mutexPtr, &ts)
        if rc != 0 && rc != EINTR {
          break
        }
      }
      signalled.withLock { $0 = false }
    }
  #elseif os(Windows)
    private let eventHandle: HANDLE?

    init() {
      unsafe self.eventHandle = CreateEventW(nil, false, false, nil)
    }

    deinit {
      if let handle = unsafe eventHandle {
        _ = unsafe CloseHandle(handle)
      }
    }

    func wake() {
      if let handle = unsafe eventHandle {
        _ = unsafe SetEvent(handle)
      }
    }

    func wait(timeoutMilliseconds: Int32) {
      guard let handle = unsafe eventHandle else { return }
      let ms: DWORD = timeoutMilliseconds < 0 ? INFINITE : DWORD(timeoutMilliseconds)
      _ = unsafe WaitForSingleObject(handle, ms)
    }
  #else
    private let signalled = Mutex(false)
    init() {}
    func wake() { signalled.withLock { $0 = true } }
    func wait(timeoutMilliseconds _: Int32) { signalled.withLock { $0 = false } }
  #endif
}

/// Thread-safe FIFO queue bridging `PanelController` / `TogglePanelAction` calls to OS Thread 0.
internal final class DesktopPanelQueue: Sendable {
  private struct Storage: Sendable {
    var pending: [PanelControlRequest] = []
    var visibilityByID: [String: Bool] = [:]
    var isClosed: Bool = false
  }

  private let storage = Mutex(Storage())
  private let wakeHandle: any WindowWakeHandle

  init(wakeHandle: any WindowWakeHandle) {
    self.wakeHandle = wakeHandle
  }

  var hasPending: Bool {
    storage.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  func setVisibility(_ visible: Bool, for id: String) {
    storage.withLock { $0.visibilityByID[id] = visible }
  }

  func isVisible(id: String) -> Bool {
    storage.withLock { $0.visibilityByID[id] ?? false }
  }

  func enqueue(_ request: PanelControlRequest) {
    let shouldWake = storage.withLock { current -> Bool in
      guard !current.isClosed else { return false }
      current.pending.append(request)
      return true
    }
    if shouldWake {
      wakeHandle.wake()
    }
  }

  func drain() -> [PanelControlRequest] {
    storage.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [PanelControlRequest] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  func close() {
    storage.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
    }
  }
}

/// Wake handle signaling macOS's main `CFRunLoop` from any thread when running a windowless
/// Cocoa daemon with 0 open windows.
internal struct MacCocoaDaemonWakeHandle: WindowWakeHandle, Sendable {
  func wake() {
    DesktopAppRunLoop.wakeAppRunLoop()
  }
}

/// Session-scoped daemon, system-tray, global-shortcut, panel-controller, and 120 Hz DisplayLink
/// services attached to `DesktopWindowLoop.SessionState`.
internal final class DesktopDaemonRuntime: Sendable {
  let isDaemonMode: Bool
  let useMacCocoaRunLoop: Bool
  let menuBarExtras: [MenuBarExtraDescriptor]
  let daemonWakeGate = DaemonWakeGate()
  let trayCenter: SystemTrayCenter
  let shortcutCenter: GlobalShortcutCenter
  let panelQueue: DesktopPanelQueue
  let panelController: PanelController
  let togglePanelAction: TogglePanelAction
  let displayLinkPacer: DisplayLinkPacer
  let shellServices: DesktopShellServicesRuntime
  private let accessoryApplied = Mutex(false)

  var idleDaemonWakeHandle: any WindowWakeHandle {
    useMacCocoaRunLoop ? MacCocoaDaemonWakeHandle() : daemonWakeGate
  }

  init(
    catalog: SceneCatalog,
    activeWakeProxy: ActiveWakeProxy,
    options: DesktopLaunchOptions,
    hasCustomWindowFactory: Bool = false,
    existingShellServices: DesktopShellServicesRuntime? = nil
  ) {
    self.isDaemonMode = catalog.runsAsDaemon
    let useLiveOS =
      options.videoDriverOverride == nil && !hasCustomWindowFactory
      && options.trayDriverFactory == nil && options.shortcutDriverFactory == nil
    #if os(macOS)
      self.useMacCocoaRunLoop = catalog.runsAsDaemon && useLiveOS
    #else
      self.useMacCocoaRunLoop = false
    #endif
    self.menuBarExtras = catalog.menuBarExtras
    self.shellServices =
      existingShellServices
      ?? DesktopShellServicesRuntime(
        commandMenus: catalog.commandMenus,
        useLiveOSDrivers: useLiveOS,
        explicitMetadata: options.appMetadata ?? catalog.appMetadata,
        explicitStorageProvider: options.appStorageProvider
      )
    let trayDriver = options.trayDriverFactory?() ?? SystemTrayDriverFactory.makeDefault()
    let shortcutDriver =
      options.shortcutDriverFactory?() ?? GlobalShortcutDriverFactory.makeDefault()
    self.trayCenter = SystemTrayCenter(driver: trayDriver)
    self.shortcutCenter = GlobalShortcutCenter(driver: shortcutDriver)
    self.shortcutCenter.enableThread0Marshalling(true)
    let pQueue = DesktopPanelQueue(wakeHandle: activeWakeProxy)
    self.panelQueue = pQueue
    self.panelController = PanelController(
      dispatch: { pQueue.enqueue($0) },
      queryVisible: { pQueue.isVisible(id: $0) }
    )
    self.togglePanelAction = TogglePanelAction { id in
      pQueue.enqueue(.toggle(id: id))
    }
    self.displayLinkPacer =
      options.displayLinkPacer
      ?? DisplayLinkPacer(useNativeDisplayLink: options.videoDriverOverride == nil)
    shortcutCenter.setWakeHandler { activeWakeProxy.wake() }
    options.onShortcutCenterReady?(shortcutCenter)
  }

  func waitDaemonIdle(timeoutMilliseconds: Int32) {
    if useMacCocoaRunLoop {
      _ = DesktopAppRunLoop.waitAppEvents(timeoutMilliseconds: timeoutMilliseconds)
    } else {
      daemonWakeGate.wait(timeoutMilliseconds: timeoutMilliseconds)
    }
  }

  func installMenuBarExtras(
    activeWakeProxy: ActiveWakeProxy,
    controller: DesktopAppController,
    hasCocoaDriver: Bool
  ) {
    let pQueue = panelQueue
    for extra in menuBarExtras {
      let spec = extra.makeTrayItemSpec()
      let panelID = extra.panelID
      let onClick = extra.onClick
      let onMenu = extra.onMenuItemSelected
      _ = trayCenter.install(
        spec: spec,
        wake: { activeWakeProxy.wake() },
        handler: { event in
          switch event {
          case .clicked:
            if let panelID {
              pQueue.enqueue(.toggle(id: panelID))
            }
            onClick?()
          case .menuItemSelected(_, let menuItemID):
            if let onMenu {
              onMenu(menuItemID)
            } else if menuItemID == "quit" {
              controller.requestStop()
            }
          }
        }
      )
    }
    if isDaemonMode && (hasCocoaDriver || useMacCocoaRunLoop) {
      if DesktopAppRunLoop.setAccessoryPolicy(true) {
        accessoryApplied.withLock { $0 = true }
      }
    }
    shellServices.installDeclaredCommands { activeWakeProxy.wake() }
    _ = shortcutCenter.pollEvents(now: 0.0)
  }

  func shutdown() {
    panelQueue.close()
    displayLinkPacer.stopImmediately()
    shellServices.shutdown()
    trayCenter.shutdown()
    shortcutCenter.shutdown()
    let restoreDock = accessoryApplied.withLock { flag -> Bool in
      let old = flag
      flag = false
      return old
    }
    if restoreDock {
      _ = DesktopAppRunLoop.setAccessoryPolicy(false)
    }
  }
}

extension DesktopWindowLoop {
  internal static func executeActiveSession(
    slots: inout [DesktopWindowSlot],
    surfaceDescriptors: [NativeSurfaceDescriptor?],
    usedIDs: inout Set<String>,
    session: SessionState,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?,
    callbackTask: inout Task<Void, Never>?
  ) -> (any Error)? {
    do {
      try Self.bootstrapAllSlots(slots: &slots, surfaceDescriptors: surfaceDescriptors)
      Self.flushAllShellUpdates(slots: &slots)
      Self.pruneClosedSlots(slots: &slots, usedIDs: &usedIDs, session: session)
      let hasCocoa = slots.contains { $0.context.host.videoDriverName == "cocoa" }
      session.daemon.installMenuBarExtras(
        activeWakeProxy: session.activeWakeProxy,
        controller: session.controller,
        hasCocoaDriver: hasCocoa
      )
      session.activeWakeProxy.setPrimary(
        slots.first?.context.host.wakeHandle ?? session.daemon.idleDaemonWakeHandle
      )
      let registry = session.channelRegistry
      session.controller.attach(wakeHandle: session.activeWakeProxy) {
        registry.finishAll()
      }
      if !Self.shouldStopGlobal(session: session)
        && (!slots.isEmpty || session.daemon.isDaemonMode)
      {
        Self.startWorkerTasks(slots: &slots, workerErrorBox: session.workerErrorBox)
        callbackTask = Self.launchReadyCallbackIfNeeded(
          slots: slots,
          controller: session.controller,
          onWindowsReady: onWindowsReady,
          callbackErrorBox: session.callbackErrorBox
        )
        Self.runMultiWindowPumpLoop(slots: &slots, usedIDs: &usedIDs, session: session)
      }
      return nil
    } catch {
      return error
    }
  }

  /// Drains tray clicks, global shortcuts, deep links, and `PanelController` commands on Thread 0.
  internal static func pumpDaemonSources(
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    let daemon = session.daemon
    _ = daemon.trayCenter.pollEvents()
    _ = daemon.shortcutCenter.pollEvents(now: session.elapsedSeconds())
    daemon.shellServices.pollEvents()
    if !slots.isEmpty {
      let incomingURLs = daemon.shellServices.drainPendingOpenURLs()
      if !incomingURLs.isEmpty {
        let targetIndex =
          slots.firstIndex(where: { $0.context.host.windowState.isFocused })
          ?? slots.firstIndex(where: {
            $0.context.host.windowState.isOpen && !$0.context.descriptor.isOverlayPanel
          })
          ?? 0
        slots[targetIndex].context.appChannel.pushEvents(incomingURLs.map { .openURL($0) })
      }
    }
    Self.processPendingPanelRequests(slots: &slots, usedIDs: &usedIDs, session: session)
    if session.openWindowQueue.hasPending {
      Self.processPendingOpenWindowRequests(slots: &slots, usedIDs: &usedIDs, session: session)
    }
  }

  internal static func processPendingPanelRequests(
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    let requests = session.daemon.panelQueue.drain()
    guard !requests.isEmpty else { return }
    for request in requests {
      guard !Self.shouldStopGlobal(session: session) else { return }
      switch request {
      case .show(let id):
        Self.setPanelVisible(true, id: id, slots: &slots, usedIDs: &usedIDs, session: session)
      case .hide(let id):
        Self.setPanelVisible(false, id: id, slots: &slots, usedIDs: &usedIDs, session: session)
      case .toggle(let id):
        let currentlyVisible = session.daemon.panelQueue.isVisible(id: id)
        Self.setPanelVisible(
          !currentlyVisible, id: id, slots: &slots, usedIDs: &usedIDs, session: session
        )
      case .setFrame(let id, let frame):
        if let slot = Self.findPanelSlot(id: id, in: slots) {
          slot.context.host.setFrame(frame)
          let ws = slot.context.host.windowState
          _ = slot.context.shellControls.updateWindowGeometry(ws)
          if slot.context.usedHardwareSurface && !Self.isSurfacePaused(ws) {
            slot.context.renderChannel.requestResizeAndPresent(
              width: ws.pixelWidth, height: ws.pixelHeight, clearReconfigureRetry: true
            )
          }
        }
      case .setInputRegions(let id, let regions):
        if let slot = Self.findPanelSlot(id: id, in: slots) {
          slot.context.host.setInputRegions(regions)
        }
      }
    }
  }

  internal static func shouldStopGlobal(session: SessionState) -> Bool {
    if session.controller.isStopRequested { return true }
    if let maxFrames = session.options.maxFrames, session.statsStore.framesPresented >= maxFrames {
      return true
    }
    if let maxDuration = session.options.maxDurationSeconds,
      session.elapsedSeconds() >= maxDuration
    {
      return true
    }
    return false
  }

  internal static func resolveWaitTimeout(session: SessionState) -> Int32? {
    guard let maxDuration = session.options.maxDurationSeconds else { return -1 }
    let remaining = maxDuration - session.elapsedSeconds()
    guard remaining > 0 else { return nil }
    let rawMillis = (remaining * 1000.0).rounded(.up)
    if !rawMillis.isFinite || rawMillis >= Double(Int32.max) {
      return Int32.max
    }
    return Int32(max(rawMillis, 1.0))
  }

  private static func findPanelSlot(
    id: String,
    in slots: [DesktopWindowSlot]
  ) -> DesktopWindowSlot? {
    slots.first { $0.context.descriptor.id == id || $0.context.windowID == id }
  }

  private static func setPanelVisible(
    _ visible: Bool,
    id: String,
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    if let existing = Self.findPanelSlot(id: id, in: slots) {
      existing.context.host.setVisible(visible)
      session.daemon.panelQueue.setVisibility(visible, for: existing.context.descriptor.id)
      if visible {
        existing.context.host.requestRedraw()
        existing.context.renderChannel.requestPresent()
      }
      return
    }
    if visible,
      session.catalogWindows.contains(where: { $0.id == id })
    {
      session.openWindowQueue.enqueue(
        PendingOpenWindowRequest(from: OpenWindowRequest(id: id))
      )
      Self.processPendingOpenWindowRequests(slots: &slots, usedIDs: &usedIDs, session: session)
      if let spawned = Self.findPanelSlot(id: id, in: slots) {
        spawned.context.host.setVisible(true)
        session.daemon.panelQueue.setVisibility(true, for: spawned.context.descriptor.id)
      }
    }
  }
}

extension SerenaAppHost {
  /// Measures the clamped desired logical window size when `sizing != .none`.
  package func measureDesiredContentSize(
    for sizing: ContentSizing,
    minSize: SIMD2<Float>?,
    maxSize: SIMD2<Float>?
  ) -> SIMD2<Float>? {
    guard sizing != .none else { return nil }
    let fitW = sizing == .fit || sizing == .fitWidth
    let fitH = sizing == .fit || sizing == .fitHeight
    guard
      let measured = session.measureNaturalContentSize(
        fitWidth: fitW,
        fitHeight: fitH,
        constrainedTo: environment.viewportSize
      )
    else {
      return nil
    }
    var desiredW = fitW ? max(measured.x, 1.0) : environment.viewportSize.x
    var desiredH = fitH ? max(measured.y, 1.0) : environment.viewportSize.y
    if let minSize {
      if minSize.x.isFinite && minSize.x > 0.0 { desiredW = max(desiredW, minSize.x) }
      if minSize.y.isFinite && minSize.y > 0.0 { desiredH = max(desiredH, minSize.y) }
    }
    if let maxSize {
      if maxSize.x.isFinite && maxSize.x > 0.0 { desiredW = min(desiredW, maxSize.x) }
      if maxSize.y.isFinite && maxSize.y > 0.0 { desiredH = min(desiredH, maxSize.y) }
    }
    desiredW = min(max(desiredW.rounded(), 1.0), 16_384.0)
    desiredH = min(max(desiredH.rounded(), 1.0), 16_384.0)
    return SIMD2(desiredW, desiredH)
  }
}
