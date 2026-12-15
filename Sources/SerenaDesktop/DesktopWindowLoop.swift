internal import SerenaA11y
internal import SerenaCore
internal import SerenaHost
internal import SerenaHostSPI
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

/// Slim OS Thread-0 multi-window desktop loop coordinating per-window `LiveWindowHost` event
/// pumping, decoupled `@AppActor` `SerenaAppHost<AnyView>` lanes, and shared `@RenderActor`
/// swapchain presentation with zero polling timers and strict reverse teardown.
internal enum DesktopWindowLoop {
  internal struct OpenedHostEntry: Sendable {
    let descriptor: WindowSceneDescriptor
    let windowID: String
    let host: any LiveWindowHost
  }

  internal struct SessionState: Sendable {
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
    makeApp: @escaping @AppActor () async throws -> A,
    options: DesktopLaunchOptions,
    hooks: DesktopLoopHooks = DesktopLoopHooks(),
    controller: DesktopAppController,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    accessKitDriverFactory: (@Sendable () -> AccessKitLiveDriver?)?,
    onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    try DesktopAppLauncher.run(
      options: options, controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory
    ) {
      let resolved = try await ResolvedApp(makeApp)
      return DesktopLaunchPlan(
        catalog: resolved.catalog, hooks: hooks, onWindowsReady: onWindowsReady
      ) { stats in
        withExtendedLifetime(resolved) { stats }
      }
    }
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
    try DesktopAppLauncher.run(
      options: options, controller: controller, windowFactory: windowFactory,
      accessKitDriverFactory: accessKitDriverFactory
    ) {
      DesktopLaunchPlan(catalog: catalog, hooks: hooks, onWindowsReady: onWindowsReady) { $0 }
    }
  }
}

// MARK: - Startup & Multi-Window Pump Loop

extension DesktopWindowLoop {
  /// A scene factory need not capture the non-Sendable application that owns its state.
  @AppActor
  private final class ResolvedApp<A: App> {
    private let app: A
    nonisolated let catalog: SceneCatalog

    init(_ makeApp: @AppActor () async throws -> A) async throws {
      let app = try await makeApp()
      self.app = app
      self.catalog = AppSceneCatalog.resolve(app)
    }
  }

  internal static func prepareSingleWindowSlot(
    descriptor: WindowSceneDescriptor,
    windowID: String,
    host: any LiveWindowHost,
    makeRootOverride: (@AppActor () -> AnyView)?,
    session: SessionState,
    complete: @escaping @Sendable (DesktopWindowContext, Bool) -> Void
  ) {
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
    let application = DesktopWindowApplication(
      session: session, descriptor: descriptor, controls: shellControls)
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
    shellServices.feedback.observeTaskbar(on: host)
    let hooks = session.hooks
    let monitor = SystemDisplayMonitor.install(driver: host.videoDriverName) {
      appChannel.pushEvents([$0])
    }
    let a11yBridge = Self.makeAccessibilityBridge(
      enableAccessibility: session.options.enableAccessibility,
      driverFactory: session.accessKitDriverFactory,
      appChannel: appChannel
    )
    let windowBridge = DesktopWindowBridge(
      geometry: host.windowGeometry(), wake: session.activeWakeProxy,
      onResignKey: descriptor.onResignKey)
    let clipboard = host.clipboard
    Task(priority: .userInitiated) {
      let (appState, isHardware) = await Self.startWindowAppState(
        descriptor: descriptor, width: width, height: height, safeAreaInsets: ws.safeAreaInsets,
        scale: ws.scaleFactor, preferNativeWebGPU: preferNativeWebGPU, clipboard: clipboard,
        drops: drops, displayOptions: monitor?.initial ?? .init(),
        systemTheme: monitor.map { $0.theme ?? ws.theme }, wake: session.activeWakeProxy,
        application: application, openWindowAction: openWindowAction, windowBridge: windowBridge,
        panelController: panelController,
        togglePanelAction: togglePanelAction, globalShortcuts: globalShortcuts,
        displayRefreshHz: displayRefreshHz, shellServices: shellServices,
        nativeSurfaceReconciler: nativeSurfaceReconciler,
        parentWindow: window, makeRootOverride: makeRootOverride,
        hooks: hooks, appChannel: appChannel, renderChannel: renderChannel
      )

      let context = DesktopWindowContext(
        displayMonitor: monitor, windowID: windowID, descriptor: descriptor, host: host,
        appState: appState,
        shellControls: shellControls, appChannel: appChannel, renderChannel: renderChannel,
        a11yBridge: a11yBridge, nativeSurfaceReconciler: nativeSurfaceReconciler,
        controller: session.controller, statsStore: session.statsStore, options: session.options,
        displayLinkPacer: pacer, elapsedSeconds: session.elapsedSeconds
      )
      complete(context, isHardware)
    }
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

}

// MARK: - Native Event Pump

extension DesktopLifecycle {
  struct PumpTarget {
    let windowID: String
    let host: any LiveWindowHost
  }

