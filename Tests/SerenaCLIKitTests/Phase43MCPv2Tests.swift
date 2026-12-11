import Observation
import SerenaAppTooling
import SerenaCore
import SerenaInspector
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@testable import SerenaCLIKit

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

@AppActor
@Observable
private final class Phase43MCPModel {
  var count: Int = 0
}

private struct Phase43MCPView: View {
  let model: Phase43MCPModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(spacing: theme.spacing.md) {
      Text("Count: \(model.count)").font(theme.typography.headline).id("mcp2-count")
      Button("Increment") { model.count += 1 }
        .frame(minWidth: 120, minHeight: 36)
        .id("mcp2-inc-btn")
    }
    .padding(theme.spacing.lg)
    .background(theme.palette.surface)
    .id("mcp2-root")
  }
}

private struct OfflineFailingTransport: MCPInspectorTransport {
  enum OfflineError: Error { case shouldNotBeCalled }
  func call(method: String, params: JSONValue?) async throws -> JSONValue {
    throw OfflineError.shouldNotBeCalled
  }
}

private final class GenerationPingTarget: InspectorTarget {
  let generation: Int64
  init(generation: Int64) { self.generation = generation }
  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    .object(["generation": .int(generation), "method": .string(method)])
  }
}

@safe
private enum Phase43TestFS {
  static func makeTempDir(prefix: String) throws -> String {
    let path = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "\(prefix)-\(POSIXFileIO.currentProcessID())-\(UInt32.random(in: 100_000...999_999))"
    )
    try PackageFileSystem.createDirectory(at: path)
    return path
  }

  static func removeTree(_ path: String) {
    try? PackageFileSystem.removeItemIfExists(at: path)
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    static func makeFIFO(at path: String) -> Bool {
      path.withCString { ptr in unsafe mkfifo(ptr, 0o600) == 0 }
    }
  #endif

  @AppActor
  static func makeAdapter() async -> (AppHostInspectorAdapter<Phase43MCPView>, Phase43MCPModel) {
    let model = Phase43MCPModel()
    let host = await SerenaAppHost.start(
      root: Phase43MCPView(model: model), width: 240, height: 160, scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try? await adapter.commitAndRender(recordTrace: false)
    return (adapter, model)
  }

  static func withLoopbackTransport(
    _ body: (any MCPInspectorTransport) async throws -> Void
  ) async throws {
    let (adapter, _) = await makeAdapter()
    let server = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0), target: adapter
    )
    let task = Task { try await server.run() }
    defer { task.cancel() }
    _ = try await server.waitUntilListening()
    let port = try #require(server.boundPort)
    let client = try await InspectorClient.connect(to: .loopbackTCP(host: "127.0.0.1", port: port))
    let transport = LiveMCPInspectorTransport(client: client)
    defer { Task { await transport.close() } }
    try await body(transport)
  }

  static func callMCP(
    method: String,
    params: JSONValue? = nil,
    transport: any MCPInspectorTransport,
    workspacePath: String? = nil,
    id: Int64 = 1
  ) async throws -> JSONRPCResponse {
    let line = JSONRPCRequest(id: .int(id), method: method, params: params).encode()
    let raw = try #require(
      await MCPServerBridge.handleLine(line, client: transport, workspacePath: workspacePath)
    )
    return try JSONRPCResponse.parse(raw)
  }

  static func callTool(
    _ name: String,
    arguments: [String: JSONValue] = [:],
    transport: any MCPInspectorTransport,
    workspacePath: String? = nil,
    id: Int64 = 1
  ) async throws -> JSONRPCResponse {
    try await callMCP(
      method: "tools/call",
      params: .object(["name": .string(name), "arguments": .object(arguments)]),
      transport: transport,
      workspacePath: workspacePath,
      id: id
    )
  }
}

