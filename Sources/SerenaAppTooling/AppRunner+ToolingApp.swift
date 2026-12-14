public import Logging
private import SerenaCore
internal import SerenaDesktop
internal import SerenaHost
internal import SerenaHostSPI
public import SerenaInspector
private import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle

@AppActor
private final class ToolingAppInstanceBox<AppType: ToolingApp> {
  let app: AppType

  init(_ app: AppType) {
    self.app = app
  }

  func formatSummary(for result: AppRunResult) -> String? {
    app.formatSummary(for: result)
  }
}

private struct PreparedToolingApp<AppType: ToolingApp>: Sendable {
  let instance: ToolingAppInstanceBox<AppType>
  let catalog: SceneCatalog
  let scenes: [AppSceneEntry<AnyView>]
  let knobs: InspectorKnobStore
}

private enum ParsedToolingCLI<Extra: ToolingExtraOptions>: Sendable {
  case cleanExit(String)
  case parsed(extra: Extra, args: CLIArgs)
}

extension SerenaAppRunner {
  /// Synchronously parses CLI flags on OS Thread 0, constructs `appType` off Thread 0 via
  /// `makeApp(options:context:)`, and launches its declared scenes via `SerenaDesktop`.
  /// Headless execution requires `run` or the application's process entry point.
  @available(*, noasync, message: "Use SerenaAppRunner.run for async headless execution.")
  public static func launch<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    logger: Logger? = nil
  ) throws -> AppRunResult {
    let outcome = try Self.launchToolingAppInternal(
      appType,
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      logger: logger,
      windowFactory: nil,
      controller: DesktopAppController(),
      onReady: nil,
      onInspectorReady: nil,
      terminal: false
    )
    return outcome.result
  }

  /// Synchronously launches `appType` from `ToolingApp.main()`, printing stdout or `formatSummary`
  /// and translating CLI validation or runtime failures into clean process exit codes.
  package static func launchAndExit<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    logger: Logger? = nil
  ) throws {
    do {
      let outcome = try Self.launchToolingAppInternal(
        appType,
        arguments: arguments,
        dropExecutableName: dropExecutableName,
        logger: logger,
        windowFactory: nil,
        controller: DesktopAppController(),
        onReady: nil,
        onInspectorReady: nil,
        terminal: true
      )
      ToolingProcessMain.printOutcome(outcome)
      if outcome.result.exitCode != 0 {
        ToolingProcessMain.exitProcess(outcome.result.exitCode)
      }
    } catch {
      ToolingProcessMain.fail(error, executableName: appType.executableName)
    }
  }

  /// Runs a declarative `App` headlessly on `@UIActor` for capture and Swift Testing.
  /// For a live window, use the app's synchronous `main()` instead of passing `--window`.
  @_disfavoredOverload
  @UIActor
  public static func run<A: App>(
    _ appType: A.Type,
    arguments: [String] = [],
    dropExecutableName: Bool = false,
    executableName: String? = nil,
    knobs: InspectorKnobStore = InspectorKnobStore(),
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) async throws -> AppRunResult {
    let resolvedName = executableName ?? String(describing: appType)
    let args = try Self.parseArguments(arguments, dropExecutableName: dropExecutableName)
    if args.showHelp {
      return AppRunResult(
        exitCode: 0,
        standardOutput: CLIArgs.helpText(executableName: resolvedName)
      )
    }
    try Self.validateHeadlessRun(args)
    let app = appType.init()
    defer { withExtendedLifetime(app) {} }
    let scenes = AppSceneCatalog.sceneEntries(for: app)
    return try await Self.run(
      appName: resolvedName,
      description: "",
      scenes: scenes,
      knobStore: knobs,
      args: args,
      logger: logger,
      onInspectorReady: onInspectorReady
    )
  }

  /// Runs a `ToolingApp` headlessly on `@UIActor` without blocking the main actor.
  /// For `--window`, call `launch` from a synchronous `main()` instead.
  @UIActor
  public static func run<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = [],
    dropExecutableName: Bool = false,
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) async throws -> AppRunResult {
    switch try Self.parseToolingArguments(
      for: appType,
      arguments: arguments,
      dropExecutableName: dropExecutableName
    ) {
    case .cleanExit(let output):
      return AppRunResult(exitCode: 0, standardOutput: output)
    case .parsed(let extra, let args):
      return try await Self.runHeadlessToolingApp(
        appType, extra: extra, args: args, logger: logger,
        onInspectorReady: onInspectorReady, computeSummary: false
      ).result
    }
  }

  @AppActor
  private static func runHeadlessToolingApp<A: ToolingApp>(
    _ appType: A.Type,
    extra: A.ExtraOptions,
    args: CLIArgs,
    logger: Logger?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    computeSummary: Bool
  ) async throws -> ToolingLaunchOutcome {
    try Self.validateHeadlessRun(args)
    let args = try args.resolvingFixture()
    if !args.listScenes {
      SerenaLogging.bootstrapStandardError(defaultLevel: args.logLevel)
    }
    let context = ToolingLaunchContext(args: args, isLiveWindowMode: false)
    let scoped = Self.resolveRunnerLogger(explicit: logger, logLevel: args.logLevel)
    return try await withLogger(scoped) { active in
      let app =
        if args.listScenes {
          try appType.makeApp(options: extra, context: context)
        } else {
          try await appType.makeHeadlessApp(options: extra, context: context)
        }
      defer { withExtendedLifetime(app) {} }
      let result = try await Self.run(
        appName: appType.executableName,
        description: appType.abstract,
        scenes: AppSceneCatalog.sceneEntries(for: app),
        knobStore: app.knobs,
        args: args,
        logger: active,
        onInspectorReady: onInspectorReady
      )
      let summary =
        computeSummary && result.standardOutput.isEmpty
        ? app.formatSummary(for: result) : nil
      return ToolingLaunchOutcome(result: result, summary: summary)
    }
  }

  internal static func launchWithHooks<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = [],
    dropExecutableName: Bool = false,
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: DesktopAppController = DesktopAppController(),
    onReady: LiveReadyCallback? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    try Self.launchToolingAppInternal(
      appType,
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      logger: logger,
      windowFactory: windowFactory,
      controller: controller,
      onReady: onReady,
      onInspectorReady: onInspectorReady,
      terminal: false
    ).result
  }
}

