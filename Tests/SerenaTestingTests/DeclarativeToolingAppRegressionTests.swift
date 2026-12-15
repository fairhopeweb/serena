import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaInspector
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@testable import SerenaAppTooling

// MARK: - Regression Fixtures

private struct LiveTagKey: EnvironmentKey {
  static let defaultValue: String = "unset"
}

extension EnvironmentValues {
  fileprivate var liveTag: String {
    get { self[LiveTagKey.self] }
    set { self[LiveTagKey.self] = newValue }
  }
}

private struct LiveProbeView: View {
  let title: String
  @Environment(\.theme) private var theme
  @Environment(\.liveTag) private var liveTag
  @Environment(\.reducedMotion) private var reducedMotion

  var body: some View {
    let schemeLabel = theme.colorScheme == .dark ? "dark" : "light"
    let patched = theme.palette.accent == Color.srgb(red: 1.0, green: 85.0 / 255.0, blue: 0.0)
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      Text("\(title)|scheme=\(schemeLabel)|tag=\(liveTag)|rm=\(reducedMotion)|patched=\(patched)")
        .font(theme.typography.headline)
        .foregroundStyle(theme.palette.foreground)
        .id("live-probe-label")
    }
    .padding(theme.spacing.md)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("live-probe-root")
  }
}

private struct RegressionCLIOptions: ToolingExtraOptions, Sendable {
  var printVersion: Bool = false
  var secretDebug: Bool = false

  static let helpLines: [String] = [
    "  --print-version            Print semantic version and exit cleanly."
  ]

  static let hiddenHelpLines: [String] = [
    "  --secret-debug             Hidden internal diagnostic flag."
  ]

  static func parse(
    extraArguments: [String]
  ) throws(CLIArgsError) -> ToolingExtraParseResult<Self> {
    var options = Self()
    for token in extraArguments {
      switch token {
      case "--print-version":
        options.printVersion = true
      case "--secret-debug":
        options.secretDebug = true
      default:
        if token.hasPrefix("-") {
          throw .unknownFlag(token)
        }
        throw .unexpectedPositionalArgument(token)
      }
    }
    if options.printVersion {
      return .cleanExit("1.0.0")
    }
    return .parsed(options)
  }
}

private struct RegressionCounters: Sendable {
  var makeAppCount: Int = 0
  var formatSummaryCount: Int = 0
  var lastIsLiveWindowMode: Bool?
}

private enum RegressionTracker {
  private static let storage = Mutex(RegressionCounters())

  static func reset() {
    storage.withLock { $0 = RegressionCounters() }
  }

  static func recordMakeApp(isLiveWindowMode: Bool) {
    storage.withLock { state in
      state.makeAppCount += 1
      state.lastIsLiveWindowMode = isLiveWindowMode
    }
  }

  static func recordFormatSummary() {
    storage.withLock { $0.formatSummaryCount += 1 }
  }

  static func snapshot() -> RegressionCounters {
    storage.withLock { $0 }
  }
}

private struct CleanExitAndLiveToolingApp: ToolingApp {
  typealias ExtraOptions = RegressionCLIOptions

  static let executableName = "reg-tooling-app"
  static let abstract = "Regression fixture for CleanExit, hidden help, and live overrides."

  init() {}

  static func makeApp(
    options _: RegressionCLIOptions,
    context: ToolingLaunchContext
  ) throws -> Self {
    RegressionTracker.recordMakeApp(isLiveWindowMode: context.isLiveWindowMode)
    return Self()
  }

  var body: some Scene {
    Window("Live Primary", width: 540, height: 340) {
      LiveProbeView(title: "primary")
    }
    .preferredTheme(.dark)
    .presentMode(.mailbox)
    .environment(\.liveTag, "from-scene")
    .environment(\.reducedMotion, true)

    NamedScene("secondary", description: "Secondary scene") {
      LiveProbeView(title: "secondary")
    }
  }

  func formatSummary(for result: AppRunResult) -> String? {
    RegressionTracker.recordFormatSummary()
    return "reg-tooling-app summary (\(result.sceneName ?? "default"))"
  }
}

private struct MultiWindowWithNamedDefaultApp: App {
  var body: some Scene {
    Window("Main", id: "main", width: 800, height: 600) {
      LiveProbeView(title: "window-main")
    }
    Window("Inspector", id: "inspector", width: 400, height: 600) {
      LiveProbeView(title: "window-inspector")
    }
    NamedScene("default", description: "Explicit default scene") {
      LiveProbeView(title: "named-default")
    }
  }
}

