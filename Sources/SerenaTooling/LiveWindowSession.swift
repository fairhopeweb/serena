public import Logging
public import SerenaA11y
internal import SerenaGPU
public import SerenaHost
public import SerenaInspector
internal import SerenaLayout
public import SerenaUI
public import ServiceLifecycle
private import UnixSignals

/// Interactive desktop window loop hosting `LiveWindowHost` on OS Thread 0 (`@MainActor`),
/// reactive view/layout commits on `@AppActor`, WebGPU presentation on `@RenderActor`, and
/// optional concurrent `InspectorServer` + `HotTokenWatcherService` inside `ServiceGroup`.
public enum LiveWindowSession {
  public typealias WindowFactory = @MainActor (WindowConfig) throws -> any LiveWindowHost
  public typealias ReadyCallback = @Sendable (LiveWindowController, String?) async throws -> Void

  internal struct LoopCounters {
    var framesPresented: Int = 0
    var idleWaits: Int = 0
    var eventsDispatched: Int = 0
    var a11yUpdatesSubmitted = 0
    var a11yActionsDispatched = 0
    var reconfigureRetryCount: Int = 0
    var pendingReconfigureRetry: Bool = false
  }

  internal struct ShellSyncState {
    var isTextInputActive: Bool = false
    var lastTextInputRect: LayoutRect?
    var lastCursorStyle: CursorStyle = .default
  }

  internal struct BackgroundRuntime: Sendable {
    let serviceGroup: ServiceGroup
    let inspectorServer: InspectorServer?
    let groupTask: Task<Void, any Error>
  }

  internal struct LoopContext: Sendable {
    let window: any LiveWindowHost
    let driver: any LiveAppHostDriver
    let config: LiveWindowConfig
    let usedHardwareSurface: Bool
    let controller: LiveWindowController
    let redrawFlag: LiveRedrawFlag
    let a11yBridge: LiveAccessibilityBridge?
    let elapsedSeconds: @Sendable () -> Double
    let logger: Logger
  }

  /// Opens a live desktop window on OS Thread 0, runs the zero-CPU idle + smooth animation loop,
  /// and tears down services, GPU swapchain surface, and OS window in strict reverse order.
  @UIActor
  public static func run<Root: View>(
    config: LiveWindowConfig = LiveWindowConfig(),
    knobs: InspectorKnobStore = InspectorKnobStore(),
    controller: LiveWindowController = LiveWindowController(),
    logger: Logger = Logger(label: "serena.window"),
    windowFactory: WindowFactory? = nil,
    accessKitDriver: AccessKitLiveDriver? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    onReady: ReadyCallback? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) async throws -> LiveWindowStats {
    let window = try await openWindowOnMainActor(config: config, windowFactory: windowFactory)
    let initialState = window.windowState
    let safeLogicalW = Self.sanitizeDimension(initialState.width, fallback: config.width)
    let safeLogicalH = Self.sanitizeDimension(initialState.height, fallback: config.height)
    let wakeHandle = window.wakeHandle
    controller.attachWakeHandle(wakeHandle)
    let driver = await Self.startAppHostDriver(
      width: safeLogicalW,
      height: safeLogicalH,
      scale: initialState.scaleFactor,
      config: config,
      knobs: knobs,
      clipboard: window.clipboard,
      wakeHandle: wakeHandle,
      makeRoot: makeRoot
    )

    // Hand off completely to `@MainActor` (OS Thread 0), releasing `@AppActor` for concurrent
    // inspector RPCs, hot-token reloads, and reactive commits during the window lifetime.
    return try await runMainActorSession(
      window: window,
      driver: driver,
      config: config,
      controller: controller,
      accessKitDriver: accessKitDriver,
      logger: logger,
      onInspectorReady: onInspectorReady,
      onReady: onReady
    )
  }

