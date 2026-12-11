public import Logging
private import SerenaCore
package import SerenaDesktop
package import SerenaHost
public import SerenaInspector
private import SerenaRuntime
internal import SerenaTesting
public import SerenaUI
public import ServiceLifecycle

private actor DedicatedLiveWindowExecutor {
  nonisolated let executor: DedicatedThreadExecutor

  init(name: String) {
    self.executor = DedicatedThreadExecutor(name: name)
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func run<T: Sendable>(_ work: @Sendable () throws -> T) throws -> T {
    try work()
  }
}

extension SerenaAppRunner {
  /// Callback invoked once live desktop windows are ready on `DesktopWindowLoop`.
  package typealias LiveReadyCallback =
    @Sendable (DesktopAppController, [DesktopWindowHandle]) async throws -> Void

  /// Executes a one-shot asynchronous startup step off Thread 0 before synchronous app launch.
  package static func runStartupStep<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
    MainThreadAwaiter.wait(operation)
  }

  /// Synchronously launches a multi-scene Serena application directly on OS Thread 0.
  public static func launch<Root: View>(
    scenes: [AppSceneEntry<Root>],
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    let args = try Self.parseArguments(arguments, dropExecutableName: dropExecutableName)
    return try Self.launchWithHooks(
      appName: executableName,
      description: "",
      scenes: scenes,
      knobStore: knobs,
      args: args,
      logger: logger,
      windowFactory: nil,
      controller: DesktopAppController(),
      onReady: nil,
      onInspectorReady: onInspectorReady
    )
  }

  /// Synchronously launches a multi-scene Serena application using pre-parsed `CLIArgs`.
  public static func launch<Root: View>(
    appName: String,
    description: String = "",
    scenes: [AppSceneEntry<Root>],
    knobStore: InspectorKnobStore = InspectorKnobStore(),
    args: CLIArgs,
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    try Self.launchWithHooks(
      appName: appName,
      description: description,
      scenes: scenes,
      knobStore: knobStore,
      args: args,
      logger: logger,
      windowFactory: nil,
      controller: DesktopAppController(),
      onReady: nil,
      onInspectorReady: onInspectorReady
    )
  }

  /// Convenience single-scene synchronous launcher for applications with one root view.
  public static func launch<Root: View>(
    sceneName: String = "main",
    description: String = "",
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) throws -> AppRunResult {
    let entry = AppSceneEntry(name: sceneName, description: description, makeRoot: makeRoot)
    return try Self.launch(
      scenes: [entry],
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      executableName: executableName,
      knobs: knobs,
      logger: logger,
      onInspectorReady: onInspectorReady
    )
  }

  package static func launchWithHooks<Root: View>(
    scenes: [AppSceneEntry<Root>],
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: DesktopAppController = DesktopAppController(),
    onReady: LiveReadyCallback? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    let args = try Self.parseArguments(arguments, dropExecutableName: dropExecutableName)
    return try Self.launchWithHooks(
      appName: executableName,
      description: "",
      scenes: scenes,
      knobStore: knobs,
      args: args,
      logger: logger,
      windowFactory: windowFactory,
      controller: controller,
      onReady: onReady,
      onInspectorReady: onInspectorReady
    )
  }

  package static func launchWithHooks<Root: View>(
    appName: String,
    description: String = "",
    scenes: [AppSceneEntry<Root>],
    knobStore: InspectorKnobStore = InspectorKnobStore(),
    args: CLIArgs,
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: DesktopAppController = DesktopAppController(),
    onReady: LiveReadyCallback? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    switch try Self.prepareLaunch(
      scenes: scenes,
      args: args,
      executableName: appName,
      description: description
    ) {
    case .immediate(let result):
      return result
    case .ready(let plan):
      SerenaLogging.bootstrapStandardError(defaultLevel: plan.args.logLevel)
      let scopedLogger = Self.resolveRunnerLogger(
        explicit: logger,
        logLevel: plan.args.logLevel
      )
      let wantsLiveWindow = plan.args.shouldRunLiveWindow
      let canOpenWindow = windowFactory != nil || SDL3DynamicLoader.probe().isAvailable
      let shouldOpenLiveWindow = plan.args.forceWindow || (wantsLiveWindow && canOpenWindow)
      if shouldOpenLiveWindow {
        let liveStats = try Self.runLiveSingleWindowSync(
          plan: plan,
          executableName: appName,
          knobs: knobStore,
          logger: scopedLogger,
          windowFactory: windowFactory,
          controller: controller,
          onReady: onReady,
          onInspectorReady: onInspectorReady
        )
        return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
      }
      return try MainThreadAwaiter.waitThrowing {
        try await withLogger(scopedLogger) { activeLogger in
          try await Self.runHeadless(
            plan: plan,
            knobs: knobStore,
            logger: activeLogger,
            onInspectorReady: onInspectorReady
          )
        }
      }
    }
  }

  internal static func runLiveSingleWindowSync<Root: View>(
    plan: PreparedLaunch<Root>,
    executableName: String,
    knobs: InspectorKnobStore,
    logger: Logger,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    controller: DesktopAppController,
    onReady: LiveReadyCallback?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) throws -> DesktopWindowStats {
    let services = LiveToolingServicesBox()
    let title = plan.args.title ?? plan.selected.defaultTitle ?? executableName
    let hooks = Self.makeDesktopLoopHooks(
      plan: plan,
      title: title,
      initialTheme: plan.effectiveTheme,
      applyEnvironment: plan.effectiveApplyEnvironment,
      services: services,
      knobs: knobs,
      logger: logger,
      hasInspectorCallback: onInspectorReady != nil
    )
    let onWindowsReady: (@Sendable ([DesktopWindowHandle]) async throws -> Void)? =
      (onInspectorReady != nil || onReady != nil)
      ? { @Sendable handles in
        if let onInspectorReady {
          try await services.invokeInspectorReady(onInspectorReady)
        }
        if let onReady {
          try await onReady(controller, handles)
        }
      }
      : nil
    return try DesktopAppLauncher.runSingleWindow(
      id: plan.selected.name,
      title: title,
      width: plan.effectiveWidth,
      height: plan.effectiveHeight,
      options: DesktopLaunchOptions(),
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      onWindowsReady: onWindowsReady,
      makeRoot: plan.selected.makeRoot
    )
  }

  internal static func runLiveWindowOffActor<Root: View>(
    plan: PreparedLaunch<Root>,
    executableName: String,
    knobs: InspectorKnobStore,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws -> AppRunResult {
    let worker = DedicatedLiveWindowExecutor(name: "serena.runner.window")
    defer { worker.executor.stop() }
    let liveStats = try await worker.run {
      try Self.runLiveSingleWindowSync(
        plan: plan,
        executableName: executableName,
        knobs: knobs,
        logger: logger,
        windowFactory: nil,
        controller: DesktopAppController(),
        onReady: nil,
        onInspectorReady: onInspectorReady
      )
    }
    return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
  }

  internal static func makeDesktopLoopHooks<Root: View>(
    plan: PreparedLaunch<Root>,
    title: String?,
    initialTheme: Theme?,
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)?,
    services: LiveToolingServicesBox,
    knobs: InspectorKnobStore,
    logger: Logger,
    hasInspectorCallback: Bool
  ) -> DesktopLoopHooks {
    DesktopLoopHooks(
      initialTitle: title,
      initialSize: (width: plan.effectiveWidth, height: plan.effectiveHeight),
      initialScale: plan.args.scale != 1.0 ? plan.args.scale : nil,
      initialTheme: initialTheme,
      initialPresentMode: plan.effectivePresentMode,
      traceLaunch: plan.selected.name,
      traceHz: plan.args.fps,
      applyEnvironment: applyEnvironment,
      onBeforeEventLoopStart: { handles, controller in
        try await services.start(
          handles: handles,
          controller: controller,
          plan: plan,
          knobs: knobs,
          logger: logger,
          hasInspectorCallback: hasInspectorCallback
        )
      },
      onAfterEventLoopExit: {
        await services.shutdown()
      }
    )
  }
}