@Suite("Wave 43A: MCP v2 Multimodal Server, Discovery, & Backoff Reconnect")
struct Phase43MCPv2Tests {
  init() { ensureTestGPUBackendRegistered() }
  @Test("All 4 visual MCP tools return native type:image PNG with zero base64 in type:text")
  func multimodalImageBlocksContainZeroBase64InText() async throws {
    try await Phase43TestFS.withLoopbackTransport { transport in
      let capResp = try await Phase43TestFS.callTool("serena_capture_png", transport: transport)
      let capBase64 = try verifyImageAndCleanText(
        response: capResp, expectedWidth: 240, expectedHeight: 160
      )

      let overlayResp = try await Phase43TestFS.callTool(
        "serena_layout_overlay", transport: transport
      )
      _ = try verifyImageAndCleanText(
        response: overlayResp, expectedWidth: 240, expectedHeight: 160
      )
      let overlayMeta = try JSONValue.parse(
        try #require(overlayResp.result?["content"]?[1]?["text"]?.stringValue)
      )
      #expect((overlayMeta["nodeCount"]?.intValue ?? 0) > 0)

      let stripResp = try await Phase43TestFS.callTool(
        "serena_capture_strip",
        arguments: ["frameCount": .int(2), "stepSeconds": .double(0.05)],
        transport: transport
      )
      _ = try verifyImageAndCleanText(
        response: stripResp, expectedWidth: 240 * 2 + 2, expectedHeight: 160
      )

      let diffResp = try await Phase43TestFS.callTool(
        "serena_pixel_diff",
        arguments: ["baselineBase64": .string(capBase64), "includeDiffPng": .bool(true)],
        transport: transport
      )
      _ = try verifyImageAndCleanText(response: diffResp, expectedWidth: 240, expectedHeight: 160)
      let diffMeta = try JSONValue.parse(
        try #require(diffResp.result?["content"]?[1]?["text"]?.stringValue)
      )
      #expect(diffMeta["matched"]?.boolValue == true)

      let diffNoImg = try await Phase43TestFS.callTool(
        "serena_pixel_diff",
        arguments: ["baselineBase64": .string(capBase64), "includeDiffPng": .bool(false)],
        transport: transport
      )
      let content = try #require(diffNoImg.result?["content"]?.arrayValue)
      #expect(content.count == 1 && content[0]["type"]?.stringValue == "text")
      let text = try #require(content[0]["text"]?.stringValue)
      #expect(!text.contains("iVBORw0KGgo") && !text.contains("diffPngBase64"))
    }
  }

  private func verifyImageAndCleanText(
    response: JSONRPCResponse,
    expectedWidth: Int,
    expectedHeight: Int
  ) throws -> String {
    #expect(response.result?["isError"] == nil)
    let content = try #require(response.result?["content"]?.arrayValue)
    #expect(content.count == 2)
    #expect(content[0]["type"]?.stringValue == "image")
    #expect(content[0]["mimeType"]?.stringValue == "image/png")
    let base64 = try #require(content[0]["data"]?.stringValue)
    #expect(!base64.isEmpty)
    let decoded = try PNGCodec.decode(try Base64Codec.decode(base64))
    #expect(decoded.width == expectedWidth && decoded.height == expectedHeight)

    #expect(content[1]["type"]?.stringValue == "text")
    let text = try #require(content[1]["text"]?.stringValue)
    #expect(!text.contains("iVBORw0KGgo"))
    #expect(!text.contains("pngBase64") && !text.contains("diffPngBase64"))
    #expect(try JSONValue.parse(text)["data"] == nil)
    return base64
  }

  @Test("MCP exposes all 23 annotated tools, resources/*, and prompts/*")
  func all23ToolsAnnotationsResourcesAndPrompts() async throws {
    let root = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-res")
    defer { Phase43TestFS.removeTree(root) }
    try POSIXFileIO.writeUTF8("{\"accent\":\"#38bdf8\"}\n", to: "\(root)/tokens.json")
    try POSIXFileIO.writeUTF8("# Custom Serena LLMs\n", to: "\(root)/llms.txt")
    _ = try DevRunner.writeDevSession(
      DevSessionMetadata(
        socketPath: "\(root)/.serena/dev.sock", product: "DemoApp", packagePath: root, pid: 4242,
        tcpPort: 9222, status: "running", lastBuildStatus: "succeeded"
      ),
      inPackagePath: root
    )

    try await Phase43TestFS.withLoopbackTransport { transport in
      try await verifyCapabilitiesAnd23Tools(transport: transport, root: root)
      try await verifyResourcesAndPrompts(transport: transport, root: root)
    }
  }