  @UIActor
  internal static func startAppHostDriver<Root: View>(
    width: Int,
    height: Int,
    scale: Float,
    config: LiveWindowConfig,
    knobs: InspectorKnobStore,
    clipboard: any ClipboardStore,
    wakeHandle: any WindowWakeHandle,
    makeRoot: @escaping @UIActor () -> Root
  ) async -> any LiveAppHostDriver {
    let appHost = await SerenaAppHost.start(
      root: makeRoot(),
      width: width,
      height: height,
      scale: scale,
      theme: config.theme,
      reducedMotion: config.reducedMotion,
      preferNativeWebGPU: config.preferNativeWebGPU,
      traceLaunch: config.traceLaunch,
      traceHz: config.traceHz
    )
    appHost.clipboard = clipboard
    appHost.setOnWakeNeeded {
      wakeHandle.wake()
    }
    let adapter: AppHostInspectorAdapter<Root>? =
      config.inspectorSocketPath != nil
      ? AppHostInspectorAdapter(host: appHost, knobs: knobs)
      : nil
    return LiveAppHostDriverBox(host: appHost, adapter: adapter)
  }
}

extension LiveWindowSession {
  internal static func makeWindowConfig(from config: LiveWindowConfig) -> WindowConfig {
    WindowConfig(
      title: config.title,
      width: Float(config.width),
      height: Float(config.height),
      scaleFactor: config.scale,
      visible: config.visible
    )
  }

  internal static func makeLoopContext(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    config: LiveWindowConfig,
    usedHardwareSurface: Bool,
    controller: LiveWindowController,
    accessKitDriver: AccessKitLiveDriver?,
    logger: Logger
  ) -> LoopContext {
    let redrawFlag = LiveRedrawFlag()
    let a11yBridge: LiveAccessibilityBridge? =
      config.enableAccessibility
      ? LiveAccessibilityBridge(
        driver: accessKitDriver ?? AccessKitLiveDriver(),
        ownsDriver: accessKitDriver == nil,
        wakeHandle: window.wakeHandle
      )
      : nil
    let clock = ContinuousClock()
    let startInstant = clock.now
    let elapsedSeconds: @Sendable () -> Double = {
      Self.elapsedSeconds(since: startInstant, clock: clock)
    }
    return LoopContext(
      window: window,
      driver: driver,
      config: config,
      usedHardwareSurface: usedHardwareSurface,
      controller: controller,
      redrawFlag: redrawFlag,
      a11yBridge: a11yBridge,
      elapsedSeconds: elapsedSeconds,
      logger: logger
    )
  }

  @MainActor
  internal static func openWindowOnMainActor(
    config: LiveWindowConfig,
    windowFactory: WindowFactory?
  ) throws -> any LiveWindowHost {
    let windowConfig = Self.makeWindowConfig(from: config)
    if let windowFactory {
      return try windowFactory(windowConfig)
    }
    return try SDL3WindowHost(
      config: windowConfig,
      visible: config.visible,
      videoDriverOverride: config.videoDriverOverride
    )
  }

  @MainActor
  internal static func runMainActorSession(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    config: LiveWindowConfig,
    controller: LiveWindowController,
    accessKitDriver: AccessKitLiveDriver?,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?
  ) async throws -> LiveWindowStats {
    let usedSurface = await attachSurfaceIfSupported(
      window: window,
      driver: driver,
      presentMode: config.presentMode,
      logger: logger
    )
    let callbackErrorBox = LiveErrorBox()
    let context = Self.makeLoopContext(
      window: window,
      driver: driver,
      config: config,
      usedHardwareSurface: usedSurface,
      controller: controller,
      accessKitDriver: accessKitDriver,
      logger: logger
    )
    return try await driveLifecycle(
      context: context,
      wakeHandle: window.wakeHandle,
      callbackErrorBox: callbackErrorBox,
      onInspectorReady: onInspectorReady,
      onReady: onReady
    )
  }

