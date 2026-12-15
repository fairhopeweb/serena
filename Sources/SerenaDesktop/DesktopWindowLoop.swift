internal import SerenaA11y
internal import SerenaCore
internal import SerenaGPU
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI
private import Synchronization

/// Slim OS Thread-0 multi-window desktop loop coordinating per-window `LiveWindowHost` event
/// pumping, decoupled `@AppActor` `SerenaAppHost<AnyView>` lanes, and shared `@RenderActor`
/// swapchain presentation with zero polling timers and strict reverse teardown.
internal enum DesktopWindowLoop {
  internal struct OpenedHostEntry {
    let descriptor: WindowSceneDescriptor
    let windowID: String
    let host: any LiveWindowHost
  }

  internal struct SessionState {
    let options: DesktopLaunchOptions
    let hooks: DesktopLoopHooks
    let controller: DesktopAppController
    let activeWakeProxy: ActiveWakeProxy
    let statsStore: DesktopSessionStatsStore
    let channelRegistry: DesktopChannelRegistry
    let workerErrorBox: DesktopErrorBox
    let callbackErrorBox: DesktopErrorBox
    let catalogWindows: [WindowSceneDescriptor]
    let openWindowQueue: DesktopOpenWindowQueue
    let openWindowAction: OpenWindowAction
    let daemon: DesktopDaemonRuntime
    let windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
    let accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?
    let elapsedSeconds: @Sendable () -> Double
  }

  internal static func run<A: App>(
    makeApp: @escaping @AppActor () -> A,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    DesktopOSDrivers.registerDefaultFactories()
    try Self.validateOptions(options)

    let resolved = MainThreadAwaiter.wait {
      await ResolvedApp(makeApp)
    }
    defer { withExtendedLifetime(resolved) {} }
    return try Self.runCatalog(
      resolved.catalog,
      options: options,
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      onWindowsReady: onWindowsReady
    )
  }

  internal static func runCatalog(
    _ catalog: SceneCatalog,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    DesktopOSDrivers.registerDefaultFactories()
    try Self.validateOptions(options)

    let devOverrides = SlimAppDevOverrides.resolve()
    let rawDescriptors = try Self.selectWindowDescriptors(from: catalog)
    let devDescriptors = Self.applyDevOverrides(devOverrides, to: rawDescriptors)
    let descriptors = Self.applyHookOverrides(hooks, to: devDescriptors)
    let effectiveCatalog = Self.applyDevThemeOverride(devOverrides, to: catalog)
    let activeWakeProxy = ActiveWakeProxy()
    let shellServices = DesktopShellServicesRuntime(
      commandMenus: effectiveCatalog.commandMenus,
      useLiveOSDrivers: options.videoDriverOverride == nil && windowFactory == nil
        && options.trayDriverFactory == nil && options.shortcutDriverFactory == nil,
      explicitMetadata: options.appMetadata ?? effectiveCatalog.appMetadata,
      explicitStorageProvider: options.appStorageProvider
    )
    if let handedOff = shellServices.tryHandoffOrInstallOpenURLIngress(wake: {
      activeWakeProxy.wake()
    }) {
      return handedOff
    }
    var usedIDs: Set<String> = []
    let opened: [OpenedHostEntry]
    do {
      opened = try Self.openAllHostsOnMainThread(
        descriptors: descriptors, usedIDs: &usedIDs,
        options: options, hooks: hooks, windowFactory: windowFactory
      )
    } catch {
      shellServices.shutdown()
      throw error
    }

    let sessionClock = SessionClock()
    let session = Self.makeSessionState(
      catalog: effectiveCatalog, opened: opened, options: options, hooks: hooks,
      controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory,
      sessionClock: sessionClock, activeWakeProxy: activeWakeProxy, shellServices: shellServices
    )

    var (activeSlots, surfaceDescriptors) = Self.prepareWindowSlots(
      opened: opened,
      session: session
    )
    sessionClock.reset()
    var callbackTask: Task<Void, Never>?
    let primaryError = Self.executeActiveSession(
      slots: &activeSlots,
      surfaceDescriptors: surfaceDescriptors,
      usedIDs: &usedIDs,
      session: session,
      onWindowsReady: onWindowsReady,
      callbackTask: &callbackTask
    )

    Self.teardownRemainingWindows(
      slots: &activeSlots, callbackTask: callbackTask, session: session
    )
    if let error = primaryError ?? session.workerErrorBox.take() ?? session.callbackErrorBox.take()
    {
      throw error
    }
    return session.statsStore.makeStats()
  }
}

// MARK: - Startup & Multi-Window Pump Loop

extension DesktopWindowLoop {
  /// A scene factory need not capture the non-Sendable application that owns its state.
  @AppActor
  private final class ResolvedApp<A: App> {
    private let app: A
    nonisolated let catalog: SceneCatalog

