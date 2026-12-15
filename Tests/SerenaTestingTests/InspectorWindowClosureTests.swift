import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaAppTooling

private struct InspectorTwoWindowApp: ToolingApp {
  nonisolated static let presses = Atomic<Int>(0)

  var body: some Scene {
    Window("Primary", id: "primary", width: 150, height: 80) {
      Button("Add") { _ = Self.presses.wrappingAdd(1, ordering: .relaxed) }
        .id("add")
        .accessibilityLabel("Add")
    }
    Window("Sibling", id: "sibling", width: 150, height: 80) { Text("Sibling") }
  }
}

@Suite("Controller-driven inspector window teardown")
struct InspectorWindowClosureTests {
  @Test("A retained inspector cannot invoke a closed primary while its sibling remains open")
  func controllerClose() async throws {
    let socket = "\(POSIXFileIO.temporaryDirectory)/rc-\(UInt64.random(in: .min ... .max)).sock"
    defer { POSIXFileIO.removeIfExists(at: socket) }
    let result = try await runToolingOffCooperativePool {
      try SerenaAppRunner.launchWithHooks(
        InspectorTwoWindowApp.self,
        arguments: ["--window", "--inspector-sock", socket],
        useMockLaunchContext: true, windowFactory: { MockLiveWindowHost(config: $0) },
        onReady: { controller, handles in
          defer { controller.requestStop() }
          try #require(handles.map(\.windowID) == ["primary", "sibling"])
          let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socket))
          do {
            try await Self.verifyClosedWindow(client: client, handles: handles)
          } catch {
            await client.close()
            throw error
          }
          await client.close()
        }
      )
    }
    #expect(result.exitCode == 0)
    #expect(InspectorTwoWindowApp.presses.load(ordering: .relaxed) == 0)
  }

  private static func verifyClosedWindow(
    client: InspectorClient, handles: [DesktopWindowHandle]
  ) async throws {
    let tree = try await client.call(method: "tree.dump")
    let revision = try #require(tree["semanticRevision"])
    let button = try #require(LiveTestHelpers.findNode(in: tree, key: "add")?["id"])
    let primary = handles[0]
    primary.controller.requestClose(windowID: primary.windowID)
    try await LiveTestHelpers.waitUntil { !primary.host.windowState.isOpen }
    try #require(!primary.host.windowState.isOpen)
    #expect(handles[1].host.windowState.isOpen)
    do {
      _ = try await client.call(
        method: "action.invoke",
        params: .object([
          "nodeID": button, "action": .string("press"), "expectedRevision": revision,
        ])
      )
      Issue.record("Action accepted after controller closed primary")
    } catch let error as JSONRPCError {
      #expect(error.code == JSONRPCError.staleRevision)
      #expect(error.data?["reason"] == .string("windowClosed"))
      #expect(error.message.contains("Reconnect to a live window"))
    }
  }
}
