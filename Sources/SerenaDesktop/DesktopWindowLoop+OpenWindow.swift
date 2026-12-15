internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

internal final class DesktopErrorBox: Sendable {
  private struct State: Sendable {
    var error: (any Error)?
    var teardownStarted: Bool = false
  }

  private let storage = Mutex(State())

  internal func markTeardownStarted() {
    storage.withLock { $0.teardownStarted = true }
  }

  internal func storeError(_ error: any Error) {
    if error is CancellationError { return }
    storage.withLock { current in
      guard !current.teardownStarted, current.error == nil else { return }
      current.error = error
    }
  }

  internal func take() -> (any Error)? {
    storage.withLock { current in
      let existing = current.error
      current.error = nil
      return existing
    }
  }
}

extension DesktopWindowLoop {
  internal final class SessionClock: Sendable {
    private let clock = ContinuousClock()
    private let startInstant: Mutex<ContinuousClock.Instant>

    init() {
      self.startInstant = Mutex(clock.now)
    }

    func reset() {
      let now = clock.now
      startInstant.withLock { $0 = now }
    }

    func elapsedSeconds() -> Double {
      let start = startInstant.withLock { $0 }
      return DesktopWindowLoop.elapsedSeconds(since: start, clock: clock)
    }
  }
}

/// Thread-safe open-window request enqueued from `@AppActor` via `@Environment(\.openWindow)`
/// and drained on OS Thread 0 inside `DesktopWindowLoop`.
internal struct PendingOpenWindowRequest: Sendable {
  let id: String?
  let valueTypeID: ObjectIdentifier?
  let value: (any Sendable)?

  init(from request: OpenWindowRequest) {
    self.id = request.id
    self.valueTypeID = request.valueTypeID
    self.value = request.value
  }
}

/// Thread-safe FIFO queue bridging `@Environment(\.openWindow)` calls on `@AppActor` to dynamic
/// window creation on OS Thread 0, waking Thread 0 strictly outside its internal mutex.
internal final class DesktopOpenWindowQueue: Sendable {
  private struct State: Sendable {
    var pending: [PendingOpenWindowRequest] = []
    var isClosed: Bool = false
  }

  private let state = Mutex(State())
  private let wakeHandle: any WindowWakeHandle

  internal init(wakeHandle: any WindowWakeHandle) {
    self.wakeHandle = wakeHandle
  }

  internal var hasPending: Bool {
    state.withLock { !$0.isClosed && !$0.pending.isEmpty }
  }

  internal func enqueue(_ request: PendingOpenWindowRequest) {
    let shouldWake = state.withLock { current -> Bool in
      guard !current.isClosed else { return false }
      current.pending.append(request)
      return true
    }
    if shouldWake {
      wakeHandle.wake()
    }
  }

  internal func drain() -> [PendingOpenWindowRequest] {
    state.withLock { current in
      guard !current.isClosed, !current.pending.isEmpty else { return [] }
      var drained: [PendingOpenWindowRequest] = []
      swap(&drained, &current.pending)
      return drained
    }
  }

  internal func close() {
    state.withLock { current in
      current.isClosed = true
      current.pending.removeAll(keepingCapacity: false)
    }
  }
}

// MARK: - Dynamic Window Opening & Descriptor Resolution

extension DesktopWindowLoop {
  internal static func applyDevOverrides(
    _ overrides: SlimAppDevOverrides,
    to descriptors: [WindowSceneDescriptor]
  ) -> [WindowSceneDescriptor] {
    guard !overrides.isEmpty, !descriptors.isEmpty else { return descriptors }
    let secondary = SlimAppDevOverrides(colorScheme: overrides.colorScheme)
    return descriptors.enumerated().map { index, descriptor in
      index == 0 ? descriptor.applying(overrides) : descriptor.applying(secondary)
    }
  }

  internal static func applyDevThemeOverride(
    _ overrides: SlimAppDevOverrides,
    to catalog: SceneCatalog
  ) -> SceneCatalog {
    guard let scheme = overrides.colorScheme else { return catalog }
    var updated = catalog
    let themeOnly = SlimAppDevOverrides(colorScheme: scheme)
    updated.windows = catalog.windows.map { $0.applying(themeOnly) }
    return updated
  }