    init(_ makeApp: @AppActor () -> A) {
      let app = makeApp()
      self.app = app
      self.catalog = AppSceneCatalog.resolve(app)
    }
  }

  private static func openAllHostsOnMainThread(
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

  internal static func prepareSingleWindowSlot(
    descriptor: WindowSceneDescriptor,
    windowID: String,
    host: any LiveWindowHost,
    makeRootOverride: (@AppActor () -> AnyView)?,
    session: SessionState
  ) -> (DesktopWindowSlot, NativeSurfaceDescriptor?) {
    let ws = host.windowState
    let width = Self.sanitizeDimension(ws.width, fallback: descriptor.width)
    let height = Self.sanitizeDimension(ws.height, fallback: descriptor.height)
    let appChannel = DesktopAppWorkChannel()
    let renderChannel = DesktopRenderSignalChannel()
    let shellControls = DesktopShellControlStore(
      initialWindowState: ws, wakeHandle: session.activeWakeProxy
    )
    let nativeSurfaceReconciler = Self.surfaceHost(for: host, session: session)
    let drops = installNativeTransfers(host)
    let preferNativeWebGPU = session.options.preferNativeWebGPU
    let openWindowAction = session.openWindowAction
    let panelController = session.daemon.panelController
    let togglePanelAction = session.daemon.togglePanelAction
    let globalShortcuts = session.daemon.shortcutCenter
    let window = host.nativeWindowHandle ?? nativeSurfaceReconciler.parentWindow
    let pacer =
      session.options.displayLinkPacerFactory?(window)
      ?? DisplayLinkPacer(useNativeDisplayLink: host.videoDriverName == "cocoa", window: window)
    pacer.updateEnvironment(isFocused: ws.isFocused, now: session.elapsedSeconds())
    let displayRefreshHz = pacer.maximumRefreshHz
    let shellServices = session.daemon.shellServices
    let hooks = session.hooks
    let (appState, isHardware) = MainThreadAwaiter.wait {
      await Self.startWindowAppState(
        descriptor: descriptor, width: width, height: height, safeAreaInsets: ws.safeAreaInsets,
        scale: ws.scaleFactor, preferNativeWebGPU: preferNativeWebGPU, clipboard: host.clipboard,
        drops: drops,
        openWindowAction: openWindowAction, panelController: panelController,
        togglePanelAction: togglePanelAction, globalShortcuts: globalShortcuts,
        displayRefreshHz: displayRefreshHz, shellServices: shellServices,
        nativeSurfaceReconciler: nativeSurfaceReconciler,
        parentWindow: window, makeRootOverride: makeRootOverride,
        hooks: hooks, appChannel: appChannel, renderChannel: renderChannel
      )
    }
    let surfaceDescriptor: NativeSurfaceDescriptor? =
      isHardware ? Self.swapchainSurface(host, nativeSurfaceReconciler) : nil
    let a11yBridge = Self.makeAccessibilityBridge(
      enableAccessibility: session.options.enableAccessibility,
      driverFactory: session.accessKitDriverFactory,
      appChannel: appChannel
    )
    session.channelRegistry.register(
      windowID: windowID, appChannel: appChannel, renderChannel: renderChannel
    )
    Self.bindLiveResizeHandler(
      host: host, shellControls: shellControls, appChannel: appChannel, renderChannel: renderChannel
    )
    let context = DesktopWindowContext(
      windowID: windowID, descriptor: descriptor, host: host, appState: appState,
      shellControls: shellControls, appChannel: appChannel, renderChannel: renderChannel,
      a11yBridge: a11yBridge, nativeSurfaceReconciler: nativeSurfaceReconciler,
      controller: session.controller, statsStore: session.statsStore, options: session.options,
      displayLinkPacer: pacer, elapsedSeconds: session.elapsedSeconds
    )
    return (DesktopWindowSlot(context: context), surfaceDescriptor)
  }

  private static func prepareWindowSlots(
    opened: [OpenedHostEntry],
    session: SessionState
  ) -> ([DesktopWindowSlot], [NativeSurfaceDescriptor?]) {
    var slots: [DesktopWindowSlot] = []
    var surfaceDescriptors: [NativeSurfaceDescriptor?] = []
    slots.reserveCapacity(opened.count)
    surfaceDescriptors.reserveCapacity(opened.count)

    for entry in opened {
      let (slot, surface) = Self.prepareSingleWindowSlot(
        descriptor: entry.descriptor,
        windowID: entry.windowID,
        host: entry.host,
        makeRootOverride: nil,
        session: session
      )
      slots.append(slot)
      surfaceDescriptors.append(surface)
    }
    return (slots, surfaceDescriptors)
  }

  private static func makeAccessibilityBridge(
    enableAccessibility: Bool,
    driverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    appChannel: DesktopAppWorkChannel
  ) -> DesktopAccessibilityBridge? {
    guard enableAccessibility else { return nil }
    let a11yWake = DesktopChannelWakeHandle { appChannel.signalA11yActions() }
    if let driverFactory {
      guard let driver = driverFactory() else { return nil }
      return DesktopAccessibilityBridge(driver: driver, ownsDriver: false, wakeHandle: a11yWake)
    }
    return DesktopAccessibilityBridge(
      driver: AccessKitLiveDriver(), ownsDriver: true, wakeHandle: a11yWake
    )
  }

  internal static func bootstrapAllSlots(
    slots: inout [DesktopWindowSlot],
    surfaceDescriptors: [NativeSurfaceDescriptor?]
  ) throws {
    let bootstrapItems:
      [(context: DesktopWindowContext, surface: NativeSurfaceDescriptor?, events: [HostEvent])] =
        slots.enumerated().map { index, slot in
          let initialEvents: [HostEvent] =
            index == 0
            ? slot.context.host.pollEvents()
            : Self.drainPeerEvents(slot.context.host)
          return (
            context: slot.context,
            surface: surfaceDescriptors[index],
            events: initialEvents
          )
        }
    try MainThreadAwaiter.waitThrowing {
      for item in bootstrapItems {
        try await Self.bootstrapWindow(
          context: item.context,
          surfaceDescriptor: item.surface,
          initialEvents: item.events
        )
      }
    }
    for slot in slots {
      Self.installWindowAccessibility(slot.context)
    }
  }

  internal static func pruneClosedSlots(
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    var closingIndices: [Int] = []
    for index in slots.indices {
      let ctx = slots[index].context
      if ctx.shellControls.isCloseRequested || !ctx.host.windowState.isOpen
        || session.controller.isCloseRequested(for: ctx.windowID)
      {
        closingIndices.append(index)
      }
    }
    Self.closeSlots(at: closingIndices, from: &slots, usedIDs: &usedIDs, session: session)
  }

  private static func closeSlots(
    at closingIndices: [Int],
    from slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    guard !closingIndices.isEmpty else { return }
    var closingSlots: [DesktopWindowSlot] = []
    closingSlots.reserveCapacity(closingIndices.count)
    for index in closingIndices.reversed() {
      closingSlots.append(slots.remove(at: index))
    }
    session.activeWakeProxy.setPrimary(
      slots.first?.context.host.wakeHandle
        ?? (session.daemon.isDaemonMode ? session.daemon.idleDaemonWakeHandle : nil)
    )
    for closing in closingSlots {
      Self.closeIndividualWindow(slot: closing, session: session)
      session.controller.clearCloseRequest(for: closing.context.windowID)
      usedIDs.remove(closing.context.windowID)
    }
  }

  internal static func startWorkerTasks(
    slots: inout [DesktopWindowSlot],
    workerErrorBox: DesktopErrorBox
  ) {
    for index in slots.indices {
      let context = slots[index].context
      guard !context.shellControls.isCloseRequested && context.host.windowState.isOpen else {
        continue
      }
      slots[index].startWorkers(reportingTo: workerErrorBox)
    }
  }

  internal static func launchReadyCallbackIfNeeded(
    slots: [DesktopWindowSlot],
    controller: DesktopAppController,
    onPrimaryHostReady: (
      @AppActor @Sendable (SerenaAppHost<AnyView>, DesktopAppController) async throws -> Void
    )?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?,
    callbackErrorBox: DesktopErrorBox
  ) -> Task<Void, Never>? {
    guard onPrimaryHostReady != nil || onWindowsReady != nil else { return nil }
    let handles = slots.map { $0.context.makeHandle() }
    return startSessionTask(controller: controller, reportingTo: callbackErrorBox) {
      if let onPrimaryHostReady, let primary = handles.first {
        try await onPrimaryHostReady(primary.appHost, controller)
      }
      if let onWindowsReady {
        try await onWindowsReady(handles)
      }
    }
  }

  internal static func runMultiWindowPumpLoop(
    slots: inout [DesktopWindowSlot],
    usedIDs: inout Set<String>,
    session: SessionState
  ) {
    while (!slots.isEmpty || session.daemon.isDaemonMode)
      && !Self.shouldStopGlobal(session: session)
    {
      Self.pumpDaemonSources(slots: &slots, usedIDs: &usedIDs, session: session)
      if Self.shouldStopGlobal(session: session) { break }

      var closingIndices: [Int] = []
      for index in slots.indices {
        let snapshot = slots[index].applyPendingShellUpdates()
        let ctx = slots[index].context
        if snapshot.isCloseRequested || !ctx.host.windowState.isOpen
          || session.controller.isCloseRequested(for: ctx.windowID)
        {
          closingIndices.append(index)
          continue
        }
        slots[index].forwardPendingReconfigureIfNeeded(snapshot: snapshot)
      }

      if !closingIndices.isEmpty {
        Self.closeSlots(at: closingIndices, from: &slots, usedIDs: &usedIDs, session: session)
        if (slots.isEmpty && !session.daemon.isDaemonMode)
          || Self.shouldStopGlobal(session: session)
        {
          break
        }
        continue
      }

      guard let timeoutMs = Self.resolveWaitTimeout(session: session) else {
        session.controller.requestStop()
        break
      }

      if slots.isEmpty {
        let hasPending = session.openWindowQueue.hasPending || session.daemon.panelQueue.hasPending
        if !hasPending {
          session.statsStore.incrementIdleWaits()
          session.daemon.waitDaemonIdle(timeoutMilliseconds: timeoutMs)
        }
        continue
      }

      let hasBuffered =
        Self.hasBufferedEvents(in: slots) || session.openWindowQueue.hasPending
        || session.daemon.panelQueue.hasPending
        || session.daemon.shellServices.hasPendingOpenURLs
      let effectiveTimeoutMs: Int32 = hasBuffered ? 0 : timeoutMs
      if !hasBuffered {
        session.statsStore.incrementIdleWaits()
      }
      let primaryEvents = slots[0].context.host.waitEvents(timeoutMilliseconds: effectiveTimeoutMs)
      Self.forwardPumpedEventsAndState(events: primaryEvents, slot: &slots[0])

      if slots.count > 1 {
        for index in 1..<slots.count {
          let peerEvents = Self.drainPeerEvents(slots[index].context.host)
          Self.forwardPumpedEventsAndState(events: peerEvents, slot: &slots[index])
        }
      }
    }
  }
}

// MARK: - Teardown & Shell Controls

extension DesktopWindowLoop {
  internal static func closeIndividualWindow(slot: DesktopWindowSlot, session: SessionState) {
    let ctx = slot.context
    if ctx.descriptor.isOverlayPanel {
      session.daemon.panelQueue.setVisibility(false, for: ctx.descriptor.id)
    }
    ctx.host.setLiveResizeHandler(nil)
    session.channelRegistry.unregister(windowID: ctx.windowID)
    ctx.appChannel.finish()
    ctx.renderChannel.finish()
    slot.workersTask?.cancel()

    let workersTask = slot.workersTask
    let appState = ctx.appState
    MainThreadAwaiter.wait {
      if let workersTask {
        await workersTask.value
      }
      await appState.clearWakeAndDetachSurface()
    }
    ctx.displayLinkPacer.invalidate()
    ctx.nativeSurfaceReconciler.destroyAll()
    ctx.a11yBridge?.teardown(recording: ctx.statsStore)
    if slot.isTextInputActive {
      ctx.host.stopTextInput()
    }
    ctx.host.close()
  }