private struct NonMainWindowWithNamedDefaultApp: App {
  var body: some Scene {
    Window("Inspector", id: "inspector", width: 400, height: 600) {
      LiveProbeView(title: "window-inspector")
    }
    NamedScene("default", description: "Explicit default scene") {
      LiveProbeView(title: "named-default")
    }
  }
}

private enum RegressionToolingFS {
  static func uniquePath(prefix: String, ext: String) -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let suffix = UInt32.random(in: 100_000...999_999)
    return "\(POSIXFileIO.temporaryDirectory)/serena-p21-reg-\(prefix)-\(pid)-\(suffix).\(ext)"
  }

  static func findNode(in tree: JSONValue, key targetKey: String) -> JSONValue? {
    if let rootNode = tree["tree"] {
      return Self.findNode(in: rootNode, key: targetKey)
    }
    if tree["key"]?.stringValue == targetKey {
      return tree
    }
    if let children = tree["children"]?.arrayValue {
      for child in children {
        if let found = Self.findNode(in: child, key: targetKey) {
          return found
        }
      }
    }
    return nil
  }

  static func dumpLiveTreeLabel(socketPath: String, key: String) async throws -> String {
    let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    do {
      let response = try await client.call(method: "tree.dump")
      await client.close()
      let node = try #require(Self.findNode(in: response, key: key))
      return try #require(node["label"]?.stringValue)
    } catch {
      await client.close()
      throw error
    }
  }
}

// MARK: - Review Blocker & Cleanup Regressions

// A task-free launcher owns the process SDK queue on Linux and Windows. Only serialize
// its dedicated native workers, leaving Swift executors available to their callbacks.
private let toolingSession = Mutex(())

/// A real synchronous caller outside Swift tasks, without blocking the cooperative pool.
internal func runToolingOffCooperativePool<T: Sendable>(
  name: String = "test.tooling.sync",
  _ work: @escaping @Sendable () throws -> T
) async throws -> T {
  try await withCheckedThrowingContinuation { continuation in
    let worker = NativeWorker(name: name) {
      let result = toolingSession.withLock { _ in Result { try work() } }
      continuation.resume(with: result)
    }
    guard let worker else {
      continuation.resume(throwing: DesktopAppError.invalidConfiguration("No test worker"))
      return
    }
    worker.detach()
  }
}

@Suite("Declarative ToolingApp Review Regressions", .serialized)
struct DeclarativeToolingAppRegressionTests {
  @Test("Blocker 4: CleanExit.message and --help-hidden emit exact output without makeApp/summary")
  func cleanExitMessageAndHiddenHelp() async throws {
    RegressionTracker.reset()

    let versionRun = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self,
      arguments: ["--print-version"]
    )
    #expect(versionRun.exitCode == 0)
    #expect(versionRun.standardOutput == "1.0.0")

    let versionLaunch = try await runToolingOffCooperativePool(name: "test.tooling.ver") {
      try SerenaAppRunner.launch(
        CleanExitAndLiveToolingApp.self,
        arguments: ["--print-version"],
        dropExecutableName: false
      )
    }
    #expect(versionLaunch.exitCode == 0)
    #expect(versionLaunch.standardOutput == "1.0.0")