extension SerenaAppRunner {
  private static func launchToolingAppInternal<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String],
    dropExecutableName: Bool,
    logger: Logger?,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    controller: DesktopAppController,
    onReady: LiveReadyCallback?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?,
    terminal: Bool
  ) throws -> ToolingLaunchOutcome {
    switch try Self.parseToolingArguments(
      for: appType,
      arguments: arguments,
      dropExecutableName: dropExecutableName
    ) {
    case .cleanExit(let output):
      return ToolingLaunchOutcome(
        result: AppRunResult(exitCode: 0, standardOutput: output),
        summary: nil
      )
    case .parsed(let extra, let args):
      let isLiveWindowMode = Self.computeIsLiveWindowMode(
        args: args,
        hasCustomWindowFactory: windowFactory != nil
      )
      if !isLiveWindowMode && !args.listScenes {
        guard terminal else { throw Self.headlessLaunchError }
        try DesktopAppLauncher.validateLaunchContext(nativeWindow: true)
        ToolingProcessMain.runHeadless(executableName: appType.executableName) {
          try await Self.runHeadlessToolingApp(
            appType, extra: extra, args: args, logger: logger,
            onInspectorReady: nil, computeSummary: true
          )
        }
      }
      if windowFactory == nil {
        try DesktopAppLauncher.validateLaunchContext(nativeWindow: isLiveWindowMode)
      }
      if !args.listScenes {
        SerenaLogging.bootstrapStandardError(defaultLevel: args.logLevel)
      }
      let context = ToolingLaunchContext(args: args, isLiveWindowMode: isLiveWindowMode)
      let scopedLogger = Self.resolveRunnerLogger(explicit: logger, logLevel: args.logLevel)
      let prepared = try MainThreadAwaiter.waitThrowing {
        try await withLogger(scopedLogger) { _ in
          try await Self.prepareToolingAppOnAppActor(appType, options: extra, context: context)
        }
      }
      // Scene factories need not capture the app. Keep it alive through teardown and summary.
      defer { withExtendedLifetime(prepared.instance) {} }
      let result = try Self.runPreparedToolingApp(
        prepared,
        appType: appType,
        args: args,
        scopedLogger: scopedLogger,
        windowFactory: windowFactory,
        controller: controller,
        onReady: onReady,
        onInspectorReady: onInspectorReady
      )
      let summary: String?
      if terminal && result.standardOutput.isEmpty {
        summary = MainThreadAwaiter.wait {
          await prepared.instance.formatSummary(for: result)
        }
      } else {
        summary = nil
      }
      return ToolingLaunchOutcome(result: result, summary: summary)
    }
  }

  private static func runPreparedToolingApp<A: ToolingApp>(
    _ prepared: PreparedToolingApp<A>,
    appType: A.Type,
    args: CLIArgs,
    scopedLogger: Logger,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    controller: DesktopAppController,
    onReady: LiveReadyCallback?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) throws -> AppRunResult {
    let canUseFullCatalog =
      args.scene == nil && !prepared.catalog.windows.isEmpty
      && !prepared.catalog.namedScenes.contains(where: { $0.name.isEmpty || $0.name == "default" })
    let daemonFallback =
      (canUseFullCatalog && prepared.scenes.isEmpty)
      ? AppSceneCatalog.liveDaemonFallbackEntry(from: prepared.catalog) : nil
    switch try Self.prepareLaunch(
      scenes: prepared.scenes,
      args: args,
      executableName: appType.executableName,
      description: appType.abstract,
      emptySceneFallback: daemonFallback
    ) {
    case .immediate(let result):
      return result
    case .ready(let plan):
      if !canUseFullCatalog {
        let stats = try Self.runLiveSingleWindowSync(
          plan: plan, executableName: appType.executableName,
          knobs: prepared.knobs, logger: scopedLogger, windowFactory: windowFactory,
          controller: controller, onReady: onReady, onInspectorReady: onInspectorReady
        )
        return Self.makeLiveWindowResult(plan: plan, liveStats: stats)
      }
      return try Self.runFullCatalogLiveWindow(
        prepared: prepared,
        plan: plan,
        scopedLogger: scopedLogger,
        windowFactory: windowFactory,
        controller: controller,
        onReady: onReady,
        onInspectorReady: onInspectorReady
      )
    }
  }

  private static func runFullCatalogLiveWindow<A: ToolingApp>(
    prepared: PreparedToolingApp<A>,
    plan: PreparedLaunch<AnyView>,
    scopedLogger: Logger,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)?,
    controller: DesktopAppController,
    onReady: LiveReadyCallback?,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) throws -> AppRunResult {
    let services = LiveToolingServicesBox()
    let pinEnv: (@Sendable (inout EnvironmentValues) -> Void)?
    if let pinned = plan.pinThemeOverride {
      pinEnv = { @Sendable env in
        env.theme = pinned
        env.colorScheme = pinned.colorScheme
      }
    } else {
      pinEnv = nil
    }
    let hooks = Self.makeDesktopLoopHooks(
      plan: plan,
      title: plan.args.title,
      initialTheme: plan.pinThemeOverride,
      applyEnvironment: pinEnv,
      services: services,
      knobs: prepared.knobs,
      logger: scopedLogger,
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
    let liveStats = try DesktopAppLauncher.run(
      catalog: prepared.catalog,
      options: DesktopLaunchOptions(),
      hooks: hooks,
      controller: controller,
      windowFactory: windowFactory,
      onWindowsReady: onWindowsReady
    )
    return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
  }

  @AppActor
  private static func prepareToolingAppOnAppActor<A: ToolingApp>(
    _ appType: A.Type,
    options: A.ExtraOptions,
    context: ToolingLaunchContext
  ) throws -> PreparedToolingApp<A> {
    let app = try appType.makeApp(options: options, context: context)
    let catalog = AppSceneCatalog.resolve(app)
    let scenes = AppSceneCatalog.sceneEntries(from: catalog)
    return PreparedToolingApp(
      instance: ToolingAppInstanceBox(app),
      catalog: catalog,
      scenes: scenes,
      knobs: app.knobs
    )
  }

  private static func parseToolingArguments<A: ToolingApp>(
    for appType: A.Type,
    arguments: [String],
    dropExecutableName: Bool
  ) throws(AppRunnerError) -> ParsedToolingCLI<A.ExtraOptions> {
    let args: CLIArgs
    let extraTokens: [String]
    do {
      (args, extraTokens) = try CLIArgs.parseSplittingExtras(
        arguments,
        dropExecutableName: dropExecutableName
      )
    } catch {
      throw .invalidCLIArgs(error)
    }

    if args.showHelp || args.showHiddenHelp {
      let text = CLIArgs.helpText(
        executableName: appType.executableName,
        abstract: appType.abstract,
        extraHelpLines: A.ExtraOptions.helpLines,
        hiddenHelpLines: A.ExtraOptions.hiddenHelpLines,
        includeHidden: args.showHiddenHelp
      )
      return .cleanExit(text)
    }

    let extraResult: ToolingExtraParseResult<A.ExtraOptions>
    do {
      extraResult = try A.ExtraOptions.parse(extraArguments: extraTokens)
    } catch {
      throw .invalidCLIArgs(error)
    }

    switch extraResult {
    case .cleanExit(let message):
      return .cleanExit(message)
    case .parsed(let extra):
      return .parsed(extra: extra, args: args)
    }
  }

  internal static func computeIsLiveWindowMode(
    args: CLIArgs,
    hasCustomWindowFactory: Bool
  ) -> Bool {
    guard !args.listScenes, args.shouldRunLiveWindow else { return false }
    return args.forceWindow || hasCustomWindowFactory || SDL3DynamicLoader.probe().isAvailable
  }
}
