public import Logging
public import SerenaCore
private import SerenaHost
public import SerenaInspector
public import SerenaMacros
private import SerenaMotion
private import SerenaRef
internal import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle

/// Named scene factory registered with `SerenaAppRunner` for `--scene` and `--list-scenes`.
public struct AppSceneEntry<Root: View>: Sendable {
  public let name: String
  public let description: String
  public let provenance: SourceProvenance
  public let makeRoot: @UIActor () -> Root

  public init(
    name: String,
    description: String = "",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    makeRoot: @escaping @UIActor () -> Root
  ) {
    self.name = name
    self.description = description
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.makeRoot = makeRoot
  }

  /// Builds the matching `SerenaMacros.SceneDescriptor` for `SceneRegistry` discovery.
  public var descriptor: SceneDescriptor {
    SceneDescriptor(name: name, description: description, provenance: provenance)
  }
}

/// Errors thrown by `SerenaAppRunner` when resolving scenes or CLI arguments.
public enum AppRunnerError: Error, Sendable, Equatable, CustomStringConvertible {
  case noScenesRegistered
  case unknownScene(name: String, available: [String])
  case invalidCLIArgs(CLIArgsError)

  public var description: String {
    switch self {
    case .noScenesRegistered:
      return "SerenaAppRunner requires at least one registered AppSceneEntry"
    case .unknownScene(let name, let available):
      let list = available.joined(separator: ", ")
      return "Unknown scene '\(name)'. Available scenes: [\(list)]"
    case .invalidCLIArgs(let error):
      return error.description
    }
  }
}

/// Summary returned by `SerenaAppRunner.run(...)` with captured stdout text and written artifacts.
public struct AppRunResult: Sendable, Equatable {
  public let exitCode: Int32
  public let standardOutput: String
  public let sceneName: String?
  public let writtenFiles: [String]
  public let traceFrameCount: Int
  public let traceHasHitch: Bool?
  public let appliedHotTokens: Bool
  public let liveWindowStats: LiveWindowStats?

  public init(
    exitCode: Int32 = 0,
    standardOutput: String = "",
    sceneName: String? = nil,
    writtenFiles: [String] = [],
    traceFrameCount: Int = 0,
    traceHasHitch: Bool? = nil,
    appliedHotTokens: Bool = false,
    liveWindowStats: LiveWindowStats? = nil
  ) {
    self.exitCode = exitCode
    self.standardOutput = standardOutput
    self.sceneName = sceneName
    self.writtenFiles = writtenFiles
    self.traceFrameCount = traceFrameCount
    self.traceHasHitch = traceHasHitch
    self.appliedHotTokens = appliedHotTokens
    self.liveWindowStats = liveWindowStats
  }
}

/// Top-level CLI runner driving any Serena application from `CommandLine.arguments`, explicit
/// argument arrays, or pre-parsed `CLIArgs` across headless capture (`--snap`, `--tree`,
/// `--script`, `--trace`, `--strip`, `--video`), live token patching (`--hot-tokens`), and live
/// `ServiceLifecycle` inspector hosting (`--inspector-sock`).
public enum SerenaAppRunner {
  internal struct PreparedLaunch<Root: View>: Sendable {
    let selected: AppSceneEntry<Root>
    let args: CLIArgs
    let effectiveTheme: Theme
    let baseTheme: Theme
    let tokenLoader: TokenPatchLoader?
    let appliedHotTokens: Bool
  }

  internal enum LaunchPlan<Root: View>: Sendable {
    case immediate(AppRunResult)
    case ready(PreparedLaunch<Root>)
  }

  /// Runs a multi-scene Serena application configured by CLI `arguments`.
  @UIActor
  public static func run<Root: View>(
    scenes: [AppSceneEntry<Root>],
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) async throws -> AppRunResult {
    let args = try Self.parseArguments(arguments, dropExecutableName: dropExecutableName)
    return try await Self.run(
      appName: executableName,
      description: "",
      scenes: scenes,
      knobStore: knobs,
      args: args,
      logger: logger,
      onInspectorReady: onInspectorReady
    )
  }

