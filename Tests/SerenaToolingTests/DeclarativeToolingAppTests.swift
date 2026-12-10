import ArgumentParser
import Observation
import SerenaCore
import SerenaGPU
import SerenaHost
import SerenaInspector
import SerenaLayout
import SerenaRef
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaTooling

// MARK: - Test Fixtures

private struct SceneBadgeKey: EnvironmentKey {
  static let defaultValue: String = "unset"
}

extension EnvironmentValues {
  fileprivate var sceneBadge: String {
    get { self[SceneBadgeKey.self] }
    set { self[SceneBadgeKey.self] = newValue }
  }
}

private struct ProbeSceneView: View {
  let title: String
  @Environment(\.theme) private var theme
  @Environment(\.sceneBadge) private var badge
  @Environment(\.reducedMotion) private var reducedMotion

  var body: some View {
    let schemeLabel = theme.colorScheme == .dark ? "dark" : "light"
    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      Text("\(title)|scheme=\(schemeLabel)|badge=\(badge)|rm=\(reducedMotion)")
        .font(theme.typography.headline)
        .foregroundStyle(theme.palette.foreground)
        .id("probe-summary")
    }
    .padding(theme.spacing.md)
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("probe-root")
  }
}

private struct PlainShippingApp: App {
  var body: some Scene {
    Window("Shipping Main", width: 640, height: 420) {
      ProbeSceneView(title: "shipping")
    }
    .environment(\.sceneBadge, "shipping-env")
    NamedScene("dark-card", description: "Dark card preview") {
      ProbeSceneView(title: "dark-card")
    }
    .defaultSize(width: 480, height: 300)
    .preferredColorScheme(.dark)
    .environment(\.sceneBadge, "dark-card-env")
  }
}

private struct DuplicateDefaultNameApp: App {
  var body: some Scene {
    Window("Primary Window", width: 900, height: 600) {
      ProbeSceneView(title: "window-default")
    }
    NamedScene("default", description: "Explicit default scene") {
      ProbeSceneView(title: "named-default")
    }
    NamedScene("extra", description: "Extra scene") {
      ProbeSceneView(title: "extra")
    }
  }
}

private struct EmptyScenesApp: App {
  var body: some Scene {
    EmptyScene()
  }
}

private struct DemoExtraOptions: ParsableArguments, Sendable {
  @Flag(name: .customLong("enable-pro"), help: "Enable pro telemetry mode.")
  var enablePro: Bool = false

  @Option(name: .customLong("workspace-tag"), help: "Custom workspace label.")
  var workspaceTag: String?

  mutating func validate() throws {
    if let workspaceTag, workspaceTag.isEmpty {
      throw ValidationError("--workspace-tag must not be empty.")
    }
  }
}

private struct LaunchCaptureRecord: Sendable, Equatable {
  let enablePro: Bool
  let workspaceTag: String?
  let isLiveWindowMode: Bool
  let sceneArg: String?
}

private enum LaunchCaptureStore {
  private static let storage = Mutex<LaunchCaptureRecord?>(nil)

  static func record(_ value: LaunchCaptureRecord) {
    storage.withLock { $0 = value }
  }

  static func reset() {
    storage.withLock { $0 = nil }
  }

  static func latest() -> LaunchCaptureRecord? {
    storage.withLock { $0 }
  }
}

private struct DemoToolingApp: ToolingApp {
  typealias ExtraOptions = DemoExtraOptions

  static let executableName = "demo-tooling-app"
  static let abstract = "Declarative ToolingApp verification fixture."

  let knobs: InspectorKnobStore
  let label: String

  init() {
    self.knobs = Self.makeKnobs()
    self.label = "default-init"
  }

  private init(knobs: InspectorKnobStore, label: String) {
    self.knobs = knobs
    self.label = label
  }

  static func makeApp(
    options: DemoExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    LaunchCaptureStore.record(
      LaunchCaptureRecord(
        enablePro: options.enablePro,
        workspaceTag: options.workspaceTag,
        isLiveWindowMode: context.isLiveWindowMode,
        sceneArg: context.args.scene
      )
    )
    let tag = options.workspaceTag ?? "none"
    let computed = "pro=\(options.enablePro),tag=\(tag),live=\(context.isLiveWindowMode)"
    return Self(knobs: Self.makeKnobs(), label: computed)
  }

  var body: some Scene {
    let label = self.label
    Window("Demo Primary", width: 520, height: 360) {
      ProbeSceneView(title: "main:\(label)")
    }
    .preferredTheme(.dark)
    .presentMode(.mailbox)
    .environment(\.sceneBadge, "primary-badge")
    .environment(\.reducedMotion, true)

    NamedScene("alt", description: "Alternate light scene with explicit size") {
      ProbeSceneView(title: "alt:\(label)")
    }
    .defaultSize(width: 440, height: 280)
    .preferredColorScheme(.light)
    .environment(\.sceneBadge, "alt-badge")

    NamedScene("compact-dark", description: "Compact dark scene") {
      ProbeSceneView(title: "compact:\(label)")
    }
    .defaultSize(width: 360, height: 240)
    .preferredTheme(.dark)
    .environment(\.sceneBadge, "compact-badge")
  }

