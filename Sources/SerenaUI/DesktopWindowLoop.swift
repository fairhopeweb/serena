internal import SerenaA11y
internal import SerenaGPU
internal import SerenaHost
internal import SerenaRuntime
private import Synchronization

/// Slim OS Thread-0 multi-window desktop loop coordinating per-window `LiveWindowHost` event
/// pumping, decoupled `@AppActor` `SerenaAppHost<AnyView>` lanes, and shared `@RenderActor`
/// swapchain presentation with zero polling timers and strict reverse teardown.
internal enum DesktopWindowLoop {
  private struct OpenedHostEntry {
    let descriptor: WindowSceneDescriptor
    let windowID: String
    let host: any LiveWindowHost
  }

  private final class SessionClock: Sendable {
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

  private struct SessionState {
    let options: DesktopLaunchOptions
    let controller: DesktopAppController
    let activeWakeProxy: ActiveWakeProxy
    let statsStore: DesktopSessionStatsStore
    let channelRegistry: DesktopChannelRegistry
    let workerErrorBox: DesktopErrorBox
    let callbackErrorBox: DesktopErrorBox
    let elapsedSeconds: @Sendable () -> Double
  }

  internal static func run<A: App>(
    makeApp: @escaping @AppActor () -> A,
    options: DesktopLaunchOptions,
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    try Self.validateOptions(options)

    let catalog = MainThreadAwaiter.wait {
      await Self.resolveCatalogOnAppActor(makeApp: makeApp)
    }
    let descriptors = try Self.selectWindowDescriptors(from: catalog)
    let opened = try Self.openAllHostsOnMainThread(
      descriptors: descriptors, options: options, windowFactory: windowFactory
    )

    let sessionClock = SessionClock()
    let session = SessionState(
      options: options,
      controller: controller,
      activeWakeProxy: ActiveWakeProxy(),
      statsStore: DesktopSessionStatsStore(
        windowsOpened: opened.count,
        videoDriver: opened[0].host.videoDriverName
      ),
      channelRegistry: DesktopChannelRegistry(),
      workerErrorBox: DesktopErrorBox(),
      callbackErrorBox: DesktopErrorBox(),
      elapsedSeconds: { sessionClock.elapsedSeconds() }
    )

    var (activeSlots, surfaceDescriptors) = Self.prepareWindowSlots(
      opened: opened,
      session: session,
      accessKitDriverFactory: accessKitDriverFactory
    )
    sessionClock.reset()
    var callbackTask: Task<Void, Never>?
    var primaryError: (any Error)?

    do {
      try Self.bootstrapAllSlots(
        slots: &activeSlots, surfaceDescriptors: surfaceDescriptors
      )
      Self.flushAllShellUpdates(slots: &activeSlots)
      Self.pruneClosedSlots(slots: &activeSlots, session: session)
      session.activeWakeProxy.setPrimary(activeSlots.first?.context.host.wakeHandle)
      let registry = session.channelRegistry
      session.controller.attach(wakeHandle: session.activeWakeProxy) {
        registry.finishAll()
      }
      if !Self.shouldStopGlobal(session: session) && !activeSlots.isEmpty {
        Self.startWorkerTasks(slots: &activeSlots, workerErrorBox: session.workerErrorBox)
        callbackTask = Self.launchReadyCallbackIfNeeded(
          slots: activeSlots,
          controller: session.controller,
          onWindowsReady: onWindowsReady,
          callbackErrorBox: session.callbackErrorBox
        )
        Self.runMultiWindowPumpLoop(slots: &activeSlots, session: session)
      }
    } catch {
      primaryError = error
    }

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
  @AppActor
  private static func resolveCatalogOnAppActor<A: App>(
    makeApp: @escaping @AppActor () -> A
  ) -> SceneCatalog {
    AppSceneCatalog.resolve(makeApp())
  }

  private static func openAllHostsOnMainThread(
    descriptors: [WindowSceneDescriptor],
    options: DesktopLaunchOptions,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?
  ) throws -> [OpenedHostEntry] {
    var opened: [OpenedHostEntry] = []
    opened.reserveCapacity(descriptors.count)
    var usedIDs: Set<String> = []
    do {
      for descriptor in descriptors {
        let uniqueID = Self.allocateUniqueWindowID(descriptor.id, used: &usedIDs)
        let width = Self.sanitizeDimension(Float(descriptor.width), fallback: 1280)
        let height = Self.sanitizeDimension(Float(descriptor.height), fallback: 800)
        let windowConfig = WindowConfig(
          title: descriptor.title,
          width: Float(width),
          height: Float(height),
          scaleFactor: 1.0,
          visible: options.visible
        )
        let host: any LiveWindowHost
        if let windowFactory {
          host = try windowFactory(windowConfig)
        } else {
          host = try SDL3WindowHost(
            config: windowConfig,
            visible: options.visible,
            videoDriverOverride: options.videoDriverOverride
          )
        }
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

  private static func prepareWindowSlots(
    opened: [OpenedHostEntry],
    session: SessionState,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?
  ) -> ([DesktopWindowSlot], [NativeSurfaceDescriptor?]) {
    var slots: [DesktopWindowSlot] = []
    var surfaceDescriptors: [NativeSurfaceDescriptor?] = []
    slots.reserveCapacity(opened.count)
    surfaceDescriptors.reserveCapacity(opened.count)

    for entry in opened {
      let ws = entry.host.windowState
      let width = Self.sanitizeDimension(ws.width, fallback: entry.descriptor.width)
      let height = Self.sanitizeDimension(ws.height, fallback: entry.descriptor.height)
      let appChannel = DesktopAppWorkChannel()
      let renderChannel = DesktopRenderSignalChannel()
      let shellControls = DesktopShellControlStore(
        initialWindowState: ws, wakeHandle: session.activeWakeProxy
      )
      let clipboard = entry.host.clipboard
      let descriptor = entry.descriptor
      let preferNativeWebGPU = session.options.preferNativeWebGPU
      let (appState, isHardware) = MainThreadAwaiter.wait {
        await Self.startWindowAppState(
          descriptor: descriptor,
          width: width,
          height: height,
          scale: ws.scaleFactor,
          preferNativeWebGPU: preferNativeWebGPU,
          clipboard: clipboard,
          appChannel: appChannel,
          renderChannel: renderChannel
        )
      }
      let surfaceDescriptor: NativeSurfaceDescriptor? =
        isHardware ? Self.extractNativeSurfaceOrNil(window: entry.host) : nil
      let a11yBridge = Self.makeAccessibilityBridge(
        enableAccessibility: session.options.enableAccessibility,
        driverFactory: accessKitDriverFactory,
        appChannel: appChannel
      )
      session.channelRegistry.register(
        windowID: entry.windowID, appChannel: appChannel, renderChannel: renderChannel
      )
      let context = DesktopWindowContext(
        windowID: entry.windowID,
        descriptor: descriptor,
        host: entry.host,
        appState: appState,
        shellControls: shellControls,
        appChannel: appChannel,
        renderChannel: renderChannel,
        a11yBridge: a11yBridge,
        controller: session.controller,
        statsStore: session.statsStore,
        options: session.options,
        elapsedSeconds: session.elapsedSeconds
      )
      slots.append(DesktopWindowSlot(context: context))
      surfaceDescriptors.append(surfaceDescriptor)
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

  private static func bootstrapAllSlots(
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
  }

  private static func pruneClosedSlots(
    slots: inout [DesktopWindowSlot],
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
    Self.closeSlots(at: closingIndices, from: &slots, session: session)
  }

  private static func closeSlots(
    at closingIndices: [Int],
    from slots: inout [DesktopWindowSlot],
    session: SessionState
  ) {
    guard !closingIndices.isEmpty else { return }
    var closingSlots: [DesktopWindowSlot] = []
    closingSlots.reserveCapacity(closingIndices.count)
    for index in closingIndices.reversed() {
      closingSlots.append(slots.remove(at: index))
    }
    session.activeWakeProxy.setPrimary(slots.first?.context.host.wakeHandle)
    for closing in closingSlots {
      Self.closeIndividualWindow(slot: closing, session: session)
      session.controller.clearCloseRequest(for: closing.context.windowID)
    }
  }

  private static func startWorkerTasks(
    slots: inout [DesktopWindowSlot],
    workerErrorBox: DesktopErrorBox
  ) {
    for index in slots.indices {
      let context = slots[index].context
      guard !context.shellControls.isCloseRequested && context.host.windowState.isOpen else {
        continue
      }
      slots[index].workersTask = Task.detached(priority: .userInitiated) {
        await Self.runWindowWorkerGroup(context: context, workerErrorBox: workerErrorBox)
      }
    }
  }

  private static func launchReadyCallbackIfNeeded(
    slots: [DesktopWindowSlot],
    controller: DesktopAppController,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?,
    callbackErrorBox: DesktopErrorBox
  ) -> Task<Void, Never>? {
    guard let onWindowsReady else { return nil }
    let handles = slots.map { $0.context.makeHandle() }
    return Task.detached(priority: .userInitiated) {
      do {
        try await onWindowsReady(handles)
      } catch {
        callbackErrorBox.storeError(error)
        controller.requestStop()
      }
    }
  }

  private static func runMultiWindowPumpLoop(
    slots: inout [DesktopWindowSlot],
    session: SessionState
  ) {
    while !slots.isEmpty && !Self.shouldStopGlobal(session: session) {
      var closingIndices: [Int] = []
      for index in slots.indices {
        let snapshot = Self.applyPendingShellUpdates(slot: &slots[index])
        let ctx = slots[index].context
        if snapshot.isCloseRequested || !ctx.host.windowState.isOpen
          || session.controller.isCloseRequested(for: ctx.windowID)
        {
          closingIndices.append(index)
          continue
        }
        Self.forwardPendingReconfigureIfNeeded(snapshot: snapshot, context: ctx)
      }

      if !closingIndices.isEmpty {
        Self.closeSlots(at: closingIndices, from: &slots, session: session)
        if slots.isEmpty || Self.shouldStopGlobal(session: session) {
          break
        }
        continue
      }

      guard let timeoutMs = Self.resolveWaitTimeout(session: session) else {
        session.controller.requestStop()
        break
      }

      let hasBuffered = Self.hasBufferedEvents(in: slots)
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
  private static func closeIndividualWindow(slot: DesktopWindowSlot, session: SessionState) {
    let ctx = slot.context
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
    ctx.a11yBridge?.teardown()
    if slot.shellSync.isTextInputActive {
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
    session.controller.detach()
    session.activeWakeProxy.setPrimary(nil)
    session.channelRegistry.finishAll()
    callbackTask?.cancel()

    let remaining = slots
    slots.removeAll(keepingCapacity: false)
    for slot in remaining {
      slot.context.appChannel.finish()
      slot.context.renderChannel.finish()
      slot.workersTask?.cancel()
    }

    let workerTasks = remaining.compactMap(\.workersTask)
    let appStatesInReverse = remaining.reversed().map(\.context.appState)
    MainThreadAwaiter.wait {
      if let callbackTask {
        await callbackTask.value
      }
      for task in workerTasks {
        await task.value
      }
      for appState in appStatesInReverse {
        await appState.clearWakeAndDetachSurface()
      }
    }

    for slot in remaining.reversed() {
      slot.context.a11yBridge?.teardown()
    }
    for slot in remaining.reversed() {
      if slot.shellSync.isTextInputActive {
        slot.context.host.stopTextInput()
      }
      slot.context.host.close()
    }
  }

  private static func shouldStopGlobal(session: SessionState) -> Bool {
    if session.controller.isStopRequested {
      return true
    }
    if let maxFrames = session.options.maxFrames,
      session.statsStore.framesPresented >= maxFrames
    {
      return true
    }
    if let maxDuration = session.options.maxDurationSeconds,
      session.elapsedSeconds() >= maxDuration
    {
      return true
    }
    return false
  }

  private static func resolveWaitTimeout(session: SessionState) -> Int32? {
    guard let maxDuration = session.options.maxDurationSeconds else { return -1 }
    let remaining = maxDuration - session.elapsedSeconds()
    guard remaining > 0 else { return nil }
    let rawMillis = (remaining * 1000.0).rounded(.up)
    if !rawMillis.isFinite || rawMillis >= Double(Int32.max) {
      return Int32.max
    }
    return Int32(max(rawMillis, 1.0))
  }
}
