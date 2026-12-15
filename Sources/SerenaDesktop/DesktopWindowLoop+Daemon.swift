internal import SerenaCore
internal import SerenaHost
package import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

/// Single-consumer wake gate for Thread 0 while a daemon has no open windows.
/// A wake before the wait stays pending; multiple wakes coalesce into one pump pass.
internal final class DaemonWakeGate: WindowWakeHandle {
  private let gate = OSConditionLock()
  private let signalled = Atomic(false)

  func wake() {
    gate.withLock {
      signalled.store(true, ordering: .relaxed)
      gate.signal()
    }
  }

  func wait(timeoutMilliseconds: Int32) {
    gate.withLock {
      gate.wait(timeoutMilliseconds: timeoutMilliseconds) {
        !signalled.load(ordering: .relaxed)
      }
      signalled.store(false, ordering: .relaxed)
    }
  }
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

/// Session-scoped daemon, system-tray, global-shortcut, and panel-controller
/// services attached to `DesktopWindowLoop.SessionState`.
internal final class DesktopDaemonRuntime: Sendable {
  private let runsAsDaemon: Bool
  var isDaemonMode: Bool {
    runsAsDaemon && (menuBarExtras.isEmpty || trayCenter.hasInstalledItems)
  }
  let useMacCocoaRunLoop: Bool
  let menuBarExtras: [MenuBarExtraDescriptor]
  let daemonWakeGate = DaemonWakeGate()
  let trayCenter: SystemTrayCenter
  let shortcutCenter: GlobalShortcutCenter
  let panelQueue: DesktopPanelQueue
  let panelController: PanelController
  let togglePanelAction: TogglePanelAction
  let shellServices: DesktopShellServicesRuntime
  let announcements: AccessibilityAnnouncement.Mailbox?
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
    self.runsAsDaemon = catalog.runsAsDaemon
    self.announcements =
      options.enableAccessibility && !hasCustomWindowFactory
      ? AccessibilityAnnouncement.Mailbox { activeWakeProxy.wake() } : nil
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
    var failedInstallCount = 0
    for extra in menuBarExtras {
      let spec = extra.makeTrayItemSpec()
      let panelID = extra.panelID
      let onClick = extra.onClick
      let onMenu = extra.onMenuItemSelected
      let installed = trayCenter.install(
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
            } else if let panelID {
              switch menuItemID {
              case "open", "open-\(panelID)": pQueue.enqueue(.show(id: panelID))
              case "toggle", "toggle-\(panelID)": pQueue.enqueue(.toggle(id: panelID))
              default: break
              }
            }
          }
        }
      )
      if !installed { failedInstallCount += 1 }
    }
    if failedInstallCount > 0 {
      SerenaLogging.logWarning(
        component: "desktop",
        "System tray driver could not install requested menu bar items",
        metadata: ["failedCount": String(failedInstallCount)]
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
      for index in slots.indices {
        slots[index].applyPendingShellUpdates()
      }
      Self.pruneClosedSlots(slots: &slots, usedIDs: &usedIDs, session: session)
      let hasCocoa = slots.contains { $0.context.host.videoDriverName == "cocoa" }
      session.daemon.installMenuBarExtras(
        activeWakeProxy: session.activeWakeProxy,
        controller: session.controller,
        hasCocoaDriver: hasCocoa
      )
      if !session.daemon.menuBarExtras.isEmpty && !session.daemon.isDaemonMode,
        !slots.contains(where: { $0.context.host.windowState.isVisible })
      {
        throw DesktopAppError.invalidConfiguration("No system tray item could be installed")
      }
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
        if let beforeStart = session.hooks.onBeforeEventLoopStart {
          let handles = slots.map { $0.context.makeHandle() }
          let controller = session.controller
          try MainThreadAwaiter.waitThrowing {
            try await beforeStart(handles, controller)
          }
        }
        if !Self.shouldStopGlobal(session: session) {
          Self.startWorkerTasks(slots: &slots, workerErrorBox: session.workerErrorBox)
          callbackTask = Self.launchReadyCallbackIfNeeded(
            slots: slots,
            controller: session.controller,
            onPrimaryHostReady: session.hooks.onPrimaryHostReady,
            onWindowsReady: onWindowsReady,
            callbackErrorBox: session.callbackErrorBox
          )
          Self.runMultiWindowPumpLoop(slots: &slots, usedIDs: &usedIDs, session: session)
        }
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
    if let mailbox = daemon.announcements {
      for item in mailbox.drain() {
        Self.postAnnouncement(item, slots: slots)
      }
    }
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
          if slot.context.usedHardwareSurface && !ws.isSurfacePaused {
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
      existing.context.updateRenderVisibility(.visibilityChanged(visible))
      existing.context.refreshAccessibilityWindow()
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
        spawned.context.updateRenderVisibility(.visibilityChanged(true))
        spawned.context.refreshAccessibilityWindow()
        session.daemon.panelQueue.setVisibility(true, for: spawned.context.descriptor.id)
      }
    }
  }
}