  func formatSummary(for result: AppRunResult) -> String? {
    "demo-tooling-app done (scene: \(result.sceneName ?? "default"), label: \(label))"
  }

  private static func makeKnobs() -> InspectorKnobStore {
    let store = InspectorKnobStore()
    store.registerFloat(
      id: "demo.gain",
      value: 1.5,
      min: 0.0,
      max: 4.0,
      description: "Demo Gain",
      provenance: SourceProvenance()
    )
    return store
  }
}

private enum DeclarativeTestFS {
  static func uniquePath(prefix: String, ext: String) -> String {
    let pid = POSIXFileIO.currentProcessID()
    let suffix = UInt32.random(in: 100_000...999_999)
    return PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-p21-\(prefix)-\(pid)-\(suffix).\(ext)"
    )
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
}

// MARK: - Declarative ToolingApp & AppSceneCatalog Tests

@Suite("Declarative ToolingApp, AppSceneCatalog & Scaffolder", .serialized)
struct DeclarativeToolingAppTests {
  @Test("AppSceneCatalog.descriptors resolves multi-scene App and ToolingApp without duplicates")
  @AppActor
  func sceneCatalogDescriptorsAndDeduplication() {
    let plainDescriptors = AppSceneCatalog.descriptors(for: PlainShippingApp.self)
    #expect(plainDescriptors.map(\.name) == ["default", "dark-card"])
    #expect(plainDescriptors[0].description == "Shipping Main")
    #expect(plainDescriptors[1].description == "Dark card preview")

    let toolingDescriptors = AppSceneCatalog.descriptors(for: DemoToolingApp.self)
    #expect(toolingDescriptors.map(\.name) == ["default", "alt", "compact-dark"])
    #expect(toolingDescriptors[0].description == "Demo Primary")
    #expect(toolingDescriptors[1].description == "Alternate light scene with explicit size")

    let deduped = AppSceneCatalog.descriptors(for: DuplicateDefaultNameApp.self)
    #expect(deduped.map(\.name) == ["default", "extra"])
    #expect(deduped[0].description == "Explicit default scene")

    let entries = AppSceneCatalog.sceneEntries(for: DemoToolingApp())
    #expect(entries[0].defaultWidth == 520)
    #expect(entries[0].defaultHeight == 360)
    #expect(entries[0].defaultTheme?.colorScheme == .dark)
    #expect(entries[0].presentMode == .mailbox)
    #expect(entries[1].defaultWidth == 440)
    #expect(entries[1].defaultHeight == 280)
    #expect(entries[1].defaultTheme?.colorScheme == .light)
  }

