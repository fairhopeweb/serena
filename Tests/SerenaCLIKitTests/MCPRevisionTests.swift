import SerenaCore
import SerenaInspector
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaCLIKit

@AppActor
private final class PressLog {
  var count = 0
}

private struct MCPRevisionButton: View {
  let log: PressLog

  var body: some View {
    Button("Add") { log.count += 1 }
      .id("add")
      .accessibilityLabel("Add")
  }
}

/// Drop the reply after the actual host dispatched the press, without closing the listener.
private struct InterruptedReply: InspectorTarget {
  let adapter: AppHostInspectorAdapter<MCPRevisionButton>
  let firstRequest: AsyncStream<Void>.Continuation
  let release: AsyncStream<Void>

  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    let result = try await adapter.handle(method: method, params: params)
    firstRequest.yield(())
    for await _ in release {}
    return result
  }
}

@AppActor
private final class RevisionConnection {
  private nonisolated let port = Atomic<Int>(0)
  private lazy var transport = ReconnectingMCPInspectorTransport(
    endpointResolver: { [weak self] in
      guard let self else { throw CancellationError() }
      return .loopbackTCP(port: port.load(ordering: .acquiring))
    },
    initialBackoff: .zero
  )

  func close() async {
    await transport.close()
  }

  func withWindow<T>(
    _ host: SerenaAppHost<MCPRevisionButton>, _ body: () async throws -> T
  ) async throws -> T {
    let server = InspectorServer(
      transport: .loopbackTCP(), target: AppHostInspectorAdapter(host: host))
    let task = Task { try await server.run() }
    do {
      _ = try await server.waitUntilListening()
      let boundPort = try #require(server.boundPort)
      port.store(boundPort, ordering: .releasing)
      let result = try await body()
      task.cancel()
      _ = await task.result
      return result
    } catch {
      task.cancel()
      _ = await task.result
      throw error
    }
  }

  func call(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
    let request = JSONRPCRequest(id: .int(1), method: method, params: params)
    let line = try #require(await MCPServerBridge.handleLine(request.encode(), client: transport))
    let response = try JSONRPCResponse.parse(line)
    return try #require(response.result)
  }

  func tool(
    _ name: String, arguments: [String: JSONValue] = [:], isError: Bool = false
  ) async throws -> JSONValue {
    let result = try await call(
      "tools/call", params: .object(["name": .string(name), "arguments": .object(arguments)])
    )
    #expect((result["isError"] == .bool(true)) == isError)
    let text = try #require(result["content"]?[0]?["text"]?.stringValue)
    return try JSONValue.parse(text)
  }
}