  var idleWakeHandle: any WindowWakeHandle {
    #if os(macOS)
      if nativeSession { return MacCocoaDaemonWakeHandle() }
    #endif
    return gate
  }

  /// SDL owns the process queue while any native host is open. Only an active window
  /// may forward events to a worker. Before the first window, Cocoa owns the top-level wait.
  var pumpTarget: PumpTarget? {
    if let primary = activeSlots.first?.context,
      machine.state.isLive || primary.host is SDL3WindowHost
    {
      return PumpTarget(windowID: primary.windowID, host: primary.host)
    }
    if let opening, opening.host is SDL3WindowHost, opening.host.windowState.isOpen {
      return PumpTarget(windowID: opening.windowID, host: opening.host)
    }
    if let context = closing.first?.context ?? draining.first?.context,
      context.host is SDL3WindowHost, context.host.windowState.isOpen
    {
      return PumpTarget(windowID: context.windowID, host: context.host)
    }
    return nil
  }

  /// Only window state and close signals are meaningful before the first layout. Keep
  /// user input in arrival order ahead of events that arrive during surface attachment.
  func bootstrapEvents(for context: DesktopWindowContext) -> [HostEvent] {
    let host = context.host
    var events = stagedEvents.removeValue(forKey: context.windowID) ?? []
    events += activeSlots.isEmpty ? host.pollEvents() : DesktopWindowLoop.drainPeerEvents(host)
    observeQuit(host)
    var startup: [HostEvent] = []
    for event in events {
      switch event {
      case .resize, .scaleChange, .liveResizeChange, .focusChange, .themeChange,
        .accessibilityDisplayChange, .safeAreaChange, .scenePhaseChange, .closeRequested:
        startup.append(event)
      default:
        stagedEvents[context.windowID, default: []].append(event)
      }
    }
    return startup
  }

  private func observeQuit(_ host: any LiveWindowHost) {
    guard !controller.isStopRequested, (host as? SDL3WindowHost)?.isQuitRequested == true else {
      return
    }
    controller.requestStop()
  }

  func waitForEvents(_ primary: PumpTarget?) {
    var timeout: Int32 = -1
    if let session, machine.state.isLive || startup != nil, !controller.isStopRequested {
      guard let remaining = DesktopWindowLoop.resolveWaitTimeout(session: session) else {
        controller.requestStop()
        return
      }
      timeout = remaining
      if machine.state.isLive
        && (DesktopWindowLoop.hasBufferedEvents(in: activeSlots)
          || activeSlots.contains { $0.context.appState.windowBridge.hasPending }
          || (!activeSlots.isEmpty && session.daemon.shellServices.hasPendingOpenURLs)
          || (machine.state == .available(.active)
            && (session.openWindowQueue.hasPending || session.daemon.panelQueue.hasPending)))
      {
        timeout = 0
      }
    }
    if commands.hasPending { timeout = 0 }
    if timeout < 0 || timeout > 8,
      activeSlots.contains(where: { $0.context.host.hasActiveOverlayFade })
    {
      timeout = 8
    }
    if machine.state == .available(.active), timeout != 0 {
      session?.statsStore.incrementIdleWaits()
    }
    guard let primary else {
      guard timeout != 0 else { return }
      #if os(macOS)
        if nativeSession {
          DesktopAppRunLoop.waitAppEvents(timeoutMilliseconds: timeout)
          return
        }
      #endif
      gate.wait(timeoutMilliseconds: timeout)
      return
    }

    let events = primary.host.waitEvents(timeoutMilliseconds: timeout)
    observeQuit(primary.host)
    guard machine.state.isLive, let first = activeSlots.first,
      first.context.windowID == primary.windowID
    else {
      if !events.isEmpty,
        opening?.windowID == primary.windowID
          || activeSlots.first?.context.windowID == primary.windowID
      {
        stagedEvents[primary.windowID, default: []].append(contentsOf: events)
      }
      return
    }
    for index in activeSlots.indices {
      let context = activeSlots[index].context
      guard !context.shouldStop else { continue }
      let batch = index == 0 ? events : DesktopWindowLoop.drainPeerEvents(context.host)
      DesktopWindowLoop.forwardPumpedEventsAndState(events: batch, slot: &activeSlots[index])
    }
  }

}