  @Test("SerenaAppRunner.run handles --list-scenes, --help with ExtraOptions, and --scene capture")
  @AppActor
  func toolingAppListHelpAndCapture() async throws {
    LaunchCaptureStore.reset()

    let helpResult = try await SerenaAppRunner.run(DemoToolingApp.self, arguments: ["--help"])
    #expect(helpResult.exitCode == 0)
    #expect(helpResult.standardOutput.contains("demo-tooling-app"))
    #expect(helpResult.standardOutput.contains("Declarative ToolingApp verification fixture."))
    #expect(helpResult.standardOutput.contains("--enable-pro"))
    #expect(helpResult.standardOutput.contains("--workspace-tag"))
    #expect(helpResult.standardOutput.contains("--list-scenes"))
    #expect(LaunchCaptureStore.latest() == nil)

    let listResult = try await SerenaAppRunner.run(
      DemoToolingApp.self,
      arguments: ["--list-scenes"]
    )
    #expect(listResult.exitCode == 0)
    let listJSON = try JSONValue.parse(listResult.standardOutput)
    let names = listJSON.arrayValue?.compactMap { $0["name"]?.stringValue }
    #expect(names == ["default", "alt", "compact-dark"])

    let treePath = DeclarativeTestFS.uniquePath(prefix: "alt-tree", ext: "json")
    let snapPath = DeclarativeTestFS.uniquePath(prefix: "alt-snap", ext: "png")
    defer {
      POSIXFileIO.removeIfExists(at: treePath)
      POSIXFileIO.removeIfExists(at: snapPath)
    }

    let runResult = try await SerenaAppRunner.run(
      DemoToolingApp.self,
      arguments: [
        "--enable-pro",
        "--workspace-tag", "alpha",
        "--scene", "alt",
        "--tree", treePath,
        "--snap", snapPath,
        "--settle",
      ]
    )
    #expect(runResult.exitCode == 0)
    #expect(runResult.sceneName == "alt")
    #expect(runResult.writtenFiles == [snapPath, treePath])

    let capture = try #require(LaunchCaptureStore.latest())
    #expect(capture.enablePro)
    #expect(capture.workspaceTag == "alpha")
    #expect(!capture.isLiveWindowMode)
    #expect(capture.sceneArg == "alt")

    let pngMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: snapPath))
    #expect(pngMeta.width == 440)
    #expect(pngMeta.height == 280)

    let tree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: treePath))
    let summary = try #require(DeclarativeTestFS.findNode(in: tree, key: "probe-summary"))
    let labelText = try #require(summary["label"]?.stringValue)
    #expect(labelText.contains("alt:pro=true,tag=alpha,live=false"))
    #expect(labelText.contains("scheme=light"))
    #expect(labelText.contains("badge=alt-badge"))
  }

  @Test("ExtraOptions validation failure surfaces typed AppRunnerError.invalidCLIArgs")
  @AppActor
  func extraOptionsValidationFailure() async throws {
    do {
      _ = try await SerenaAppRunner.run(
        DemoToolingApp.self,
        arguments: ["--workspace-tag", "", "--headless"]
      )
      Issue.record("Expected invalidCLIArgs when ExtraOptions.validate() fails")
    } catch let error as AppRunnerError {
      if case .invalidCLIArgs(let cliError) = error {
        #expect(cliError.description.contains("--workspace-tag must not be empty."))
      } else {
        Issue.record("Unexpected AppRunnerError case: \(error)")
      }
    }

    do {
      _ = try await SerenaAppRunner.run(EmptyScenesApp.self, arguments: ["--headless"])
      Issue.record("Expected noScenesRegistered for EmptyScene app")
    } catch let error as AppRunnerError {
      #expect(error == .noScenesRegistered)
    }
  }

  @Test("Scene modifiers propagate into HeadlessSession and CLI --size/--theme take precedence")
  @AppActor
  func sceneModifiersAndCLIOverridePrecedence() async throws {
    let defaultTreePath = DeclarativeTestFS.uniquePath(prefix: "mod-default", ext: "json")
    let defaultSnapPath = DeclarativeTestFS.uniquePath(prefix: "mod-default", ext: "png")
    let overrideTreePath = DeclarativeTestFS.uniquePath(prefix: "mod-override", ext: "json")
    let overrideSnapPath = DeclarativeTestFS.uniquePath(prefix: "mod-override", ext: "png")
    defer {
      POSIXFileIO.removeIfExists(at: defaultTreePath)
      POSIXFileIO.removeIfExists(at: defaultSnapPath)
      POSIXFileIO.removeIfExists(at: overrideTreePath)
      POSIXFileIO.removeIfExists(at: overrideSnapPath)
    }

    _ = try await SerenaAppRunner.run(
      DemoToolingApp.self,
      arguments: ["--tree", defaultTreePath, "--snap", defaultSnapPath, "--settle"]
    )
    let defaultMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: defaultSnapPath))
    #expect(defaultMeta.width == 520)
    #expect(defaultMeta.height == 360)

    let defaultTree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: defaultTreePath))
    let defaultNode = try #require(
      DeclarativeTestFS.findNode(in: defaultTree, key: "probe-summary")
    )
    let defaultLabel = try #require(defaultNode["label"]?.stringValue)
    #expect(defaultLabel.contains("scheme=dark"))
    #expect(defaultLabel.contains("badge=primary-badge"))
    #expect(defaultLabel.contains("rm=true"))

    _ = try await SerenaAppRunner.run(
      DemoToolingApp.self,
      arguments: [
        "--scene", "compact-dark",
        "--size", "300x200",
        "--theme", "light",
        "--tree", overrideTreePath,
        "--snap", overrideSnapPath,
        "--settle",
      ]
    )
    let overrideMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: overrideSnapPath))
    #expect(overrideMeta.width == 300)
    #expect(overrideMeta.height == 200)

    let overrideTree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: overrideTreePath))
    let overrideNode = try #require(
      DeclarativeTestFS.findNode(in: overrideTree, key: "probe-summary")
    )
    let overrideLabel = try #require(overrideNode["label"]?.stringValue)
    #expect(overrideLabel.contains("scheme=light"))
    #expect(overrideLabel.contains("badge=compact-badge"))
  }

  @Test("SerenaAppRunner.run supports plain App types and ToolingApp knobs over inspector socket")
  @AppActor
  func plainAppHeadlessRunAndToolingAppKnobs() async throws {
    let treePath = DeclarativeTestFS.uniquePath(prefix: "plain-tree", ext: "json")
    let snapPath = DeclarativeTestFS.uniquePath(prefix: "plain-snap", ext: "png")
    let sockPath = DeclarativeTestFS.uniquePath(prefix: "tooling-knobs", ext: "sock")
    defer {
      POSIXFileIO.removeIfExists(at: treePath)
      POSIXFileIO.removeIfExists(at: snapPath)
      POSIXFileIO.removeIfExists(at: sockPath)
    }

    let plainResult = try await SerenaAppRunner.run(
      PlainShippingApp.self,
      arguments: ["--scene", "dark-card", "--tree", treePath, "--snap", snapPath, "--settle"]
    )
    #expect(plainResult.exitCode == 0)
    #expect(plainResult.sceneName == "dark-card")

    let pngMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: snapPath))
    #expect(pngMeta.width == 480)
    #expect(pngMeta.height == 300)

    let tree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: treePath))
    let summary = try #require(DeclarativeTestFS.findNode(in: tree, key: "probe-summary"))
    let labelText = try #require(summary["label"]?.stringValue)
    #expect(labelText.contains("dark-card|scheme=dark|badge=dark-card-env"))

    let knobIDs = Mutex<[String]>([])
    let inspResult = try await SerenaAppRunner.run(
      DemoToolingApp.self,
      arguments: ["--inspector-sock", sockPath],
      onInspectorReady: { _, _ in
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: sockPath))
        do {
          let response = try await client.call(method: "knob.list")
          let ids = response["knobs"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
          knobIDs.withLock { $0 = ids }
          await client.close()
        } catch {
          await client.close()
          throw error
        }
      }
    )
    #expect(inspResult.exitCode == 0)
    #expect(knobIDs.withLock { $0 } == ["demo.gain"])
  }

  @Test("Synchronous SerenaAppRunner.launch drives live window mode with scene metadata")
  func synchronousLaunchLiveWindowAndContext() async throws {
    LaunchCaptureStore.reset()
    let seenConfig = Mutex<WindowConfig?>(nil)
    let controller = LiveWindowController()

    let result = try await runToolingOffCooperativePool(name: "test.tooling.live") {
      try SerenaAppRunner.launchWithHooks(
        DemoToolingApp.self,
        arguments: ["--enable-pro", "--workspace-tag", "win", "--window"],
        dropExecutableName: false,
        windowFactory: { config in
          seenConfig.withLock { $0 = config }
          return MockLiveWindowHost(config: config)
        },
        controller: controller,
        onReady: { liveController, _ in
          liveController.requestStop()
        }
      )
    }

    #expect(result.exitCode == 0)
    #expect(result.sceneName == "default")
    #expect(result.liveWindowStats != nil)

    let capture = try #require(LaunchCaptureStore.latest())
    #expect(capture.enablePro)
    #expect(capture.workspaceTag == "win")
    #expect(capture.isLiveWindowMode)

    let windowCfg = try #require(seenConfig.withLock { $0 })
    #expect(windowCfg.title == "Demo Primary")
    #expect(windowCfg.width == 520)
    #expect(windowCfg.height == 360)
  }

  @Test(
    "ProjectScaffolder emits declarative @main ToolingApp in <Name>App.swift with zero main.swift"
  )
  func scaffolderEmitsDeclarativeToolingApp() throws {
    let pid = POSIXFileIO.currentProcessID()
    let token = UInt32.random(in: 100_000...999_999)
    let root = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-p21-scaffold-\(pid)-\(token)"
    )
    try PackageFileSystem.createDirectory(at: root)
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    for template in InitTemplate.allCases {
      let name: String
      switch template {
      case .counter: name = "LaunchCounter"
      case .workspace: name = "LaunchWorkspace"
      case .settings: name = "LaunchSettings"
      case .threePane: name = "LaunchThreePane"
      case .spotlightHUD: name = "LaunchSpotlightHUD"
      }
      let dir = PackageFileSystem.joinPath(root, name)
      let result = try ProjectScaffolder.scaffold(
        InitOptions(name: name, outputDirectory: dir, template: template)
      )
      let appFile = PackageFileSystem.joinPath(dir, "Sources/\(name)/\(name)App.swift")
      let mainFile = PackageFileSystem.joinPath(dir, "Sources/\(name)/main.swift")

      #expect(result.writtenFiles.contains(appFile))
      #expect(POSIXFileIO.fileExists(at: appFile))
      #expect(!POSIXFileIO.fileExists(at: mainFile))

      let source = try POSIXFileIO.readUTF8(at: appFile)
      #expect(source.contains("@main"))
      #expect(source.contains("struct \(name)App: ToolingApp"))
      #expect(source.contains("static let executableName = \"\(name)\""))
      if template == .spotlightHUD {
        #expect(source.contains("OverlayPanel("))
        #expect(source.contains("MenuBarExtra("))
      } else {
        #expect(source.contains("Window(\"\(name)\""))
      }
      #expect(!source.contains("static func main("))
    }
  }
}
