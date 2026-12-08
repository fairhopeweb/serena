public import Logging
private import SerenaCore
internal import SerenaHost
public import SerenaInspector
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
