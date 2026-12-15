import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaInspector
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@testable import SerenaAppTooling

private struct DraftPayload: Hashable, Sendable { let title: String }

private struct MixedCatalogApp: ToolingApp {
  static let executableName = "mixed-catalog"
  var body: some Scene {
    Window("Main", id: "main", width: 320, height: 220) { Text("main").id("main-node") }
    WindowGroup("Utility", id: "utility", width: 320, height: 220, autoOpen: false) {
      Text("utility").id("utility-node")
    }
    WindowGroup("Composer", id: "composer", for: DraftPayload.self, width: 400, height: 280) {
      Text($0.title).id("composer-live")
    }
    WindowGroup("Typed", for: DraftPayload.self) { Text($0.title) }
    WindowGroup("Override", id: "override", for: DraftPayload.self) { Text($0.title) }
    NamedScene("override", description: "Preview override") {
      Text("synthetic").id("override-node")
    }
    .defaultSize(width: 400, height: 280)
  }
}

private struct CollisionAndDefaultApp: ToolingApp {
  static let executableName = "collision-default"
  var body: some Scene {
    WindowGroup("ParamMain", id: "main", for: DraftPayload.self) { Text($0.title) }
    WindowGroup("ParamShared", id: "shared", for: DraftPayload.self) { Text($0.title) }
    Window("StaticShared", id: "shared", width: 300, height: 200) {
      Text("static").id("shared-node")
    }
    NamedScene("default", description: "Named default") { Text("def").id("default-node") }
  }
}

private struct PayloadOnlyApp: ToolingApp {
  static let executableName = "payload-only"
  var body: some Scene {
    WindowGroup("Only", id: "only", for: DraftPayload.self) { Text($0.title) }
  }
}

private struct DaemonPayloadOnlyApp: ToolingApp {
  static let executableName = "daemon-payload-only"
  var body: some Scene {
    WindowGroup("Only", id: "only", for: DraftPayload.self) { Text($0.title) }.daemonMode(true)
  }
}

private enum LiveSpawnLog {
  static let titles = Mutex<[String]>([])
}

private struct LiveOpenApp: ToolingApp {
  static let executableName = "live-open"
  var body: some Scene {
    Window("Main", id: "main", width: 320, height: 220) { LiveOpenButton() }
    WindowGroup("Composer", id: "composer", for: DraftPayload.self, width: 360, height: 240) { d in
      Text(d.title).onAppear { LiveSpawnLog.titles.withLock { $0.append(d.title) } }
    }
  }
}

private struct LiveOpenButton: View {
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    Button("Open") { openWindow(id: "composer", value: DraftPayload(title: "Live Draft")) }
      .frame(width: 120, height: 32).id("open-composer")
  }
}

@Suite("Parameterized WindowGroup Scene Catalog", .serialized)
struct ParameterizedWindowSceneCatalogTests {
  @Test("Excludes payload windows unless overridden, preserves no-payload groups, runs --scene")
  @AppActor
  func exclusionOverrideAndNoPayloadScenes() async throws {
    let catalog = AppSceneCatalog.resolve(MixedCatalogApp())
    #expect(catalog.windows.count == 5)
    let expected = ["default", "utility", "override"]
    #expect(AppSceneCatalog.sceneEntries(from: catalog).map(\.name) == expected)

    let list = try await SerenaAppRunner.run(MixedCatalogApp.self, arguments: ["--list-scenes"])
    let names = try JSONValue.parse(list.standardOutput).arrayValue?.compactMap {
      $0["name"]?.stringValue
    }
    #expect(names == expected)

    await #expect(throws: AppRunnerError.unknownScene(name: "composer", available: expected)) {
      _ = try await SerenaAppRunner.run(
        MixedCatalogApp.self, arguments: ["--scene", "composer", "--headless"]
      )
    }