  @MainActor
  internal static func driveLifecycle(
    context: LoopContext,
    wakeHandle: any WindowWakeHandle,
    callbackErrorBox: LiveErrorBox,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?
  ) async throws -> LiveWindowStats {
    var counters = LoopCounters()
    var shellSync = ShellSyncState()
    var background: BackgroundRuntime?
    var callbackTask: Task<Void, Never>?
    var primaryError: (any Error)?

    do {
      let closedDuringBootstrap = try await bootstrapInitialFrame(
        context: context, counters: &counters, shellSync: &shellSync
      )
      if !closedDuringBootstrap
        && !shouldStop(context: context, framesPresented: counters.framesPresented)
      {
        background = try await startBackgroundServicesIfNeeded(
          context: context,
          wakeHandle: wakeHandle,
          hasExternalCallbacks: onReady != nil || onInspectorReady != nil
        )
        if !shouldStop(context: context, framesPresented: counters.framesPresented) {
          callbackTask = launchReadyCallbackIfNeeded(
            controller: context.controller,
            inspectorSocketPath: context.config.inspectorSocketPath,
            background: background,
            onInspectorReady: onInspectorReady,
            onReady: onReady,
            errorBox: callbackErrorBox
          )
          try await withTaskCancellationHandler {
            try await runEventLoop(context: context, counters: &counters, shellSync: &shellSync)
          } onCancel: {
            context.controller.requestStop()
          }
        }
      }
    } catch {
      primaryError = error
    }

    let teardownError = await performOrderedTeardown(
      background: background,
      callbackTask: callbackTask,
      callbackErrorBox: callbackErrorBox,
      driver: context.driver,
      controller: context.controller,
      a11yBridge: context.a11yBridge,
      window: context.window,
      isTextInputActive: shellSync.isTextInputActive
    )
    if let error = primaryError ?? callbackErrorBox.take() ?? teardownError {
      throw error
    }
    return Self.makeStats(context: context, counters: counters)
  }

  @MainActor
  private static func bootstrapInitialFrame(
    context: LoopContext,
    counters: inout LoopCounters,
    shellSync: inout ShellSyncState
  ) async throws -> Bool {
    let initialEvents = context.window.pollEvents()
    var closedDuringBootstrap = false
    if !initialEvents.isEmpty {
      counters.eventsDispatched += initialEvents.count
      let outcome = try await context.driver.dispatchBatch(
        initialEvents,
        elapsedSeconds: context.elapsedSeconds
      )
      if outcome.surfaceResized && context.usedHardwareSurface {
        await resizeSurfaceIfValid(context: context)
      }
      closedDuringBootstrap = outcome.closeRequested
    }
    if !closedDuringBootstrap
      && !shouldStop(context: context, framesPresented: counters.framesPresented)
    {
      let ws = context.window.windowState
      if ws.pixelWidth >= 1 && ws.pixelHeight >= 1 {
        try await presentOneFrame(
          context: context,
          timestamp: context.elapsedSeconds(),
          counters: &counters
        )
        if !shouldStop(context: context, framesPresented: counters.framesPresented) {
          await Self.drainAccessibilityActions(context: context, counters: &counters)
        }
      }
      await syncShellControls(
        window: context.window,
        driver: context.driver,
        state: &shellSync
      )
    }
    return closedDuringBootstrap
  }

  internal static func sanitizeDimension(_ value: Float, fallback: Int) -> Int {
    guard value.isFinite else {
      return min(max(fallback, 1), 16_384)
    }
    let rounded = value.rounded()
    if rounded <= 1.0 { return 1 }
    if rounded >= 16_384.0 { return 16_384 }
    return Int(rounded)
  }

  internal static func elapsedSeconds(
    since start: ContinuousClock.Instant,
    clock: ContinuousClock
  ) -> Double {
    let duration = start.duration(to: clock.now)
    let components = duration.components
    let seconds = Double(components.seconds) + Double(components.attoseconds) * 1e-18
    return seconds.isFinite ? max(seconds, 0.0) : 0.0
  }

  internal static func extractNativeSurfaceOrLog(
    window: any LiveWindowHost,
    logger: Logger
  ) -> NativeSurfaceDescriptor? {
    do {
      return try window.extractNativeSurface()
    } catch let hostError as SDL3HostError {
      if case .unsupportedVideoDriver(let driverName) = hostError {
        logger.debug("Video driver '\(driverName)' has no native WebGPU surface; running offscreen")
        return nil
      }
      logger.warning("Native surface extraction failed; running offscreen: \(hostError)")
      return nil
    } catch {
      logger.warning("Native surface extraction failed; running offscreen: \(error)")
      return nil
    }
  }