  internal static func applyHookOverrides(
    _ hooks: DesktopLoopHooks,
    to descriptors: [WindowSceneDescriptor]
  ) -> [WindowSceneDescriptor] {
    guard !descriptors.isEmpty else { return descriptors }
    let hasPrimary =
      hooks.initialTitle != nil || hooks.initialSize != nil || hooks.initialPresentMode != nil
    let hasShared = hooks.initialTheme != nil
    guard hasPrimary || hasShared else { return descriptors }
    return descriptors.enumerated().map { index, descriptor in
      let overrideTitle = index == 0 ? hooks.initialTitle : nil
      let overrideSize = index == 0 ? hooks.initialSize : nil
      let overridePresentMode = index == 0 ? hooks.initialPresentMode : nil
      let nextWidth = overrideSize.map { max($0.width, 1) } ?? descriptor.width
      let nextHeight = overrideSize.map { max($0.height, 1) } ?? descriptor.height
      return WindowSceneDescriptor(
        id: descriptor.id,
        title: overrideTitle ?? descriptor.title,
        width: nextWidth,
        height: nextHeight,
        minSize: descriptor.minSize,
        maxSize: descriptor.maxSize,
        resizable: descriptor.resizable,
        resizability: descriptor.resizability,
        drawsWhileInactive: descriptor.drawsWhileInactive,
        titlebarStyle: descriptor.titlebarStyle,
        decorations: descriptor.decorations,
        transparent: descriptor.transparent,
        behindWindowMaterial: descriptor.behindWindowMaterial,
        backdropMask: descriptor.backdropMask,
        themeResolver: descriptor.themeResolver,
        autoOpenOnLaunch: descriptor.autoOpenOnLaunch,
        isGroup: descriptor.isGroup,
        presentMode: overridePresentMode ?? descriptor.presentMode,
        explicitTheme: hooks.initialTheme ?? descriptor.explicitTheme,
        colorScheme: descriptor.colorScheme,
        themePreference: hooks.initialTheme != nil ? nil : descriptor.themePreference,
        provenance: descriptor.provenance,
        overlaySpec: descriptor.overlaySpec,
        contentSizing: descriptor.contentSizing,
        initiallyVisible: descriptor.initiallyVisible,
        isOverlayPanel: descriptor.isOverlayPanel,
        frameAutosaveName: descriptor.frameAutosaveName,
        valueTypeID: descriptor.valueTypeID,
        makeRoot: descriptor.makeRoot,
        makeRootForValue: descriptor.makeRootForValue,
        applyEnvironment: descriptor.applyEnvironment
      )
    }
  }

  internal static func makeSessionState(
    catalog: SceneCatalog,
    opened: [OpenedHostEntry],
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    sessionClock: SessionClock,
    activeWakeProxy: ActiveWakeProxy = ActiveWakeProxy(),
    shellServices: DesktopShellServicesRuntime? = nil
  ) -> SessionState {
    let openWindowQueue = DesktopOpenWindowQueue(wakeHandle: activeWakeProxy)
    let openWindowAction = OpenWindowAction { request in
      openWindowQueue.enqueue(PendingOpenWindowRequest(from: request))
    }
    let daemon = DesktopDaemonRuntime(
      catalog: catalog,
      activeWakeProxy: activeWakeProxy,
      options: options,
      hasCustomWindowFactory: windowFactory != nil,
      existingShellServices: shellServices
    )
    for entry in opened where entry.descriptor.isOverlayPanel {
      daemon.panelQueue.setVisibility(entry.descriptor.initiallyVisible, for: entry.descriptor.id)
    }
    let primaryDriver = opened.first?.host.videoDriverName ?? "daemon"
    return SessionState(
      options: options,
      hooks: hooks,
      controller: controller,
      activeWakeProxy: activeWakeProxy,
      statsStore: DesktopSessionStatsStore(
        windowsOpened: opened.count,
        videoDriver: primaryDriver
      ),
      channelRegistry: DesktopChannelRegistry(),
      workerErrorBox: DesktopErrorBox(),
      callbackErrorBox: DesktopErrorBox(),
      catalogWindows: catalog.windows,
      openWindowQueue: openWindowQueue,
      openWindowAction: openWindowAction,
      daemon: daemon,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      elapsedSeconds: { sessionClock.elapsedSeconds() }
    )
  }

