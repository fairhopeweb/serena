public import Logging
private import SerenaCore
internal import SerenaHost
public import SerenaInspector
private import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle
private import SystemPackage
private import _NIOFileSystem

/// Background `ServiceLifecycle.Service` polling `TokenPatchLoader` (< 50 ms) while a live
/// inspector server runs, shutting down cleanly on cancellation and deduplicating parse errors.
internal final class HotTokenWatcherService: Service, Sendable {
  private let tokenPath: String
  private let pollInterval: Duration
  private let configuredLogger: Logger?
  private let applyOnce: @Sendable () async throws -> Void

  init(
    tokenPath: String,
    pollInterval: Duration = .milliseconds(25),
    logger: Logger? = nil,
    applyOnce: @escaping @Sendable () async throws -> Void
  ) {
    self.tokenPath = tokenPath
    self.pollInterval = pollInterval
    self.configuredLogger = logger
    self.applyOnce = applyOnce
  }

  func run() async throws {
    let path = tokenPath
    let interval = pollInterval
    let step = applyOnce
    let metadata: Logger.Metadata = ["token_path": "\(path)"]

    let body: @Sendable (Logger) async throws -> Void = { serviceLogger in
      try await cancelWhenGracefulShutdown {
        var lastAttemptedStat = await Self.asyncFileStat(at: path)
        while !Task.isCancelled {
          let currentStat = await Self.asyncFileStat(at: path)
          if let currentStat, currentStat != lastAttemptedStat {
            lastAttemptedStat = currentStat
            do {
              try await step()
            } catch is CancellationError {
              break
            } catch {
              serviceLogger.warning("Hot token reload failed", error: error)
            }
          }
          do {
            try await Task.sleep(for: interval)
          } catch is CancellationError {
            break
          }
        }
      }
    }

    if var explicit = configuredLogger {
      explicit[metadataKey: "serena.component"] = "hot-tokens"
      for (key, value) in metadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { scoped in
        try await body(scoped)
      }
    } else {
      try await SerenaLogging.withComponent("hot-tokens", metadata: metadata) { scoped in
        try await body(scoped)
      }
    }
  }

  private static func asyncFileStat(at path: String) async -> POSIXFileStat? {
    guard POSIXFileIO.isValidPath(path) else {
      return nil
    }
    guard
      let info = try? await FileSystem.shared.info(
        forFileAt: FilePath(path),
        infoAboutSymbolicLink: false
      )
    else {
      return nil
    }
    let mtime =
      Double(info.lastDataModificationTime.seconds)
      + Double(info.lastDataModificationTime.nanoseconds) * 1e-9
    return POSIXFileStat(modificationTime: mtime, size: info.size)
  }
}

extension SerenaAppRunner {
  /// Executes a one-shot asynchronous startup step off Thread 0 before synchronous app launch.
  package static func runStartupStep<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
    MainThreadAwaiter.wait(operation)
  }

  /// Synchronously launches a multi-scene Serena application directly on OS Thread 0.
  ///
  /// When opening a live desktop window, runs `LiveWindowSession.runOnMainThread(...)` directly
  /// on the calling thread without entering `swift_task_asyncMainDrainQueue()` or `@MainActor`.
  /// Headless pipelines (`--snap`, `--tree`, `--script`, `--trace`, `--headless`, etc.) delegate
  /// to the `@UIActor` headless runner via `MainThreadAwaiter`.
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
      controller: LiveWindowController(),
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
      controller: LiveWindowController(),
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

  internal static func launchWithHooks<Root: View>(
    scenes: [AppSceneEntry<Root>],
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    executableName: String = "serena",
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: LiveWindowController = LiveWindowController(),
    onReady: LiveWindowSession.ReadyCallback? = nil,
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

  internal static func launchWithHooks<Root: View>(
    appName: String,
    description: String = "",
    scenes: [AppSceneEntry<Root>],
    knobStore: InspectorKnobStore = InspectorKnobStore(),
    args: CLIArgs,
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: LiveWindowController = LiveWindowController(),
    onReady: LiveWindowSession.ReadyCallback? = nil,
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
        let windowConfig = Self.makeLiveWindowConfig(plan: plan, executableName: appName)
        let liveStats = try LiveWindowSession.runOnMainThread(
          config: windowConfig,
          knobs: knobStore,
          controller: controller,
          logger: scopedLogger,
          windowFactory: windowFactory,
          onInspectorReady: onInspectorReady,
          onReady: onReady,
          makeRoot: plan.selected.makeRoot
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
}

extension SerenaAppRunner {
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