  @MainActor
  private static func attachSurfaceIfSupported(
    window: any LiveWindowHost,
    driver: any LiveAppHostDriver,
    presentMode: SurfacePresentMode,
    logger: Logger
  ) async -> Bool {
    guard await driver.isUsingHardwareGPU() else {
      return false
    }
    guard let descriptor = Self.extractNativeSurfaceOrLog(window: window, logger: logger) else {
      return false
    }

    let ws = window.windowState
    do {
      try await driver.attachWindowSurface(
        descriptor,
        width: max(ws.pixelWidth, 1),
        height: max(ws.pixelHeight, 1),
        presentMode: presentMode
      )
      return true
    } catch {
      logger.warning("Swapchain attach failed; running offscreen: \(error)")
      return false
    }
  }
}

extension LiveWindowSession {
  internal static func startBackgroundServicesIfNeeded(
    context: LoopContext,
    wakeHandle: any WindowWakeHandle,
    hasExternalCallbacks: Bool
  ) async throws -> BackgroundRuntime? {
    var services: [any Service] = []
    var inspectorServer: InspectorServer?

    if let socketPath = context.config.inspectorSocketPath,
      let baseTarget = context.driver.inspectorTarget
    {
      let driver = context.driver
      let elapsedSeconds = context.elapsedSeconds
      let wrappedTarget = WakeForwardingInspectorTarget(
        wrapped: baseTarget,
        wakeHandle: wakeHandle,
        redrawFlag: context.redrawFlag,
        prepareCapturePNG: {
          try await driver.renderOffscreenSnapshotIfSurfaceAttached(at: elapsedSeconds())
        },
        hasUnobservedCommit: {
          await driver.hasUnobservedCommit()
        }
      )
      let server = InspectorServer(
        transport: .unixDomainSocket(path: socketPath),
        target: wrappedTarget,
        logger: context.logger
      )
      inspectorServer = server
      services.append(server)
    }

    if let hotTokensPath = context.config.hotTokensPath {
      let loader = TokenPatchLoader(path: hotTokensPath)
      let baseTheme = context.config.baseTheme ?? context.config.theme
      let driver = context.driver
      let redrawFlag = context.redrawFlag
      let watcher = HotTokenWatcherService(tokenPath: hotTokensPath, logger: context.logger) {
        if try await driver.applyHotTokens(loader: loader, baseTheme: baseTheme) {
          redrawFlag.markNeeded()
          wakeHandle.wake()
        }
      }
      services.append(watcher)
    }

    guard !services.isEmpty else { return nil }
    services.append(LiveShutdownBridgeService(controller: context.controller))

    let serviceGroup = ServiceGroup(
      services: services,
      gracefulShutdownSignals: hasExternalCallbacks ? [] : [.sigint, .sigterm],
      logger: context.logger
    )
    let groupTask = spawnServiceGroupTask(serviceGroup)
    if let inspectorServer {
      do {
        _ = try await inspectorServer.waitUntilListening()
      } catch {
        await serviceGroup.triggerGracefulShutdown()
        _ = try? await groupTask.value
        throw error
      }
    }
    return BackgroundRuntime(
      serviceGroup: serviceGroup, inspectorServer: inspectorServer, groupTask: groupTask
    )
  }

  private nonisolated static func spawnServiceGroupTask(
    _ serviceGroup: ServiceGroup
  ) -> Task<Void, any Error> {
    Task.detached(priority: .userInitiated) { try await serviceGroup.run() }
  }

  internal nonisolated static func launchReadyCallbackIfNeeded(
    controller: LiveWindowController,
    inspectorSocketPath: String?,
    background: BackgroundRuntime?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    onReady: ReadyCallback?,
    errorBox: LiveErrorBox
  ) -> Task<Void, Never>? {
    if let onInspectorReady, let server = background?.inspectorServer,
      let group = background?.serviceGroup
    {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onInspectorReady(server, group)
        } catch {
          errorBox.storeCallbackError(error)
        }
        controller.requestStop()
      }
    }
    if let onReady {
      return Task.detached(priority: .userInitiated) {
        do {
          try await onReady(controller, inspectorSocketPath)
        } catch {
          errorBox.storeCallbackError(error)
          controller.requestStop()
        }
      }
    }
    return nil
  }
}