  private func verifyCapabilitiesAnd23Tools(
    transport: any MCPInspectorTransport,
    root: String
  ) async throws {
    let initResp = try await Phase43TestFS.callMCP(
      method: "initialize", params: .object([:]), transport: transport, workspacePath: root
    )
    let caps = try #require(initResp.result?["capabilities"]?.objectValue)
    #expect(caps["tools"] != nil && caps["resources"] != nil && caps["prompts"] != nil)

    let listResp = try await Phase43TestFS.callMCP(
      method: "tools/list", transport: transport, workspacePath: root, id: 2
    )
    let tools = try #require(listResp.result?["tools"]?.arrayValue)
    #expect(tools.count == 23)
    for tool in tools {
      let ann = try #require(tool["annotations"]?.objectValue)
      #expect(ann["readOnlyHint"]?.boolValue != nil && ann["idempotentHint"]?.boolValue != nil)
      #expect(ann["destructiveHint"]?.boolValue != nil && ann["openWorldHint"]?.boolValue != nil)
    }
  }

  private func verifyResourcesAndPrompts(
    transport: any MCPInspectorTransport,
    root: String
  ) async throws {
    let resList = try await Phase43TestFS.callMCP(
      method: "resources/list", transport: transport, workspacePath: root, id: 3
    )
    let uris = Set(
      resList.result?["resources"]?.arrayValue?.compactMap { $0["uri"]?.stringValue } ?? []
    )
    #expect(
      uris == ["serena://tree", "serena://tokens", "serena://dev/session", "serena://docs/llms"]
    )
    for uri in uris {
      let readResp = try await Phase43TestFS.callMCP(
        method: "resources/read", params: .object(["uri": .string(uri)]),
        transport: transport, workspacePath: root, id: 4
      )
      let text = try #require(readResp.result?["contents"]?[0]?["text"]?.stringValue)
      if uri == "serena://tokens" { #expect(text.contains("#38bdf8")) }
      if uri == "serena://docs/llms" { #expect(text.contains("Custom Serena LLMs")) }
      if uri == "serena://dev/session" { #expect(text.contains("DemoApp")) }
      if uri == "serena://tree" { #expect(text.contains("mcp2-inc-btn")) }
    }

    let promptList = try await Phase43TestFS.callMCP(
      method: "prompts/list", transport: transport, workspacePath: root, id: 5
    )
    let promptNames = Set(
      promptList.result?["prompts"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    )
    #expect(promptNames == ["visual-qa-review", "a11y-audit-fix", "motion-hitch-check"])
    for name in promptNames {
      let getResp = try await Phase43TestFS.callMCP(
        method: "prompts/get",
        params: .object(["name": .string(name), "arguments": .object([:])]),
        transport: transport, workspacePath: root, id: 6
      )
      let promptText = try #require(
        getResp.result?["messages"]?[0]?["content"]?["text"]?.stringValue
      )
      #expect(!promptText.isEmpty)
    }
  }
}

extension Phase43MCPv2Tests {
  @Test("Zero-config workspace auto-discovery, --tcp validation, and offline dev tools work")
  func autoDiscoveryLoopbackValidationAndOfflineDevTools() async throws {
    let root = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-disc")
    defer { Phase43TestFS.removeTree(root) }
    let nestedDir = PackageFileSystem.joinPath(root, "Sources/MyApp/Sub")
    try PackageFileSystem.createDirectory(at: nestedDir)

    let meta = DevSessionMetadata(
      socketPath: PackageFileSystem.joinPath(root, ".serena/dev.sock"), product: "MyApp",
      packagePath: root, pid: 7777, tcpPort: 9444, appName: "MyApp",
      status: "rebuilding", lastBuildStatus: "building"
    )
    _ = try DevRunner.writeDevSession(meta, inPackagePath: root)
    DevRunner.appendDevLogLine("Compiling MyApp...", source: "build", inPackagePath: root)
    DevRunner.appendDevLogLine("Build warning: unused x", source: "build", inPackagePath: root)

    let discoveredOpts = try MCPOptions.parse(
      ["--workspace", nestedDir], environment: { _ in nil }
    )
    #expect(discoveredOpts.autoDiscover && discoveredOpts.socketPath == meta.socketPath)
    #expect(discoveredOpts.tcpPort == 9444)

    let tcpOpts = try MCPOptions.parse(["--tcp", "127.0.0.1:9222"], environment: { _ in nil })
    #expect(tcpOpts.endpoint == .loopbackTCP(host: "127.0.0.1", port: 9222))
    let ipv6Opts = try MCPOptions.parse(["--tcp", "[::1]:9223"], environment: { _ in nil })
    #expect(ipv6Opts.endpoint == .loopbackTCP(host: "::1", port: 9223))
    for bad in ["0.0.0.0:9222", "192.168.1.50:9222"] {
      #expect(throws: PackageError.self) {
        _ = try MCPOptions.parse(["--tcp", bad], environment: { _ in nil })
      }
    }

    let offline = OfflineFailingTransport()
    let statusResp = try await Phase43TestFS.callTool(
      "serena_dev_status", transport: offline, workspacePath: nestedDir
    )
    let statusJSON = try JSONValue.parse(
      try #require(statusResp.result?["content"]?[0]?["text"]?.stringValue)
    )
    #expect(statusJSON["active"]?.boolValue == true && statusJSON["tcpPort"]?.intValue == 9444)
    #expect(statusJSON["status"]?.stringValue == "rebuilding")
    #expect(statusJSON["appName"]?.stringValue == "MyApp")

    let logsResp = try await Phase43TestFS.callTool(
      "serena_dev_logs", arguments: ["maxLines": .int(1)],
      transport: offline, workspacePath: nestedDir
    )
    let logsJSON = try JSONValue.parse(
      try #require(logsResp.result?["content"]?[0]?["text"]?.stringValue)
    )
    #expect(logsJSON["exists"]?.boolValue == true && logsJSON["truncated"]?.boolValue == true)
    let rawLines = logsJSON["lines"]?.arrayValue?.compactMap(\.stringValue)
    let lines = try #require(rawLines)
    #expect(lines.count == 1 && lines[0].contains("Build warning"))
  }

  @Test("Blocker 5: dev logs/session resist FIFOs, >1 MiB truncation, logPath escape, bad URIs")
  func blocker5HardenedSessionLogsAndResources() async throws {
    let root = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-b5")
    defer { Phase43TestFS.removeTree(root) }
    let offline = OfflineFailingTransport()
    try PackageFileSystem.createDirectory(at: PackageFileSystem.joinPath(root, ".serena"))

    // 1. Corrupt & >1 MiB oversized dev-session.json handled cleanly without OOM.
    let sessionPath = DevRunner.devSessionFilePath(forPackagePath: root)
    try POSIXFileIO.writeUTF8("{broken-json", to: sessionPath)
    #expect(throws: PackageError.self) { _ = try DevRunner.readDevSession(inPackagePath: root) }
    #expect(MCPDiscovery.discoverDevSession(startingAt: root) == nil)
    try POSIXFileIO.writeBytes([UInt8](repeating: 0x20, count: 1_100_000), to: sessionPath)
    #expect(throws: PackageError.self) { _ = try DevRunner.readDevSession(inPackagePath: root) }

    // 2. Tampered logPath escaping .serena/ falls back safely to <workspace>/.serena/dev.log.
    let secretFile = PackageFileSystem.joinPath(root, "secret.txt")
    try POSIXFileIO.writeUTF8("TOP_SECRET_LINE\n", to: secretFile)
    _ = try DevRunner.writeDevSession(
      DevSessionMetadata(
        socketPath: "", product: "App", packagePath: root, pid: 42, logPath: secretFile
      ),
      inPackagePath: root
    )
    DevRunner.appendDevLogLine("Safe log entry", source: "dev", inPackagePath: root)
    let escapedLogs = try await Phase43TestFS.callTool(
      "serena_dev_logs", transport: offline, workspacePath: root
    )
    let escapedText = try #require(escapedLogs.result?["content"]?[0]?["text"]?.stringValue)
    #expect(!escapedText.contains("TOP_SECRET_LINE") && escapedText.contains("Safe log entry"))

    // 3. >1 MiB dev.log returns truncated == true with clean complete trailing lines.
    let bigLog = DevRunner.devLogFilePath(forPackagePath: root)
    var payload = [UInt8](repeating: 0x61, count: 1_150_000)
    payload.append(contentsOf: Array("\nTAIL_LINE_1\nTAIL_LINE_2\n".utf8))
    try POSIXFileIO.writeBytes(payload, to: bigLog)
    let tail = DevRunner.readDevLogTail(at: bigLog, maxLines: 2)
    #expect(tail.exists && tail.truncated && tail.lines == ["TAIL_LINE_1", "TAIL_LINE_2"])

    // 4. POSIX FIFOs at dev.log and dev-session.json fail fast without blocking.
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fifoDir = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-fifo")
      defer { Phase43TestFS.removeTree(fifoDir) }
      try PackageFileSystem.createDirectory(at: PackageFileSystem.joinPath(fifoDir, ".serena"))
      #expect(Phase43TestFS.makeFIFO(at: DevRunner.devLogFilePath(forPackagePath: fifoDir)))
      #expect(Phase43TestFS.makeFIFO(at: DevRunner.devSessionFilePath(forPackagePath: fifoDir)))
      #expect(!DevRunner.readDevLogTail(inPackagePath: fifoDir).exists)
      #expect(throws: PackageError.self) {
        _ = try DevRunner.readDevSession(inPackagePath: fifoDir)
      }
    #endif

    // 5. Invalid traversal resource URI & unknown prompt name return JSON-RPC -32602.
    let badRes = try await Phase43TestFS.callMCP(
      method: "resources/read",
      params: .object(["uri": .string("serena://tokens/../../etc/passwd")]),
      transport: offline, workspacePath: root, id: 71
    )
    #expect(badRes.error?.code == JSONRPCError.invalidParams)
    let badPrompt = try await Phase43TestFS.callMCP(
      method: "prompts/get", params: .object(["name": .string("no-such-prompt")]),
      transport: offline, workspacePath: root, id: 72
    )
    #expect(badPrompt.error?.code == JSONRPCError.invalidParams)
  }

  @Test("Blocker 6 & Suggestions 1/6: --inspector-tcp host:PORT parsing and strict autoDiscover")
  func blocker6LoopbackHostPortCLIAndStrictNoAutoDiscover() throws {
    for (raw, expHost, expPort) in [
      ("9222", "127.0.0.1", 9222),
      ("127.0.0.1:9223", "127.0.0.1", 9223),
      ("localhost:9224", "localhost", 9224),
      ("[::1]:9225", "::1", 9225),
    ] {
      let cli = try CLIArgs.parse(["--inspector-tcp", raw])
      #expect(cli.inspectorTCPHost == expHost && cli.inspectorTCPPort == expPort)
      let dev = try DevOptions.parse(["--inspector-tcp", raw])
      #expect(dev.inspectorTCPHost == expHost && dev.inspectorTCPPort == expPort)
    }
    for bad in ["0.0.0.0:9222", "192.168.1.50:9222", "+9222", "127.0.0.1:+9222"] {
      #expect(throws: CLIArgsError.self) { _ = try CLIArgs.parse(["--inspector-tcp", bad]) }
      #expect(throws: PackageError.self) { _ = try DevOptions.parse(["--inspector-tcp", bad]) }
      #expect(throws: PackageError.self) { _ = try MCPDiscovery.parseLoopbackTCP(bad) }
    }

    let root = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-s6")
    defer { Phase43TestFS.removeTree(root) }
    try Self.writeTCPDevSession(port: 9555, pid: 55, in: root)
    let disabled = MCPOptions(socketPath: "", workspacePath: root, autoDiscover: false)
    #expect(throws: MCPDiscoveryError.self) {
      _ = try MCPDiscovery.resolveLiveTransport(for: disabled, environment: { _ in nil })
    }
  }