  internal static func openAllHostsOnMainThread(
    descriptors: [WindowSceneDescriptor],
    usedIDs: inout Set<String>,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> [OpenedHostEntry] {
    var opened: [OpenedHostEntry] = []
    opened.reserveCapacity(descriptors.count)
    do {
      for (index, descriptor) in descriptors.enumerated() {
        let uniqueID = Self.allocateUniqueWindowID(descriptor.id, used: &usedIDs)
        let host = try Self.openHostForDescriptor(
          descriptor,
          options: options,
          scaleOverride: index == 0 ? hooks.initialScale : nil,
          windowFactory: windowFactory
        )
        opened.append(OpenedHostEntry(descriptor: descriptor, windowID: uniqueID, host: host))
      }
      return opened
    } catch {
      for entry in opened.reversed() {
        entry.host.close()
      }
      throw error
    }
  }

  /// SDL window properties are borrowed on Thread 0 even for software-rendered windows.
  /// A Cocoa window already has its parent handle and needs no Metal layer for embedding.
  internal static func surfaceHost(
    for host: any LiveWindowHost, session: SessionState
  ) -> NativeSurfaceReconciler {
    let descriptor: NativeSurfaceDescriptor?
    #if os(Linux) || os(Windows)
      switch host.videoDriverName {
      case "x11", "wayland", "windows":
        descriptor = extractNativeSurfaceOrNil(window: host)
      default:
        descriptor = nil
      }
    #else
      descriptor = nil
    #endif
    return NativeSurfaceReconciler(
      wakeHandle: session.activeWakeProxy, parentDescriptor: descriptor,
      monitor: host.nativeSurfaceMonitor)
  }

  internal static func swapchainSurface(
    _ host: any LiveWindowHost, _ reconciler: NativeSurfaceReconciler
  ) -> NativeSurfaceDescriptor? {
    reconciler.parentDescriptor ?? extractNativeSurfaceOrNil(window: host)
  }

  /// Opens a single OS window host on Thread 0 forwarding all declared size, resizability,
  /// decoration, transparency, overlay panel, and titlebar chrome constraints from `descriptor`.
  internal static func openHostForDescriptor(
    _ descriptor: WindowSceneDescriptor,
    options: DesktopLaunchOptions,
    scaleOverride: Float? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> any LiveWindowHost {
    #if os(Windows)
      // AccessKit subclasses the HWND before the first show or focus.
      let effectiveVisible =
        !options.enableAccessibility && options.visible
        && descriptor.initiallyVisible
    #else
      let effectiveVisible = options.visible && descriptor.initiallyVisible
    #endif
    var windowConfig = descriptor.makeWindowConfig(visible: effectiveVisible)
    if let scaleOverride, scaleOverride.isFinite, scaleOverride > 0.0 {
      windowConfig.scaleFactor = WindowConfig.sanitizeScale(scaleOverride)
    }
    if let windowFactory {
      let host = try windowFactory(windowConfig)
      if let overlaySpec = descriptor.overlaySpec {
        host.setOverlaySpec(overlaySpec)
      }
      if !effectiveVisible {
        host.setVisible(false)
      }
      if let autosave = descriptor.frameAutosaveName, !autosave.isEmpty {
        host.setFrameAutosaveName(autosave)
      }
      return host
    }
    let sdlHost = try SDL3WindowHost(
      config: windowConfig,
      visible: effectiveVisible,
      overlaySpec: descriptor.overlaySpec,
      videoDriverOverride: options.videoDriverOverride
    )
    if let autosave = descriptor.frameAutosaveName, !autosave.isEmpty {
      sdlHost.setFrameAutosaveName(autosave)
    }
    return sdlHost
  }

}

// MARK: - Dynamic window requests

extension DesktopWindowLoop {
  /// Resolves the declared `WindowSceneDescriptor` matching an `@Environment(\.openWindow)` call.
  internal static func resolveOpenWindowDescriptor(
    for request: PendingOpenWindowRequest,
    in catalogWindows: [WindowSceneDescriptor]
  ) -> WindowSceneDescriptor? {
    if let id = request.id, let valueTypeID = request.valueTypeID {
      return catalogWindows.first { $0.id == id && $0.valueTypeID == valueTypeID }
    }
    if let id = request.id {
      return catalogWindows.first { $0.id == id && $0.valueTypeID == nil }
    }
    if let valueTypeID = request.valueTypeID {
      return catalogWindows.first { $0.valueTypeID == valueTypeID }
    }
    return nil
  }

  /// Drains pending `@Environment(\.openWindow)` requests on OS Thread 0, focusing existing
  /// single-instance `Window(id:)` windows or dynamically spawning fresh hosts and slots.
  internal static func processPendingOpenWindowRequests(
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    let requests = session.openWindowQueue.drain()
    guard !requests.isEmpty else { return }
    for request in requests {
      guard !Self.shouldStopGlobal(session: session) else { return }
      guard
        let descriptor = Self.resolveOpenWindowDescriptor(
          for: request, in: session.catalogWindows
        )
      else {
        continue
      }
      if !descriptor.isGroup,
        let existing = slots.first(where: {
          $0.context.descriptor.id == descriptor.id
            && !$0.context.descriptor.isGroup
            && !$0.context.shellControls.isCloseRequested
            && !session.controller.isCloseRequested(for: $0.context.windowID)
            && $0.context.host.windowState.isOpen
        })
      {
        existing.context.host.raise()
        existing.context.host.requestRedraw()
        continue
      }
      Self.spawnDynamicWindow(
        descriptor: descriptor,
        request: request,
        slots: &slots,
        usedIDs: &usedIDs,
        session: session
      )
    }
  }

  private static func spawnDynamicWindow(
    descriptor: WindowSceneDescriptor,
    request: PendingOpenWindowRequest,
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    let makeRootOverride: (@AppActor () -> AnyView)?
    if let parameterized = descriptor.makeRootForValue {
      guard let payload = request.value else { return }
      makeRootOverride = { parameterized(payload) ?? AnyView(EmptyView()) }
    } else {
      makeRootOverride = nil
    }

    let host: any LiveWindowHost
    do {
      host = try Self.openHostForDescriptor(
        descriptor, options: session.options, windowFactory: session.windowFactory
      )
    } catch {
      session.workerErrorBox.storeError(error)
      session.controller.requestStop()
      return
    }

    let uniqueID = Self.allocateUniqueWindowID(descriptor.id, used: &usedIDs)
    session.statsStore.incrementWindowsOpened()
    let prepared = Self.prepareSingleWindowSlot(
      descriptor: descriptor,
      windowID: uniqueID,
      host: host,
      makeRootOverride: makeRootOverride,
      session: session
    )
    var slot = prepared.0
    let surfaceDescriptor = prepared.1
    let initialEvents = Self.drainPeerEvents(host)
    let slotContext = slot.context
    do {
      try MainThreadAwaiter.waitThrowing {
        try await Self.bootstrapWindow(
          context: slotContext,
          surfaceDescriptor: surfaceDescriptor,
          initialEvents: initialEvents
        )
      }
    } catch {
      Self.closeIndividualWindow(slot: slot, session: session)
      usedIDs.remove(uniqueID)
      session.workerErrorBox.storeError(error)
      session.controller.requestStop()
      return
    }

    Self.installWindowAccessibility(slot.context)
    slot.applyPendingShellUpdates()
    if Self.shouldStopGlobal(session: session)
      || slot.context.shellControls.isCloseRequested
      || !slot.context.host.windowState.isOpen
      || session.controller.isCloseRequested(for: uniqueID)
    {
      Self.closeIndividualWindow(slot: slot, session: session)
      session.controller.clearCloseRequest(for: uniqueID)
      usedIDs.remove(uniqueID)
      return
    }

    slot.startWorkers(reportingTo: session.workerErrorBox)
    slots.append(slot)
    if slots.count == 1 {
      session.activeWakeProxy.setPrimary(slots.first?.context.host.wakeHandle)
    }
    if descriptor.isOverlayPanel {
      session.daemon.panelQueue.setVisibility(descriptor.initiallyVisible, for: descriptor.id)
    }
  }

  /// Wires the synchronous OS modal live-resize watch hook so live resize enters
  /// `presentsWithTransaction` and dispatches live geometry updates without waiting for mouse-up.
  internal static func bindLiveResizeHandler(
    host: any LiveWindowHost,
    shellControls: DesktopShellControlStore,
    appChannel: DesktopAppWorkChannel,
    renderChannel: DesktopRenderSignalChannel
  ) {
    host.setLiveResizeHandler { inLiveResize, width, height in
      renderChannel.setPresentsWithTransaction(inLiveResize)
      if inLiveResize, let w = width, let h = height, w.isFinite && h.isFinite {
        shellControls.updateLiveResizeSize(logicalWidth: w, logicalHeight: h)
        appChannel.pushEvents([.liveResizeChange(true), .resize(width: w, height: h)])
      } else if !inLiveResize {
        appChannel.pushEvents([.liveResizeChange(false)])
      }
    }
  }
}