extension SerenaAppRunner {
  @UIActor
  internal static func makeSceneController<Root: View>(
    host: SerenaAppHost<Root>,
    plan: PreparedLaunch<Root>
  ) -> InspectorSceneController {
    let switcher = RunnerSceneSwitcher(
      host: host,
      scenes: plan.allScenes,
      activeName: plan.selected.name,
      args: plan.args
    )
    return InspectorSceneController(
      listScenes: { switcher.listScenes() },
      switchScene: { id in switcher.switchScene(id: id) }
    )
  }

  @UIActor
  internal static func makeTokenWatcher<Root: View>(
    loader: TokenPatchLoader,
    host: SerenaAppHost<Root>,
    baseTheme: Theme,
    logger: Logger
  ) -> HotTokenWatcherService {
    HotTokenWatcherService(tokenPath: loader.path, logger: logger) { @UIActor in
      if try loader.applyIfChanged(to: host, baseTheme: baseTheme) {
        _ = try await host.commitAndRender(recordTrace: false)
      }
    }
  }

  @UIActor
  internal static func executeHeadlessPipeline<Root: View>(
    session: HeadlessSession<Root>,
    args: CLIArgs
  ) async throws -> [String] {
    let recordTrace = args.tracePath != nil
    if recordTrace {
      await session.resetTrace(hz: args.fps)
      _ = try await session.stepFrame(at: session.clock.now.seconds, recordTrace: true)
    }

    if let scriptPath = args.scriptPath {
      let events = try ScriptReplay.parseFile(at: scriptPath)
      try await ScriptReplay.replay(events, on: session, fps: args.fps, recordTrace: recordTrace)
    }

    if let targetAt = args.atSeconds {
      let current = session.clock.now.seconds
      if targetAt > current + 1e-9 {
        _ = try await session.advance(
          by: .seconds(targetAt - current),
          fps: args.fps,
          recordTrace: recordTrace
        )
      }
    }

    if args.settle {
      _ = try await session.settle(maxFrames: 240, fps: args.fps, recordTrace: recordTrace)
    }

    return try await Self.writeOutputs(session: session, args: args)
  }

