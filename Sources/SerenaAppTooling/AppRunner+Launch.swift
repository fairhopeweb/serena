public import Logging
private import SerenaCore
internal import SerenaDesktop
internal import SerenaHostSPI
public import SerenaInspector
internal import SerenaTesting
public import SerenaUI
internal import ServiceLifecycle

extension SerenaAppRunner {
  /// Callback invoked once live desktop windows are ready on `DesktopWindowLoop`.
  internal typealias LiveReadyCallback =
    @Sendable (DesktopAppController, [DesktopWindowHandle]) async throws -> Void

  /// Synchronously launches a multi-scene Serena application directly on OS Thread 0.
  /// For headless operations, use the asynchronous `run` entry point.
  @available(*, noasync, message: "Use SerenaAppRunner.run for async headless execution.")
  public static func launch<Root: View>(
    scenes: [AppSceneEntry<Root>],
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil
  ) throws -> AppRunResult {
    let args = try Self.parseArguments(arguments, dropExecutableName: dropExecutableName)
    return try Self.launch(
      appName: executableName,
      description: "",
      scenes: scenes,
      knobStore: knobs,
      args: args,
      logger: logger
    )
  }

  /// Synchronously launches a multi-scene Serena application using pre-parsed `CLIArgs`.
  @available(*, noasync, message: "Use SerenaAppRunner.run for async headless execution.")
  public static func launch<Root: View>(
    appName: String,
    description: String = "",
    scenes: [AppSceneEntry<Root>],
    knobStore: InspectorKnobStore = InspectorKnobStore(),
    args: CLIArgs,
    logger: Logger? = nil
  ) throws -> AppRunResult {
    if !args.showHelp && !args.listScenes {
      guard Self.computeIsLiveWindowMode(args: args, hasCustomWindowFactory: false) else {
        throw Self.headlessLaunchError
      }
      try DesktopAppLauncher.validateLaunchContext(nativeWindow: true)
    }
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
      let controller = DesktopAppController()
      let liveStats = try DesktopAppLauncher.run(controller: controller, windowFactory: nil) {
        Self.makeDesktopLaunchPlan(
          plan: plan, catalog: nil, executableName: appName, knobs: knobStore, logger: scopedLogger,
          controller: controller, onReady: nil, onInspectorReady: nil, report: { $0 })
      }
      return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
    }
  }

  /// Convenience single-scene synchronous launcher for applications with one root view.
  @available(*, noasync, message: "Use SerenaAppRunner.run for async headless execution.")
  public static func launch<Root: View>(
    sceneName: String = "main",
    description: String = "",
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) throws -> AppRunResult {
    let entry = AppSceneEntry(name: sceneName, description: description, makeRoot: makeRoot)
    return try Self.launch(
      scenes: [entry],
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      executableName: executableName,
      knobs: knobs,
      logger: logger
    )
  }

  internal static var headlessLaunchError: AppRunnerError {
    .invalidCLIArgs(.invalidArgument("Use await SerenaAppRunner.run(...) for headless execution."))
  }

  internal static func makeDesktopLaunchPlan<Root: View, Output: Sendable>(
    plan: PreparedLaunch<Root>,
    catalog: SceneCatalog?,
    executableName: String,
    knobs: InspectorKnobStore,
    logger: Logger,
    controller: DesktopAppController,
    onReady: LiveReadyCallback?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    report: @escaping @Sendable (DesktopWindowStats) async -> Output
  ) -> DesktopLaunchPlan<Output> {
    let services = LiveToolingServicesBox()
    let title = plan.args.title ?? plan.selected.defaultTitle ?? executableName
    let sceneOverrides: (@Sendable (inout EnvironmentValues) -> Void)?
    if catalog == nil {
      sceneOverrides = plan.effectiveApplyEnvironment
    } else if let theme = plan.pinThemeOverride {
      sceneOverrides = { env in
        env.theme = theme
        env.colorScheme = theme.colorScheme
      }
    } else {
      sceneOverrides = nil
    }
    let hooks = Self.makeDesktopLoopHooks(
      plan: plan,
      title: catalog == nil ? title : plan.args.title,
      initialTheme: catalog == nil ? plan.effectiveTheme : plan.pinThemeOverride,
      applyEnvironment: sceneOverrides,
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
    let launchCatalog =
      catalog
      ?? DesktopAppLauncher.singleWindowCatalog(
        id: plan.selected.name, title: title, width: plan.effectiveWidth,
        height: plan.effectiveHeight, hooks: hooks, makeRoot: plan.selected.makeRoot)
    return DesktopLaunchPlan(
      catalog: launchCatalog, hooks: hooks, onWindowsReady: onWindowsReady, report: report)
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

    let events =
      try args.fixture?.events ?? args.scriptPath.map { try ScriptReplay.parseFile(at: $0) }
    if let events {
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
    var snapshots: (tree: String?, trace: String?) = (nil, nil)
    if args.fixture != nil {
      snapshots = try await session.fixtureSnapshots(
        includeTree: args.treePath != nil, includeTrace: args.tracePath != nil
      )
    }
    if let treePath = args.treePath {
      let tree: String
      if let projected = snapshots.tree {
        tree = projected
      } else {
        tree = try await session.treeJSON(includeProvenance: true, includeBounds: true)
      }
      try POSIXFileIO.writeUTF8(tree, to: treePath)
      writtenFiles.append(treePath)
    }
    if let tracePath = args.tracePath {
      let jsonl: String
      if let projected = snapshots.trace {
        jsonl = projected
      } else {
        jsonl = await session.host.exportTraceJSONL()
      }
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
