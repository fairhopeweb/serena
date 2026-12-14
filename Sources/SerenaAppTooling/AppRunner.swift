public import Logging
public import SerenaCore
package import SerenaDesktop
public import SerenaInspector
public import SerenaRender
private import SerenaTesting
public import SerenaUI
public import ServiceLifecycle

/// Named scene factory registered with `SerenaAppRunner` for `--scene` and `--list-scenes`.
public struct AppSceneEntry<Root: View>: Sendable {
  public let name: String
  public let description: String
  package let provenance: SourceProvenance
  package let defaultTitle: String?
  package let defaultWidth: Int?
  package let defaultHeight: Int?
  package let defaultTheme: Theme?
  package let presentMode: SurfacePresentMode?
  package let applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)?
  package let makeRoot: @UIActor () -> Root

  public init(
    name: String,
    description: String = "",
    provenance: SourceProvenance? = nil,
    defaultTitle: String? = nil,
    defaultWidth: Int? = nil,
    defaultHeight: Int? = nil,
    defaultTheme: Theme? = nil,
    presentMode: SurfacePresentMode? = nil,
    applyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    makeRoot: @escaping @UIActor () -> Root
  ) {
    self.name = name
    self.description = description
    self.provenance = provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
    self.defaultTitle = defaultTitle
    self.defaultWidth = defaultWidth.map { max($0, 1) }
    self.defaultHeight = defaultHeight.map { max($0, 1) }
    self.defaultTheme = defaultTheme
    self.presentMode = presentMode
    self.applyEnvironment = applyEnvironment
    self.makeRoot = makeRoot
  }

  /// Builds the matching `SceneDescriptor` for `SceneRegistry` discovery.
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
  package let liveWindowStats: DesktopWindowStats?

  package init(
    exitCode: Int32 = 0,
    standardOutput: String = "",
    sceneName: String? = nil,
    writtenFiles: [String] = [],
    traceFrameCount: Int = 0,
    traceHasHitch: Bool? = nil,
    appliedHotTokens: Bool = false,
    liveWindowStats: DesktopWindowStats? = nil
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
/// `--script`, `--trace`, `--strip`, `--video`), live token patching (`--hot-tokens`), live
/// `ServiceLifecycle` inspector hosting (`--inspector-sock`), and `SerenaDesktop` windows.
public enum SerenaAppRunner {
  internal struct PreparedLaunch<Root: View>: Sendable {
    let selected: AppSceneEntry<Root>
    let allScenes: [AppSceneEntry<Root>]
    let args: CLIArgs
    let effectiveWidth: Int
    let effectiveHeight: Int
    let effectivePresentMode: SurfacePresentMode
    let effectiveTheme: Theme
    let baseTheme: Theme
    let effectiveApplyEnvironment: (@Sendable (inout EnvironmentValues) -> Void)?
    let pinThemeOverride: Theme?
    let tokenLoader: TokenPatchLoader?
    let appliedHotTokens: Bool
  }

  internal enum LaunchPlan<Root: View>: Sendable {
    case immediate(AppRunResult)
    case ready(PreparedLaunch<Root>)
  }

  /// Runs a multi-scene application headlessly using CLI `arguments`.
  /// For `--window`, call `launch` from a synchronous `main()` instead.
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

  /// Runs a multi-scene application headlessly using pre-parsed `CLIArgs`.
  /// For `--window`, call `launch` from a synchronous `main()` instead.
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
    try Self.validateHeadlessRun(args)
    let args = try args.resolvingFixture()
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
        try await Self.runHeadless(
          plan: plan,
          knobs: knobStore,
          logger: activeLogger,
          onInspectorReady: onInspectorReady
        )
      }
    }
  }

  /// Runs a single root view headlessly.
  /// For `--window`, call `launch` from a synchronous `main()` instead.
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

  internal static func validateHeadlessRun(_ args: CLIArgs) throws(AppRunnerError) {
    if args.forceWindow && !args.showHelp && !args.listScenes {
      throw .invalidCLIArgs(
        .invalidArgument("--window requires SerenaAppRunner.launch(...) from a synchronous main().")
      )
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
    description: String = "",
    emptySceneFallback: AppSceneEntry<Root>? = nil
  ) throws -> LaunchPlan<Root> {
    if args.showHelp {
      return .immediate(
        AppRunResult(
          exitCode: 0,
          standardOutput: CLIArgs.helpText(
            executableName: executableName,
            abstract: description
          )
        )
      )
    }

    let registry = SceneRegistry()
    registry.register(scenes.map(\.descriptor))
    if args.listScenes {
      return .immediate(AppRunResult(exitCode: 0, standardOutput: registry.listJSON()))
    }

    let selected = try Self.selectScene(
      named: args.scene,
      from: scenes,
      emptyFallback: emptySceneFallback
    )
    let effectiveWidth = args.hasExplicitSize ? args.width : (selected.defaultWidth ?? args.width)
    let effectiveHeight =
      args.hasExplicitSize ? args.height : (selected.defaultHeight ?? args.height)
    let effectivePresentMode =
      args.hasExplicitPresentMode ? args.presentMode : (selected.presentMode ?? args.presentMode)

    var baseTheme = Self.resolveBaseTheme(for: selected, args: args)
    if !args.hasExplicitTheme, let sceneApply = selected.applyEnvironment {
      var probe = EnvironmentValues(theme: baseTheme, colorScheme: baseTheme.colorScheme)
      sceneApply(&probe)
      baseTheme = probe.theme
    }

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

    let pinThemeOverride: Theme? =
      (args.hasExplicitTheme || appliedHotTokens) ? effectiveTheme : nil
    let effectiveApplyEnvironment = Self.resolveApplyEnvironment(
      sceneApply: selected.applyEnvironment,
      pinTheme: pinThemeOverride
    )

    return .ready(
      PreparedLaunch(
        selected: selected,
        allScenes: scenes,
        args: args,
        effectiveWidth: effectiveWidth,
        effectiveHeight: effectiveHeight,
        effectivePresentMode: effectivePresentMode,
        effectiveTheme: effectiveTheme,
        baseTheme: baseTheme,
        effectiveApplyEnvironment: effectiveApplyEnvironment,
        pinThemeOverride: pinThemeOverride,
        tokenLoader: tokenLoader,
        appliedHotTokens: appliedHotTokens
      )
    )
  }

  private static func resolveBaseTheme<Root: View>(
    for selected: AppSceneEntry<Root>,
    args: CLIArgs
  ) -> Theme {
    if args.hasExplicitTheme {
      return Theme.preset(for: args.colorScheme)
    }
    return selected.defaultTheme ?? Theme.preset(for: args.colorScheme)
  }

  private static func resolveApplyEnvironment(
    sceneApply: (@Sendable (inout EnvironmentValues) -> Void)?,
    pinTheme: Theme?
  ) -> (@Sendable (inout EnvironmentValues) -> Void)? {
    guard let sceneApply else {
      guard let pinTheme else { return nil }
      return { env in
        env.theme = pinTheme
        env.colorScheme = pinTheme.colorScheme
      }
    }
    guard let pinTheme else { return sceneApply }
    return { env in
      sceneApply(&env)
      env.theme = pinTheme
      env.colorScheme = pinTheme.colorScheme
    }
  }

  internal static func makeLiveWindowResult<Root: View>(
    plan: PreparedLaunch<Root>,
    liveStats: DesktopWindowStats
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
  internal static func runHeadless<Root: View>(
    plan: PreparedLaunch<Root>,
    knobs: InspectorKnobStore,
    logger: Logger,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)?
  ) async throws -> AppRunResult {
    let selected = plan.selected
    let args = plan.args
    var writtenFiles = try args.fixture?.prepare(for: plan) ?? []
    let session = try await HeadlessSession(
      width: plan.effectiveWidth,
      height: plan.effectiveHeight,
      scale: args.scale,
      theme: plan.effectiveTheme,
      traceLaunch: selected.name,
      traceHz: args.fps,
      applyEnvironment: plan.effectiveApplyEnvironment
    ) {
      selected.makeRoot()
    }

    writtenFiles += try await Self.executeHeadlessPipeline(session: session, args: args)
    let traceSummary = await session.traceSummary()
    let traceFrameCount = traceSummary.frameCount
    let traceHasHitch: Bool? = args.tracePath != nil ? traceSummary.hasHitch : nil

    if args.inspectorSocketPath != nil || args.inspectorTCPPort != nil {
      let sceneController = Self.makeSceneController(host: session.host, plan: plan)
      let adapter = AppHostInspectorAdapter(
        host: session.host,
        knobs: knobs,
        sceneController: sceneController
      )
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
        socketPath: args.inspectorSocketPath,
        tcpHost: args.inspectorTCPHost,
        tcpPort: args.inspectorTCPPort,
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
    from scenes: [AppSceneEntry<Root>],
    emptyFallback: AppSceneEntry<Root>? = nil
  ) throws(AppRunnerError) -> AppSceneEntry<Root> {
    guard let first = scenes.first else {
      if requestedName == nil, let emptyFallback {
        return emptyFallback
      }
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
}