  @Test("ReconnectingMCPInspectorTransport retries with backoff and re-resolves across restart")
  func reconnectingTransportBackoffAndDynamicSessionSwitch() async throws {
    let root = try Phase43TestFS.makeTempDir(prefix: "serena-mcp-backoff")
    defer { Phase43TestFS.removeTree(root) }

    let server1 = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0),
      target: GenerationPingTarget(generation: 1)
    )
    let task1 = Task { try await server1.run() }
    _ = try await server1.waitUntilListening()
    let port1 = try #require(server1.boundPort)
    try Self.writeTCPDevSession(port: port1, pid: 1001, in: root)

    let options = MCPOptions(
      socketPath: "", tcpHost: "127.0.0.1", tcpPort: port1, workspacePath: root, autoDiscover: true
    )
    let transport = ReconnectingMCPInspectorTransport(
      options: options, maxReconnectAttempts: 8,
      initialBackoff: .milliseconds(30), maxBackoff: .milliseconds(120)
    )
    let first = try await transport.call(method: "inspector.ping", params: nil)
    #expect(first["generation"] == .int(1))

    task1.cancel()
    _ = try? await task1.value
    DevRunner.removeDevSession(inPackagePath: root)

    let server2 = InspectorServer(
      transport: .loopbackTCP(host: "127.0.0.1", port: 0),
      target: GenerationPingTarget(generation: 2)
    )
    let restartTask = Task<Task<Void, any Error>, any Error> {
      try await Task.sleep(for: .milliseconds(90))
      let running = Task { try await server2.run() }
      _ = try await server2.waitUntilListening()
      if let port2 = server2.boundPort {
        try Self.writeTCPDevSession(port: port2, pid: 1002, in: root)
      }
      return running
    }

    let recovered = try await transport.call(method: "inspector.ping", params: nil)
    #expect(recovered["generation"]?.intValue == 2)
    let task2 = try await restartTask.value
    await transport.close()
    task2.cancel()
    _ = try? await task2.value
  }

  @Test("SerenaAppRunner wires --inspector-tcp loopback server and live scene.list / scene.switch")
  @AppActor
  func appRunnerInspectorTCPLoopbackAndSceneSwitching() async throws {
    let scenes: [AppSceneEntry<AnyView>] = [
      AppSceneEntry(name: "alpha", description: "Alpha") { AnyView(Text("A").id("runner-alpha")) },
      AppSceneEntry(name: "beta", description: "Beta") { AnyView(Text("B").id("runner-beta")) },
    ]
    let switchedConfirmed = Mutex(false)
    let result = try await SerenaAppRunner.run(
      scenes: scenes, arguments: ["--headless", "--inspector-tcp", "127.0.0.1:0"],
      dropExecutableName: false, executableName: "p43-runner-test",
      onInspectorReady: { server, _ in
        let port = try #require(server.boundPort)
        let client = try await InspectorClient.connect(
          to: .loopbackTCP(host: "127.0.0.1", port: port)
        )
        defer { Task { await client.close() } }
        let list = try await client.call(method: "scene.list", params: .object([:]))
        #expect(list["activeScene"]?.stringValue == "alpha")
        let sw = try await client.call(
          method: "scene.switch", params: .object(["id": .string("beta")])
        )
        #expect(sw["switched"]?.boolValue == true && sw["activeScene"]?.stringValue == "beta")
        let tree = try await client.call(method: "tree.dump", params: .object([:]))
        #expect(tree.encode().contains("runner-beta"))
        switchedConfirmed.withLock { $0 = true }
      }
    )
    #expect(result.exitCode == 0 && switchedConfirmed.withLock { $0 })
  }

  private static func writeTCPDevSession(port: Int, pid: Int32, in root: String) throws {
    _ = try DevRunner.writeDevSession(
      DevSessionMetadata(
        socketPath: "", product: "RestartDemo", packagePath: root, pid: pid,
        tcpPort: port, status: "running", lastBuildStatus: "succeeded"
      ),
      inPackagePath: root
    )
  }
}