  /// Runs a multi-scene Serena application using pre-parsed `CLIArgs`.
  @UIActor
  public static func run<Root: View>(
    appName: String,
    description: String = "",
    scenes: [AppSceneEntry<Root>],
    knobStore: InspectorKnobStore = InspectorKnobStore(),
    args: CLIArgs,
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) async throws -> AppRunResult {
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
      return try await withLogger(scopedLogger) { activeLogger in
        let wantsLiveWindow = plan.args.shouldRunLiveWindow
        let shouldOpenLiveWindow =
          plan.args.forceWindow || (wantsLiveWindow && SDL3DynamicLoader.probe().isAvailable)
        if shouldOpenLiveWindow {
          return try await Self.runLiveWindow(
            plan: plan,
            executableName: appName,
            knobs: knobStore,
            logger: activeLogger,
            onInspectorReady: onInspectorReady
          )
        }
        return try await Self.runHeadless(
          plan: plan,
          knobs: knobStore,
          logger: activeLogger,
          onInspectorReady: onInspectorReady
        )
      }
    }
  }

  /// Convenience single-scene entrypoint for apps with one root view.
  @UIActor
  public static func run<Root: View>(
    sceneName: String = "main",
    description: String = "",
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil,
    makeRoot: @escaping @UIActor () -> Root
  ) async throws -> AppRunResult {
    let entry = AppSceneEntry(name: sceneName, description: description, makeRoot: makeRoot)
    return try await Self.run(
      scenes: [entry],
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      executableName: executableName,
      knobs: knobs,
      logger: logger,
      onInspectorReady: onInspectorReady
    )
  }
}

extension SerenaAppRunner {
  internal static func parseArguments(
    _ arguments: [String],
    dropExecutableName: Bool
  ) throws(AppRunnerError) -> CLIArgs {
    do {
      return try CLIArgs.parse(arguments, dropExecutableName: dropExecutableName)
    } catch {
      throw .invalidCLIArgs(error)
    }
  }

  internal static func resolveRunnerLogger(
    explicit: Logger?,
    logLevel: Logger.Level?
  ) -> Logger {
    var resolved = explicit ?? Logger.current
    resolved[metadataKey: "serena.component"] = "runner"
    if let logLevel {
      resolved.logLevel = logLevel
    }
    return resolved
  }

  internal static func prepareLaunch<Root: View>(
    scenes: [AppSceneEntry<Root>],
    args: CLIArgs,
    executableName: String,
    description: String = ""
  ) throws -> LaunchPlan<Root> {
    if args.showHelp {
      let header = description.isEmpty ? "" : "\(description)\n\n"
      return .immediate(
        AppRunResult(
          exitCode: 0,
          standardOutput: header + CLIArgs.helpText(executableName: executableName)
        )
      )
    }

    let registry = SceneRegistry()
    registry.register(scenes.map(\.descriptor))
    if args.listScenes {
      return .immediate(AppRunResult(exitCode: 0, standardOutput: registry.listJSON()))
    }

    let selected = try Self.selectScene(named: args.scene, from: scenes)
    let baseTheme = Theme.preset(for: args.colorScheme)
    var effectiveTheme = baseTheme
    var tokenLoader: TokenPatchLoader?
    var appliedHotTokens = false
    if let hotTokensPath = args.hotTokensPath {
      let loader = TokenPatchLoader(path: hotTokensPath)
      let patch = try loader.load()
      effectiveTheme = patch.apply(to: baseTheme)
      tokenLoader = loader
      appliedHotTokens = true
    }

    return .ready(
      PreparedLaunch(
        selected: selected,
        args: args,
        effectiveTheme: effectiveTheme,
        baseTheme: baseTheme,
        tokenLoader: tokenLoader,
        appliedHotTokens: appliedHotTokens
      )
    )
  }

  internal static func makeLiveWindowConfig<Root: View>(
    plan: PreparedLaunch<Root>,
    executableName: String
  ) -> LiveWindowConfig {
    LiveWindowConfig(
      title: plan.args.title ?? executableName,
      width: plan.args.width,
      height: plan.args.height,
      scale: plan.args.scale,
      presentMode: plan.args.presentMode,
      theme: plan.effectiveTheme,
      baseTheme: plan.baseTheme,
      inspectorSocketPath: plan.args.inspectorSocketPath,
      hotTokensPath: plan.args.hotTokensPath,
      traceLaunch: plan.selected.name,
      traceHz: plan.args.fps
    )
  }