  @UIActor
  private static func writeOutputs<Root: View>(
    session: HeadlessSession<Root>,
    args: CLIArgs
  ) async throws -> [String] {
    var writtenFiles: [String] = []
    if let snapPath = args.snapPath {
      let png = try await session.snapPNG()
      try POSIXFileIO.writeBytes(png, to: snapPath)
      writtenFiles.append(snapPath)
    }
    if let treePath = args.treePath {
      let tree = try await session.treeJSON(includeProvenance: true, includeBounds: true)
      try POSIXFileIO.writeUTF8(tree, to: treePath)
      writtenFiles.append(treePath)
    }
    if let tracePath = args.tracePath {
      let jsonl = await session.host.exportTraceJSONL()
      try POSIXFileIO.writeUTF8(jsonl, to: tracePath)
      writtenFiles.append(tracePath)
    }
    if let stripPath = args.stripPath {
      let frameCount = args.frames ?? 6
      let stripPNG = try await session.captureStrip(
        frames: frameCount,
        fps: args.fps,
        columns: args.columns
      )
      try POSIXFileIO.writeBytes(stripPNG, to: stripPath)
      writtenFiles.append(stripPath)
    }
    if let videoPath = args.videoPath {
      let frameCount = args.frames ?? max(1, Int(args.fps.rounded()))
      let frames = try await session.captureFrames(count: frameCount, fps: args.fps)
      try await VideoRecorder().encode(frames: frames, fps: args.fps, outputPath: videoPath)
      writtenFiles.append(videoPath)
    }
    return writtenFiles
  }

  @concurrent
  internal static func serveInspector(
    target: any InspectorTarget,
    socketPath: String?,
    tcpHost: String? = nil,
    tcpPort: Int? = nil,
    watcher: HotTokenWatcherService?,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws {
    try await withLogger(logger) { activeLogger in
      var servers: [InspectorServer] = []
      if let socketPath {
        servers.append(
          InspectorServer(
            transport: .unixDomainSocket(path: socketPath),
            target: target,
            logger: activeLogger
          )
        )
      }
      if let tcpPort {
        servers.append(
          InspectorServer(
            transport: .loopbackTCP(host: tcpHost ?? "127.0.0.1", port: tcpPort),
            target: target,
            logger: activeLogger
          )
        )
      }
      guard let primaryServer = servers.first else { return }
      var services: [any Service] = servers
      if let watcher {
        services.append(watcher)
      }
      let shutdownSignals = onInspectorReady == nil ? ToolingLifecycleSignals.gracefulShutdown : []
      let serviceGroup = ServiceGroup(
        services: services,
        gracefulShutdownSignals: shutdownSignals
      )

      guard let onInspectorReady else {
        try await serviceGroup.run()
        return
      }

      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          try await serviceGroup.run()
        }
        var callbackError: (any Error)?
        do {
          for server in servers {
            _ = try await server.waitUntilListening()
          }
          try await onInspectorReady(primaryServer, serviceGroup)
        } catch {
          callbackError = error
        }
        await serviceGroup.triggerGracefulShutdown()
        if let callbackError {
          _ = try? await group.waitForAll()
          throw callbackError
        }
        try await group.waitForAll()
      }
    }
  }
}