  private static func teardownRemainingWindows(
    slots: inout [DesktopWindowSlot],
    callbackTask: Task<Void, Never>?,
    session: SessionState
  ) {
    session.callbackErrorBox.markTeardownStarted()
    session.workerErrorBox.markTeardownStarted()
    session.openWindowQueue.close()
    session.daemon.shutdown()
    session.controller.detach()
    session.activeWakeProxy.setPrimary(nil)
    session.channelRegistry.finishAll()
    callbackTask?.cancel()

    let remaining = slots
    slots.removeAll(keepingCapacity: false)
    for slot in remaining {
      slot.context.host.setLiveResizeHandler(nil)
      slot.context.appChannel.finish()
      slot.context.renderChannel.finish()
      slot.workersTask?.cancel()
    }

    let workerTasks = remaining.compactMap(\.workersTask)
    let appStatesInReverse = remaining.reversed().map(\.context.appState)
    let afterExit = session.hooks.onAfterEventLoopExit
    MainThreadAwaiter.wait {
      // A ready callback may be waiting for service shutdown, even after cancellation.
      await afterExit?()
      await callbackTask?.value
      for task in workerTasks {
        await task.value
      }
      for appState in appStatesInReverse {
        await appState.clearWakeAndDetachSurface()
      }
    }

    for slot in remaining.reversed() {
      slot.context.displayLinkPacer.invalidate()
      slot.context.nativeSurfaceReconciler.destroyAll()
      slot.context.a11yBridge?.teardown(recording: session.statsStore)
    }
    for slot in remaining.reversed() {
      if slot.isTextInputActive {
        slot.context.host.stopTextInput()
      }
      slot.context.host.close()
    }
  }
}