    let standardHelp = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self,
      arguments: ["--help"]
    )
    #expect(standardHelp.exitCode == 0)
    #expect(standardHelp.standardOutput.contains("--print-version"))
    #expect(!standardHelp.standardOutput.contains("--secret-debug"))

    let shortHelp = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self,
      arguments: ["-h"]
    )
    #expect(shortHelp.exitCode == 0)
    #expect(shortHelp.standardOutput.contains("reg-tooling-app"))

    let hiddenHelp = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self,
      arguments: ["--help-hidden"]
    )
    #expect(hiddenHelp.exitCode == 0)
    #expect(hiddenHelp.standardOutput.contains("--secret-debug"))
    #expect(hiddenHelp.standardOutput.contains("Hidden internal diagnostic flag."))

    let snapshot = RegressionTracker.snapshot()
    #expect(snapshot.makeAppCount == 0)
    #expect(snapshot.formatSummaryCount == 0)
  }

  @Test("Synchronous launch handles --help without makeApp, --list-scenes, and skips formatSummary")
  func synchronousLaunchHelpListScenesAndSummarySkip() async throws {
    RegressionTracker.reset()

    let help = try await runToolingOffCooperativePool(name: "test.tooling.help") {
      try SerenaAppRunner.launch(
        CleanExitAndLiveToolingApp.self,
        arguments: ["--help"],
        dropExecutableName: false
      )
    }
    #expect(help.exitCode == 0)
    #expect(help.standardOutput.contains("reg-tooling-app"))
    #expect(RegressionTracker.snapshot().makeAppCount == 0)

    let list = try await runToolingOffCooperativePool(name: "test.tooling.list") {
      try SerenaAppRunner.launch(
        CleanExitAndLiveToolingApp.self,
        arguments: ["--list-scenes"],
        dropExecutableName: false
      )
    }
    #expect(list.exitCode == 0)
    let listJSON = try JSONValue.parse(list.standardOutput)
    let names = listJSON.arrayValue?.compactMap { $0["name"]?.stringValue }
    #expect(names == ["default", "secondary"])

    let afterList = RegressionTracker.snapshot()
    #expect(afterList.makeAppCount == 1)
    #expect(afterList.lastIsLiveWindowMode == false)
    #expect(afterList.formatSummaryCount == 0)

    await #expect(throws: SerenaAppRunner.headlessLaunchError) {
      try await runToolingOffCooperativePool(name: "test.tooling.headless") {
        try SerenaAppRunner.launch(
          CleanExitAndLiveToolingApp.self,
          arguments: ["--headless"],
          dropExecutableName: false
        )
      }
    }
    #expect(RegressionTracker.snapshot().makeAppCount == 1)
    #expect(RegressionTracker.snapshot().formatSummaryCount == 0)
  }

  @Test("Multi-window app with NamedScene('default') places 'default' at index 0")
  @AppActor
  func multiWindowWithNamedDefaultOrdering() async throws {
    let multiDescriptors = AppSceneCatalog.descriptors(for: MultiWindowWithNamedDefaultApp.self)
    #expect(multiDescriptors.map(\.name) == ["default", "inspector"])
    #expect(multiDescriptors[0].description == "Explicit default scene")

    let nonMainDescriptors = AppSceneCatalog.descriptors(for: NonMainWindowWithNamedDefaultApp.self)
    #expect(nonMainDescriptors.map(\.name) == ["default", "inspector"])

    let treePath = RegressionToolingFS.uniquePath(prefix: "default-order", ext: "json")
    defer { POSIXFileIO.removeIfExists(at: treePath) }

    let result = try await SerenaAppRunner.run(
      MultiWindowWithNamedDefaultApp.self,
      arguments: ["--tree", treePath, "--settle"]
    )
    #expect(result.exitCode == 0)
    #expect(result.sceneName == "default")

    let tree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: treePath))
    let node = try #require(RegressionToolingFS.findNode(in: tree, key: "live-probe-label"))
    let text = try #require(node["label"]?.stringValue)
    #expect(text.contains("named-default|"))
  }

  @Test("Async help, clean exit and scene listing take precedence over --window")
  @AppActor
  func asyncWindowInformationalCommands() async throws {
    RegressionTracker.reset()
    let help = try await SerenaAppRunner.run(arguments: ["probe", "--window", "--help"]) {
      Text("Help")
    }
    #expect(help.standardOutput.contains("--list-scenes"))
    let version = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self, arguments: ["--window", "--print-version"]
    )
    #expect(version.standardOutput == "1.0.0")
    #expect(RegressionTracker.snapshot().makeAppCount == 0)
    let list = try await SerenaAppRunner.run(
      CleanExitAndLiveToolingApp.self, arguments: ["--window", "--list-scenes"]
    )
    #expect(list.standardOutput.contains("secondary"))
    #expect(RegressionTracker.snapshot().lastIsLiveWindowMode == false)
  }

  @Test("Async run defaults to headless for apps and scenes without arguments")
  @AppActor
  func asyncRunDefaultsToHeadless() async throws {
    RegressionTracker.reset()
    let app = try await SerenaAppRunner.run(CleanExitAndLiveToolingApp.self)
    #expect(app.sceneName == "default")
    #expect(app.liveWindowStats == nil)
    #expect(RegressionTracker.snapshot().lastIsLiveWindowMode == false)

    let scene = try await SerenaAppRunner.run(arguments: []) { Text("Headless") }
    #expect(scene.sceneName == "main")
    #expect(scene.liveWindowStats == nil)
  }

  @Test("Async run rejects --window before invoking app and scene factories")
  @AppActor
  func asyncRunRejectsWindow() async throws {
    RegressionTracker.reset()
    let expected = AppRunnerError.invalidCLIArgs(
      .invalidArgument("--window requires SerenaAppRunner.launch(...) from a synchronous main().")
    )
    await #expect(throws: expected) {
      try await SerenaAppRunner.run(CleanExitAndLiveToolingApp.self, arguments: ["--window"])
    }
    #expect(RegressionTracker.snapshot().makeAppCount == 0)
    await #expect(throws: expected) {
      try await SerenaAppRunner.run(MultiWindowWithNamedDefaultApp.self, arguments: ["--window"])
    }
    await #expect(throws: expected) {
      try await SerenaAppRunner.run(arguments: ["probe", "--window"]) {
        Issue.record("The scene factory must not run for --window")
        return Text("Unexpected")
      }
    }
  }

  @Test(
    "SerenaDesktop live window propagates .environment/.preferredTheme and --theme/--hot-tokens"
  )
  func liveWindowEnvironmentThemeAndHotTokensPrecedence() async throws {
    let sockDefault = RegressionToolingFS.uniquePath(prefix: "live-default", ext: "sock")
    let sockOverride = RegressionToolingFS.uniquePath(prefix: "live-override", ext: "sock")
    let tokenPath = RegressionToolingFS.uniquePath(prefix: "live-tokens", ext: "json")
    defer {
      POSIXFileIO.removeIfExists(at: sockDefault)
      POSIXFileIO.removeIfExists(at: sockOverride)
      POSIXFileIO.removeIfExists(at: tokenPath)
    }

    try POSIXFileIO.writeUTF8(
      "{\"colorScheme\":\"light\",\"palette\":{\"accent\":\"#ff5500\"}}",
      to: tokenPath
    )

    let defaultLabel = Mutex<String>("")
    let defaultController = DesktopAppController()
    let defaultResult = try await runToolingOffCooperativePool(name: "test.tooling.envdef") {
      try SerenaAppRunner.launchWithHooks(
        CleanExitAndLiveToolingApp.self,
        arguments: ["--window", "--inspector-sock", sockDefault],
        dropExecutableName: false,
        useMockLaunchContext: true, windowFactory: { config in MockLiveWindowHost(config: config) },
        controller: defaultController,
        onInspectorReady: { _, _ in
          let label = try await RegressionToolingFS.dumpLiveTreeLabel(
            socketPath: sockDefault,
            key: "live-probe-label"
          )
          defaultLabel.withLock { $0 = label }
          defaultController.requestStop()
        }
      )
    }
    #expect(defaultResult.exitCode == 0)
    #expect(!defaultResult.appliedHotTokens)
    let capturedDefault = defaultLabel.withLock { $0 }
    #expect(capturedDefault.contains("scheme=dark"))
    #expect(capturedDefault.contains("tag=from-scene"))
    #expect(capturedDefault.contains("rm=true"))
    #expect(capturedDefault.contains("patched=false"))

    let overrideLabel = Mutex<String>("")
    let overrideController = DesktopAppController()
    let overrideResult = try await runToolingOffCooperativePool(name: "test.tooling.envovr") {
      try SerenaAppRunner.launchWithHooks(
        CleanExitAndLiveToolingApp.self,
        arguments: [
          "--window",
          "--theme", "light",
          "--hot-tokens", tokenPath,
          "--inspector-sock", sockOverride,
        ],
        dropExecutableName: false,
        useMockLaunchContext: true, windowFactory: { config in MockLiveWindowHost(config: config) },
        controller: overrideController,
        onInspectorReady: { _, _ in
          let label = try await RegressionToolingFS.dumpLiveTreeLabel(
            socketPath: sockOverride,
            key: "live-probe-label"
          )
          overrideLabel.withLock { $0 = label }
          overrideController.requestStop()
        }
      )
    }
    #expect(overrideResult.exitCode == 0)
    #expect(overrideResult.appliedHotTokens)
    let capturedOverride = overrideLabel.withLock { $0 }
    #expect(capturedOverride.contains("scheme=light"))
    #expect(capturedOverride.contains("tag=from-scene"))
    #expect(capturedOverride.contains("rm=true"))
    #expect(capturedOverride.contains("patched=true"))
  }
}
