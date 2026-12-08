internal import ArgumentParser
public import Logging
private import SerenaCore
internal import SerenaHost
public import SerenaInspector
private import SerenaRuntime
public import SerenaUI
public import ServiceLifecycle

/// Synchronous `ArgumentParser` command composing a `ToolingApp`'s custom `ExtraOptions` with
/// `SerenaLaunchOptions` on OS Thread 0.
internal struct ToolingCommand<AppType: ToolingApp>: ParsableCommand, Sendable {
  static var configuration: CommandConfiguration {
    CommandConfiguration(
      commandName: AppType.executableName,
      abstract: AppType.abstract
    )
  }

  @OptionGroup var extra: AppType.ExtraOptions
  @OptionGroup var launch: SerenaLaunchOptions
}

@AppActor
private final class ToolingAppInstanceBox<AppType: ToolingApp> {
  private let app: AppType

  init(_ app: AppType) {
    self.app = app
  }

  func formatSummary(for result: AppRunResult) -> String? {
    app.formatSummary(for: result)
  }
}

private struct PreparedToolingApp: Sendable {
  let scenes: [AppSceneEntry<AnyView>]
  let knobs: InspectorKnobStore
  let formatSummary: @AppActor @Sendable (AppRunResult) -> String?
}

private enum ParsedToolingCLI<Extra: ParsableArguments & Sendable>: Sendable {
  case cleanExit(String)
  case parsed(extra: Extra, args: CLIArgs)
}

private struct ToolingLaunchOutcome: Sendable {
  let result: AppRunResult
  let summary: String?
}

extension SerenaAppRunner {
  /// Synchronously parses CLI flags on OS Thread 0, constructs `appType` off Thread 0 via
  /// `makeApp(options:context:)`, and launches its declared scenes.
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
      controller: LiveWindowController(),
      onReady: nil,
      onInspectorReady: onInspectorReady,
      computeSummary: false
    )
    return outcome.result
  }

  /// Synchronously launches `appType` from `ToolingApp.main()`, printing stdout or `formatSummary`
  /// and translating CLI validation or runtime failures into clean `ExitCode` exits.
  public static func launchAndExit<A: ToolingApp>(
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
        controller: LiveWindowController(),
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
        ToolingCommand<A>.exit(withError: ExitCode(outcome.result.exitCode))
      }
    } catch let error as AppRunnerError {
      Self.exitOnRunnerError(error, commandType: ToolingCommand<A>.self, name: A.executableName)
    } catch let exitCode as ExitCode {
      ToolingCommand<A>.exit(withError: exitCode)
    } catch let cleanExit as CleanExit {
      ToolingCommand<A>.exit(withError: cleanExit)
    } catch let validationError as ValidationError {
      ToolingCommand<A>.exit(withError: validationError)
    } catch {
      SerenaLogging.bootstrapStandardError()
      Logger.current.error(
        "\(A.executableName) failed",
        error: error,
        metadata: ["serena.component": "runner"]
      )
      ToolingCommand<A>.exit(withError: ExitCode.failure)
    }
  }

  /// Runs a declarative `App` in-process on `@UIActor` for headless capture and `Swift Testing`.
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

  /// Runs a declarative `ToolingApp` in-process on `@UIActor`, composing `ExtraOptions`,
  /// `makeApp(options:context:)`, and `app.knobs`.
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
      if !args.listScenes {
        SerenaLogging.bootstrapStandardError(defaultLevel: args.logLevel)
      }
      let context = ToolingLaunchContext(
        args: args,
        isLiveWindowMode: Self.computeIsLiveWindowMode(args: args)
      )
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

  internal static func launchWithHooks<A: ToolingApp>(
    _ appType: A.Type,
    arguments: [String] = [],
    dropExecutableName: Bool = false,
    logger: Logger? = nil,
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: LiveWindowController = LiveWindowController(),
    onReady: LiveWindowSession.ReadyCallback? = nil,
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
    controller: LiveWindowController,
    onReady: LiveWindowSession.ReadyCallback?,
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
      let result = try Self.launchWithHooks(
        appName: appType.executableName,
        description: appType.abstract,
        scenes: prepared.scenes,
        knobStore: prepared.knobs,
        args: args,
        logger: logger,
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

  @AppActor
  private static func prepareToolingAppOnAppActor<A: ToolingApp>(
    _ appType: A.Type,
    options: A.ExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> PreparedToolingApp {
    let app = try await appType.makeApp(options: options, context: context)
    let scenes = AppSceneCatalog.sceneEntries(for: app)
    let knobs = app.knobs
    let box = ToolingAppInstanceBox(app)
    return PreparedToolingApp(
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
    let tokens =
      dropExecutableName && !arguments.isEmpty
      ? Array(arguments.dropFirst())
      : arguments
    let command: ToolingCommand<A>
    do {
      command = try ToolingCommand<A>.parse(tokens)
    } catch {
      if error is CleanExit || ToolingCommand<A>.exitCode(for: error).isSuccess {
        let output = ToolingCommand<A>.fullMessage(for: error, columns: 100)
        return .cleanExit(output)
      }
      throw .invalidCLIArgs(
        ArgumentParserErrorMapper.cliArgsError(from: error, type: ToolingCommand<A>.self)
      )
    }
    do {
      let args = try command.launch.toCLIArgs()
      return .parsed(extra: command.extra, args: args)
    } catch {
      throw .invalidCLIArgs(error)
    }
  }

  private static func computeIsLiveWindowMode(
    args: CLIArgs,
    hasCustomWindowFactory: Bool = false
  ) -> Bool {
    guard !args.showHelp && !args.listScenes else { return false }
    let canOpenWindow = hasCustomWindowFactory || SDL3DynamicLoader.probe().isAvailable
    return args.forceWindow || (args.shouldRunLiveWindow && canOpenWindow)
  }

  private static func exitOnRunnerError<C: ParsableCommand>(
    _ error: AppRunnerError,
    commandType: C.Type,
    name: String
  ) -> Never {
    switch error {
    case .invalidCLIArgs(let cliError):
      commandType.exit(withError: ValidationError(cliError.description))
    case .noScenesRegistered, .unknownScene:
      SerenaLogging.bootstrapStandardError()
      Logger.current.error(
        "\(name) launch failed",
        error: error,
        metadata: ["serena.component": "runner"]
      )
      commandType.exit(withError: ExitCode(2))
    }
  }
}
