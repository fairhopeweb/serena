internal import SerenaA11y
internal import SerenaGPU
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime
private import Synchronization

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
  internal static func makeSessionState(
    catalog: SceneCatalog,
    opened: [OpenedHostEntry],
    options: DesktopLaunchOptions,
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

  /// Opens a single OS window host on Thread 0 forwarding all declared size, resizability,
  /// decoration, transparency, overlay panel, and titlebar chrome constraints from `descriptor`.
  internal static func openHostForDescriptor(
    _ descriptor: WindowSceneDescriptor,
    options: DesktopLaunchOptions,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> any LiveWindowHost {
    let effectiveVisible = options.visible && descriptor.initiallyVisible
    let windowConfig = descriptor.makeWindowConfig(visible: effectiveVisible)
    if let windowFactory {
      let host = try windowFactory(windowConfig)
      if let overlaySpec = descriptor.overlaySpec {
        host.setOverlaySpec(overlaySpec)
        if overlaySpec.behindWindowMaterial != .none {
          host.setBehindWindowMaterial(
            overlaySpec.behindWindowMaterial, cornerRadius: overlaySpec.cornerRadius
          )
        }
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

    _ = Self.applyPendingShellUpdates(slot: &slot)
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

    let workerErrorBox = session.workerErrorBox
    slot.workersTask = Task.detached(priority: .userInitiated) {
      await Self.runWindowWorkerGroup(context: slotContext, workerErrorBox: workerErrorBox)
    }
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
