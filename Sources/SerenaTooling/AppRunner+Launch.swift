public import Logging
internal import SerenaHost
public import SerenaInspector
public import SerenaUI
public import ServiceLifecycle

extension SerenaAppRunner {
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
    logger: Logger = Logger(label: "serena.runner"),
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    try Self.launchWithHooks(
      scenes: scenes,
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      executableName: executableName,
      knobs: knobs,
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
    logger: Logger = Logger(label: "serena.runner"),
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
    logger: Logger = Logger(label: "serena.runner"),
    windowFactory: (@Sendable (WindowConfig) throws -> any LiveWindowHost)? = nil,
    controller: LiveWindowController = LiveWindowController(),
    onReady: LiveWindowSession.ReadyCallback? = nil,
    onInspectorReady: (@Sendable (InspectorServer, ServiceGroup) async throws -> Void)? = nil
  ) throws -> AppRunResult {
    switch try Self.prepareLaunch(
      scenes: scenes,
      arguments: arguments,
      dropExecutableName: dropExecutableName,
      executableName: executableName
    ) {
    case .immediate(let result):
      return result
    case .ready(let plan):
      let wantsLiveWindow = plan.args.shouldRunLiveWindow
      let canOpenWindow = windowFactory != nil || SDL3DynamicLoader.probe().isAvailable
      let shouldOpenLiveWindow = plan.args.forceWindow || (wantsLiveWindow && canOpenWindow)
      if shouldOpenLiveWindow {
        let windowConfig = Self.makeLiveWindowConfig(plan: plan, executableName: executableName)
        let liveStats = try LiveWindowSession.runOnMainThread(
          config: windowConfig,
          knobs: knobs,
          controller: controller,
          logger: logger,
          windowFactory: windowFactory,
          onInspectorReady: onInspectorReady,
          onReady: onReady,
          makeRoot: plan.selected.makeRoot
        )
        return Self.makeLiveWindowResult(plan: plan, liveStats: liveStats)
      }
      return try MainThreadAwaiter.waitThrowing {
        try await Self.runHeadless(
          plan: plan,
          knobs: knobs,
          logger: logger,
          onInspectorReady: onInspectorReady
        )
      }
    }
  }
}