@Suite("MCP semantic revisions across live reconnects")
@AppActor
struct MCPRevisionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("MCP tools advertise an optional expectedRevision string copied from serena_tree_dump")
  func schema() async throws {
    let connection = RevisionConnection()
    let list = try await connection.call("tools/list")
    await connection.close()
    let tools = try #require(list["tools"]?.arrayValue)
    let action = try #require(tools.first { $0["name"] == .string("serena_action_invoke") })
    let schema = try #require(action["inputSchema"])
    #expect(schema["properties"]?["expectedRevision"]?["type"] == .string("string"))
    #expect(schema["required"]?.arrayValue == [.string("action")])
    let tree = try #require(tools.first { $0["name"] == .string("serena_tree_dump") })
    #expect(tree["description"]?.stringValue?.contains("semanticRevision") == true)
  }

  @Test("A reconnect keeps the same window valid but fences a recreated window's reused node ID")
  func reconnect() async throws {
    let connection = RevisionConnection()
    do {
      try await exerciseReconnect(connection)
    } catch {
      await connection.close()
      throw error
    }
    await connection.close()
  }

  @Test("A lost action reply never replays an unobserved effect", .timeLimit(.minutes(1)))
  func ambiguousDelivery() async throws {
    let log = PressLog()
    let host = await makeWindow(log)
    let adapter = AppHostInspectorAdapter(host: host)
    let tree = try await adapter.handle(method: "tree.dump", params: nil)
    let revision = try #require(tree["semanticRevision"])
    let (sent, notify) = AsyncStream<Void>.makeStream()
    let (release, finish) = AsyncStream<Void>.makeStream()
    defer { finish.finish() }
    let target = InterruptedReply(adapter: adapter, firstRequest: notify, release: release)
    let server = InspectorServer(transport: .loopbackTCP(), target: target)
    let task = Task { try await server.run() }
    defer { task.cancel() }
    _ = try await server.waitUntilListening()
    let endpoint = InspectorTransport.loopbackTCP(port: try #require(server.boundPort))
    let client = try await InspectorClient.connect(to: endpoint)
    let connections = Atomic<Int>(0)
    let transport = ReconnectingMCPInspectorTransport(
      connector: {
        if connections.wrappingAdd(1, ordering: .relaxed).oldValue == 0 { return client }
        return try await InspectorClient.connect(to: endpoint)
      },
      maxReconnectAttempts: 2, initialBackoff: .zero
    )
    let call = Task {
      try await transport.call(
        method: "action.invoke",
        params: .object([
          "key": .string("add"), "action": .string("press"), "commit": .bool(false),
          "expectedRevision": revision,
        ])
      )
    }
    for await _ in sent { break }
    #expect(log.count == 1)
    #expect(!host.needsCommit)
    await client.close()
    finish.finish()
    do {
      _ = try await call.value
      Issue.record("Retried a possibly delivered action")
    } catch let error as JSONRPCError {
      #expect(error.code == JSONRPCError.actionDeliveryUnknown)
      #expect(error.message.contains("Do not replay"))
    }
    #expect(connections.load(ordering: .relaxed) == 1)
    #expect(log.count == 1)
    await transport.close()
    task.cancel()
    _ = await task.result
  }

  private func makeWindow(_ log: PressLog) async -> SerenaAppHost<MCPRevisionButton> {
    let host = await SerenaAppHost.start(root: MCPRevisionButton(log: log), width: 100, height: 50)
    await host.commit(at: 0)
    return host
  }

  private func exerciseReconnect(_ connection: RevisionConnection) async throws {
    let first = PressLog()
    let original = await makeWindow(first)
    let tree = try await connection.withWindow(original) {
      try await connection.tool("serena_tree_dump")
    }
    let revision = try #require(tree["semanticRevision"])
    let button = try #require(original.nodeID(forKey: "add"))
    let nodeID = JSONValue.string(String(button.rawValue))
    #expect(tree["tree"]?["id"] == nodeID)
    let action: [String: JSONValue] = [
      "nodeID": nodeID, "action": .string("press"), "expectedRevision": revision,
      "commit": .bool(false),
    ]
    try await connection.withWindow(original) {
      let resource = try await connection.call(
        "resources/read", params: .object(["uri": .string("serena://tree")])
      )
      let raw = try #require(resource["contents"]?[0]?["text"]?.stringValue)
      let reattached = try JSONValue.parse(raw)
      #expect(reattached["windowID"] == tree["windowID"])
      #expect(reattached["semanticRevision"] == revision)
      let invoked = try await connection.tool("serena_action_invoke", arguments: action)
      #expect(invoked["invoked"] == .bool(true))
      #expect(first.count == 1)
    }
    let second = PressLog()
    let recreated = await makeWindow(second)
    #expect(recreated.nodeID(forKey: "add") == button)
    #expect(recreated.session.commitCount == original.session.commitCount)
    try await connection.withWindow(recreated) {
      // Reconnect on the guarded action itself, before any read of the recreated window.
      let error = try await connection.tool(
        "serena_action_invoke", arguments: action, isError: true)
      #expect(error["code"]?.intValue == JSONRPCError.staleRevision)
      #expect(error["data"]?["refreshTool"] == .string("serena_tree_dump"))
      #expect(first.count == 1)
      #expect(second.count == 0)
      let current = try await connection.tool("serena_tree_dump")
      #expect(current["windowID"] != tree["windowID"])
      #expect(current["semanticRevision"] != revision)
      var refreshed = action
      let currentRevision = try #require(current["semanticRevision"])
      refreshed["expectedRevision"] = currentRevision
      let invoked = try await connection.tool("serena_action_invoke", arguments: refreshed)
      #expect(invoked["invoked"] == .bool(true))
      #expect(second.count == 1)
    }
  }
}