  internal static func makeLiveWindowResult<Root: View>(
    plan: PreparedLaunch<Root>,
    liveStats: LiveWindowStats
  ) -> AppRunResult {
    AppRunResult(
      exitCode: 0,
      standardOutput: "",
      sceneName: plan.selected.name,
      writtenFiles: [],
      traceFrameCount: 0,
      traceHasHitch: nil,
      appliedHotTokens: plan.appliedHotTokens,
      liveWindowStats: liveStats
    )
  }

  @UIActor
  private static func runLiveWindow<Root: View>(
    plan: PreparedLaunch<Root>,
    executableName: String,
    knobs: InspectorKnobStore,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws -> AppRunResult {
    let windowConfig = Self.makeLiveWindowConfig(plan: plan, executableName: executableName)
    let liveStats = try await LiveWindowSession.run(
      config: windowConfig,
      knobs: knobs,
      logger: logger,
      onInspectorReady: onInspectorReady,
      makeRoot: plan.selected.makeRoot
    )
    return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
  }

  @UIActor
  internal static func runHeadless<Root: View>(
    plan: PreparedLaunch<Root>,
    knobs: InspectorKnobStore,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws -> AppRunResult {
    let selected = plan.selected
    let args = plan.args
    let session = try await HeadlessSession(
      width: args.width,
      height: args.height,
      scale: args.scale,
      theme: plan.effectiveTheme,
      traceLaunch: selected.name,
      traceHz: args.fps
    ) {
      selected.makeRoot()
    }

    let writtenFiles = try await Self.executeHeadlessPipeline(session: session, args: args)
    let trace = await session.host.pipeline.trace
    let traceFrameCount = trace.frameCount
    let traceHasHitch: Bool? = args.tracePath != nil ? trace.hasHitch() : nil

    if let socketPath = args.inspectorSocketPath {
      let adapter = AppHostInspectorAdapter(host: session.host, knobs: knobs)
      let watcher = plan.tokenLoader.map { loader in
        Self.makeTokenWatcher(
          loader: loader,
          host: session.host,
          baseTheme: plan.baseTheme,
          logger: logger
        )
      }
      try await Self.serveInspector(
        target: adapter,
        socketPath: socketPath,
        watcher: watcher,
        logger: logger,
        onInspectorReady: onInspectorReady
      )
    }

    return AppRunResult(
      exitCode: 0,
      standardOutput: "",
      sceneName: selected.name,
      writtenFiles: writtenFiles,
      traceFrameCount: traceFrameCount,
      traceHasHitch: traceHasHitch,
      appliedHotTokens: plan.appliedHotTokens
    )
  }

  private static func selectScene<Root: View>(
    named requestedName: String?,
    from scenes: [AppSceneEntry<Root>]
  ) throws(AppRunnerError) -> AppSceneEntry<Root> {
    guard let first = scenes.first else {
      throw .noScenesRegistered
    }
    guard let requestedName else {
      return first
    }
    guard let matched = scenes.first(where: { $0.name == requestedName }) else {
      throw .unknownScene(name: requestedName, available: scenes.map(\.name))
    }
    return matched
  }

  @UIActor
  private static func makeTokenWatcher<Root: View>(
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
  private static func executeHeadlessPipeline<Root: View>(
    session: HeadlessSession<Root>,
    args: CLIArgs
  ) async throws -> [String] {
    let recordTrace = args.tracePath != nil
    if recordTrace {
      await session.host.pipeline.resetTrace(hz: args.fps)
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
  private static func serveInspector(
    target: any InspectorTarget,
    socketPath: String,
    watcher: HotTokenWatcherService?,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws {
    try await withLogger(logger) { activeLogger in
      let server = InspectorServer(
        transport: .unixDomainSocket(path: socketPath),
        target: target,
        logger: activeLogger
      )
      var services: [any Service] = [server]
      if let watcher {
        services.append(watcher)
      }
      let shutdownSignals = onInspectorReady == nil ? LifecycleSignals.gracefulShutdown : []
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
          _ = try await server.waitUntilListening()
          try await onInspectorReady(server, serviceGroup)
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
