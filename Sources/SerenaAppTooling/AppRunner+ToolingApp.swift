public import Logging
private import SerenaCore
package import SerenaDesktop
package import SerenaHost
public import SerenaInspector
private import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif os(Windows)
  private import ucrt
#endif

@safe
private enum ProcessExiter {
  static func exitProcess(_ code: Int32) -> Never {
    #if canImport(Darwin)
      Darwin.exit(code)
    #elseif canImport(Glibc)
      Glibc.exit(code)
    #elseif canImport(Musl)
      Musl.exit(code)
    #elseif os(Windows)
      ucrt.exit(code)
    #else
      fatalError("Process exit with code \(code)")
    #endif
  }
}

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
  let makeApp: @AppActor @Sendable () -> AppType
  let catalog: SceneCatalog
  let scenes: [AppSceneEntry<AnyView>]
  let knobs: InspectorKnobStore
  let formatSummary: @AppActor @Sendable (AppRunResult) -> String?
}

private enum ParsedToolingCLI<Extra: ToolingExtraOptions>: Sendable {
  case cleanExit(String)
  case parsed(extra: Extra, args: CLIArgs)
}

private struct ToolingLaunchOutcome: Sendable {
  let result: AppRunResult
  let summary: String?
}

extension SerenaAppRunner {
  /// Synchronously parses CLI flags on OS Thread 0, constructs `appType` off Thread 0 via
  /// `makeApp(options:context:)`, and launches its declared scenes via `SerenaDesktop`.
  public static func launch<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = CommandLine.arguments,
    dropExecutableName: Bool = true,
    logger: Logger? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    let outcome = try Self.launchToolingAppInternal(
      appType,
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      logger: logger,
      windowFactory: nil,
      controller: DesktopAppController(),
      onReady: nil,
      onInspectorReady: onInspectorReady,
      computeSummary: false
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
        computeSummary: true
      )
      if !outcome.result.standardOutput.isEmpty {
        print(outcome.result.standardOutput)
      } else if let summary = outcome.summary, !summary.isEmpty {
        print(summary)
      }
      if outcome.result.exitCode != 0 {
        ProcessExiter.exitProcess(outcome.result.exitCode)
      }
    } catch let error as AppRunnerError {
      SerenaLogging.bootstrapStandardError()
      Logger.current.error(
        "\(A.executableName) CLI error",
        error: error,
        metadata: ["serena.component": "runner"]
      )
      ProcessExiter.exitProcess(64)
    } catch {
      SerenaLogging.bootstrapStandardError()
      Logger.current.error(
        "\(A.executableName) failed",
        error: error,
        metadata: ["serena.component": "runner"]
      )
      ProcessExiter.exitProcess(1)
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

  /// Runs a `ToolingApp` headlessly on `@UIActor`, passing a non-live context to `makeApp`.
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
      try Self.validateHeadlessRun(args)
      if !args.listScenes {
        SerenaLogging.bootstrapStandardError(defaultLevel: args.logLevel)
      }
      let context = ToolingLaunchContext(args: args, isLiveWindowMode: false)
      let app = try await appType.makeApp(options: extra, context: context)
      let scenes = AppSceneCatalog.sceneEntries(for: app)
      return try await Self.run(
        appName: appType.executableName,
        description: appType.abstract,
        scenes: scenes,
        knobStore: app.knobs,
        args: args,
        logger: logger,
        onInspectorReady: onInspectorReady
      )
    }
  }

  package static func launchWithHooks<A: ToolingApp>(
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
      computeSummary: false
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
    computeSummary: Bool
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
      if !args.listScenes {
        SerenaLogging.bootstrapStandardError(defaultLevel: args.logLevel)
      }
      let isLiveWindowMode = Self.computeIsLiveWindowMode(
        args: args,
        hasCustomWindowFactory: windowFactory != nil
      )
      let context = ToolingLaunchContext(args: args, isLiveWindowMode: isLiveWindowMode)
      let scopedLogger = Self.resolveRunnerLogger(explicit: logger, logLevel: args.logLevel)
      let prepared = try MainThreadAwaiter.waitThrowing {
        try await withLogger(scopedLogger) { _ in
          try await Self.prepareToolingAppOnAppActor(appType, options: extra, context: context)
        }
      }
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
      if computeSummary && result.standardOutput.isEmpty {
        let format = prepared.formatSummary
        summary = MainThreadAwaiter.wait {
          await format(result)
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
    if !canUseFullCatalog {
      return try Self.launchWithHooks(
        appName: appType.executableName,
        description: appType.abstract,
        scenes: prepared.scenes,
        knobStore: prepared.knobs,
        args: args,
        logger: scopedLogger,
        windowFactory: windowFactory,
        controller: controller,
        onReady: onReady,
        onInspectorReady: onInspectorReady
      )
    }

    switch try Self.prepareLaunch(
      scenes: prepared.scenes,
      args: args,
      executableName: appType.executableName,
      description: appType.abstract
    ) {
    case .immediate(let result):
      return result
    case .ready(let plan):
      let wantsLiveWindow = plan.args.shouldRunLiveWindow
      let canOpenWindow = windowFactory != nil || SDL3DynamicLoader.probe().isAvailable
      let shouldOpenLiveWindow = plan.args.forceWindow || (wantsLiveWindow && canOpenWindow)
      if !shouldOpenLiveWindow {
        return try MainThreadAwaiter.waitThrowing {
          try await withLogger(scopedLogger) { activeLogger in
            try await Self.runHeadless(
              plan: plan,
              knobs: prepared.knobs,
              logger: activeLogger,
              onInspectorReady: onInspectorReady
            )
          }
        }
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
      makeApp: prepared.makeApp,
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
  ) async throws -> PreparedToolingApp<A> {
    let app = try await appType.makeApp(options: options, context: context)
    let catalog = AppSceneCatalog.resolve(app)
    let scenes = AppSceneCatalog.sceneEntries(from: catalog)
    let knobs = app.knobs
    let box = ToolingAppInstanceBox(app)
    return PreparedToolingApp(
      makeApp: { box.app },
      catalog: catalog,
      scenes: scenes,
      knobs: knobs,
      formatSummary: { result in
        box.formatSummary(for: result)
      }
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

  private static func computeIsLiveWindowMode(
    args: CLIArgs,
    hasCustomWindowFactory: Bool
  ) -> Bool {
    let wantsLiveWindow = args.shouldRunLiveWindow
    let canOpenWindow = hasCustomWindowFactory || SDL3DynamicLoader.probe().isAvailable
    return args.forceWindow || (wantsLiveWindow && canOpenWindow)
  }
}