    let checks = [
      ("utility", "utility-node", "utility"),
      ("override", "override-node", "synthetic"),
    ]
    for (scene, key, label) in checks {
      let path = LiveTestHelpers.uniquePath(prefix: scene, ext: "json")
      defer { POSIXFileIO.removeIfExists(at: path) }
      let run = try await SerenaAppRunner.run(
        MixedCatalogApp.self, arguments: ["--scene", scene, "--tree", path, "--settle"]
      )
      #expect(run.exitCode == 0 && run.sceneName == scene)
      let tree = try JSONValue.parse(try POSIXFileIO.readUTF8(at: path))
      #expect(LiveTestHelpers.findNode(in: tree, key: key)?["label"] == .string(label))
    }
  }

  @Test("Collisions, default promotion, and payload-only apps")
  @AppActor
  func collisionsDefaultAndPayloadOnly() async throws {
    let entries = AppSceneCatalog.sceneEntries(for: CollisionAndDefaultApp())
    #expect(entries.map(\.name) == ["default", "shared"])
    #expect(entries.first?.description == "Named default")
    #expect(entries.last?.description == "StaticShared")
    let defRun = try await SerenaAppRunner.run(
      CollisionAndDefaultApp.self, arguments: ["--headless"]
    )
    #expect(defRun.sceneName == "default")

    #expect(AppSceneCatalog.resolve(PayloadOnlyApp()).windows.count == 1)
    #expect(AppSceneCatalog.sceneEntries(for: PayloadOnlyApp()).isEmpty)
    let list = try await SerenaAppRunner.run(PayloadOnlyApp.self, arguments: ["--list-scenes"])
    #expect(try JSONValue.parse(list.standardOutput).arrayValue?.isEmpty == true)
    await #expect(throws: AppRunnerError.noScenesRegistered) {
      _ = try await SerenaAppRunner.run(PayloadOnlyApp.self, arguments: ["--headless"])
    }
  }

  @Test("Live native launch still spawns excluded payload WindowGroup via openWindow(id:value:)")
  func liveNativeCatalogPreservesParameterizedWindow() async throws {
    LiveSpawnLog.titles.withLock { $0.removeAll() }
    let runnable = await Task { @AppActor in
      AppSceneCatalog.sceneEntries(for: LiveOpenApp()).map(\.name)
    }.value
    #expect(runnable == ["default"])

    let titles = Mutex<[String]>([])
    let result = try await runToolingOffCooperativePool(name: "test.tooling.paramlive") {
      try SerenaAppRunner.launchWithHooks(
        LiveOpenApp.self,
        arguments: ["--window"],
        dropExecutableName: false,
        useMockLaunchContext: true,
        windowFactory: { cfg in
          titles.withLock { $0.append(cfg.title) }
          return MockLiveWindowHost(config: cfg)
        },
        onReady: { controller, handles in
          let main = try #require(handles.first)
          #expect(await main.appHost.invokeSemanticAction(.press, on: "open-composer"))
          try await LiveTestHelpers.waitUntil { LiveSpawnLog.titles.withLock { !$0.isEmpty } }
          controller.requestStop()
        }
      )
    }
    #expect(result.exitCode == 0 && result.liveWindowStats?.windowsOpened == 2)
    #expect(titles.withLock { $0 } == ["Main", "Composer"])
    #expect(LiveSpawnLog.titles.withLock { $0 } == ["Live Draft"])
  }

  @Test("Daemon typed-only app launches live with zero windows while keeping tooling scenes empty")
  func daemonPayloadOnlyLaunchesLiveWithoutSynthesizingScene() async throws {
    let list = try await Task { @AppActor in
      try await SerenaAppRunner.run(DaemonPayloadOnlyApp.self, arguments: ["--list-scenes"])
    }.value
    #expect(try JSONValue.parse(list.standardOutput).arrayValue?.isEmpty == true)
    await #expect(throws: AppRunnerError.noScenesRegistered) {
      _ = try await Task { @AppActor in
        try await SerenaAppRunner.run(DaemonPayloadOnlyApp.self, arguments: ["--headless"])
      }.value
    }

    let hostsCreated = Mutex(0)
    let readyHandleCount = Mutex<Int?>(nil)
    let result = try await runToolingOffCooperativePool(name: "test.tooling.paramdaemon") {
      try SerenaAppRunner.launchWithHooks(
        DaemonPayloadOnlyApp.self,
        arguments: ["--window"],
        dropExecutableName: false,
        useMockLaunchContext: true,
        windowFactory: { cfg in
          hostsCreated.withLock { $0 += 1 }
          return MockLiveWindowHost(config: cfg)
        },
        onReady: { controller, handles in
          readyHandleCount.withLock { $0 = handles.count }
          controller.requestStop()
        }
      )
    }
    #expect(result.exitCode == 0)
    #expect(result.liveWindowStats?.windowsOpened == 0)
    #expect(hostsCreated.withLock { $0 } == 0)
    #expect(readyHandleCount.withLock { $0 } == 0)
  }
}
