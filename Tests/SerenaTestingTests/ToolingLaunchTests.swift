import SerenaCore
import SerenaDesktop
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaAppTooling

private final class LaunchLifetime: Sendable {
  static let alive = Mutex(false)

  init() { Self.alive.withLock { $0 = true } }
  deinit { Self.alive.withLock { $0 = false } }
}

private struct SlimLifetimeApp: App {
  private let lifetime = LaunchLifetime()

  var body: some Scene {
    Window("Uncaptured", id: "slim", width: 100, height: 80) { Text("slim") }
  }
}

private struct LaunchIdentityApp: ToolingApp {
  nonisolated static let resolutions = Mutex(0)
  private let lifetime = LaunchLifetime()

  var body: some Scene {
    let id = Self.resolutions.withLock { counter in
      counter += 1
      return "catalog-\(counter)"
    }
    Window("Primary", id: id, width: 100, height: 80) { Text(id) }
    Window("Secondary", id: "other", width: 100, height: 80) { Text("other") }
  }
}

private struct AsyncHeadlessApp: ToolingApp {
  private let sceneID: String

  init() { sceneID = "sync" }
  private init(sceneID: String) { self.sceneID = sceneID }

  static func makeHeadlessApp(
    options: EmptyLaunchOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    let id = await MainActor.run { context.args.title ?? "async" }
    return Self(sceneID: id)
  }

  var body: some Scene {
    let id = sceneID
    Window("Headless", id: id) { Text(id) }
  }
}

@Suite("Tooling launch boundaries", .serialized)
struct ToolingLaunchTests {
  @Test("A slim app survives native teardown and the asynchronous headless inspector")
  func slimLifetime() async throws {
    let retained = Mutex(false)
    _ = try await runToolingOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { SlimLifetimeApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: false, useMockLaunchContext: true),
        windowFactory: { config in
          MockLiveWindowHost(config: config) {
            let alive = LaunchLifetime.alive.withLock { $0 }
            retained.withLock { $0 = alive }
          }
        },
        onWindowsReady: { handles in handles.first?.controller.requestStop() }
      )
    }
    #expect(retained.withLock { $0 })
    let socket = "\(POSIXFileIO.temporaryDirectory)/sl-\(UInt64.random(in: 0...UInt64.max)).sock"
    defer { POSIXFileIO.removeIfExists(at: socket) }
    retained.withLock { $0 = false }
    _ = try await SerenaAppRunner.run(
      SlimLifetimeApp.self,
      arguments: ["--inspector-sock", socket],
      onInspectorReady: { _, _ in
        let alive = LaunchLifetime.alive.withLock { $0 }
        retained.withLock { $0 = alive }
      }
    )
    #expect(retained.withLock { $0 })
  }

  @Test("A full catalog resolves once and retains the app through native teardown")
  func launchIdentity() async throws {
    let socket = "\(POSIXFileIO.temporaryDirectory)/sl-\(UInt64.random(in: 0...UInt64.max)).sock"
    defer { POSIXFileIO.removeIfExists(at: socket) }
    let windows = Mutex<[String]>([])
    let scenes = Mutex<[String]>([])
    let active = Mutex<String?>(nil)
    let retained = Mutex<[Bool]>([])
    let result = try await runToolingOffCooperativePool {
      try SerenaAppRunner.launchWithHooks(
        LaunchIdentityApp.self,
        arguments: ["--window", "--inspector-sock", socket],
        useMockLaunchContext: true,
        windowFactory: { config in
          MockLiveWindowHost(config: config) {
            let alive = LaunchLifetime.alive.withLock { $0 }
            retained.withLock { $0.append(alive) }
          }
        },
        onReady: { controller, handles in
          windows.withLock { $0 = handles.map(\.windowID) }
          controller.requestStop()
        },
        onInspectorReady: { _, _ in
          let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socket))
          do {
            let response = try await client.call(method: "scene.list")
            active.withLock { $0 = response["activeScene"]?.stringValue }
            scenes.withLock {
              $0 = response["scenes"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
            }
          } catch {
            await client.close()
            throw error
          }
          await client.close()
        }
      )
    }
    #expect(LaunchIdentityApp.resolutions.withLock { $0 } == 1)
    #expect(retained.withLock { $0 } == [true, true])
    #expect(result.sceneName == "catalog-1")
    #expect(active.withLock { $0 } == result.sceneName)
    #expect(scenes.withLock { $0 } == ["catalog-1", "other"])
    #expect(windows.withLock { $0 } == scenes.withLock { $0 })
  }

  @Test("Headless capture can await the main actor; scene discovery is synchronous")
  @AppActor
  func asyncFactory() async throws {
    let capture = try await SerenaAppRunner.run(
      AsyncHeadlessApp.self, arguments: ["--headless", "--title", "prepared"]
    )
    #expect(capture.sceneName == "prepared")
    let list = try await SerenaAppRunner.run(AsyncHeadlessApp.self, arguments: ["--list-scenes"])
    let names = try JSONValue.parse(list.standardOutput).arrayValue?.compactMap {
      $0["name"]?.stringValue
    }
    #expect(names == ["sync"])
  }

  @Test("Invalid launches reject before reading tokens or evaluating scene configuration")
  @AppActor
  func rejectBeforePreparing() async throws {
    let configured = Mutex(false)
    let scene = AppSceneEntry(
      name: "probe",
      applyEnvironment: { _ in configured.withLock { $0 = true } },
      makeRoot: { Text("Probe") }
    )
    let tokens = ["--hot-tokens", "/missing/launch-test-tokens.json"]
    #expect(throws: SerenaAppRunner.headlessLaunchError) {
      try SerenaAppRunner.launch(scenes: [scene], arguments: ["probe", "--headless"] + tokens)
    }
    #expect(throws: DesktopAppError.self) {
      try SerenaAppRunner.launch(scenes: [scene], arguments: ["probe", "--window"] + tokens)
    }
    let list = try await runToolingOffCooperativePool {
      try SerenaAppRunner.launch(scenes: [scene], arguments: ["probe", "--list-scenes"] + tokens)
    }
    #expect(list.standardOutput.contains("probe"))
    #expect(!configured.withLock { $0 })
  }

  @Test("Native startup rejects synchronous wrappers inside AppActor before any wait")
  @AppActor
  func rejectAsyncLaunch() async {
    #expect(!MainThreadAwaiter.canBlockForLaunch(nativeWindow: false))
    #expect(throws: DesktopAppError.self) {
      try SerenaAppRunner.launch(
        AsyncHeadlessApp.self, arguments: ["--window"], dropExecutableName: false
      )
    }
    #expect(throws: DesktopAppError.self) {
      try DesktopAppLauncher.launch { AsyncHeadlessApp() }
    }
  }

  #if canImport(Darwin)
    @Test("A native worker outside a Swift task is still not OS Thread 0")
    func rejectNonMainThread() async throws {
      let allowed = try await runToolingOffCooperativePool {
        MainThreadAwaiter.canBlockForLaunch(nativeWindow: true)
      }
      #expect(!allowed)
    }
  #endif
}
