import Observation
import SerenaCore
import SerenaInspector
import SerenaRuntime
import SerenaTooling
import SerenaUI
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

@safe
private enum DevTestFS {
  static func makeTempDir(prefix: String) throws -> String {
    let pid: Int32
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      pid = Int32(getpid())
    #else
      pid = 0
    #endif
    let token = UInt32.random(in: 100_000...999_999)
    let path = "/tmp/\(prefix)-\(pid)-\(token)"
    try Self.mkdirP(path)
    return path
  }

  static func uniqueSocketPath(prefix: String) -> String {
    let pid: Int32
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      pid = Int32(getpid())
    #else
      pid = 0
    #endif
    let token = UInt32.random(in: 100_000...999_999)
    return "/tmp/\(prefix)-\(pid)-\(token).sock"
  }

  static func mkdirP(_ path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var current = path.hasPrefix("/") ? "/" : ""
      for part in path.split(separator: "/", omittingEmptySubsequences: true) {
        current =
          current.isEmpty ? String(part) : (current == "/" ? "/\(part)" : "\(current)/\(part)")
        let status = current.withCString { cPath in
          unsafe mkdir(cPath, mode_t(0o755))
        }
        if status != 0 && errno != EEXIST {
          throw FileIOError.openFailed(path: current, errno: errno)
        }
      }
    #endif
  }

  static func removeTree(_ path: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var info = stat()
      let status = path.withCString { cPath in
        unsafe lstat(cPath, &info)
      }
      guard status == 0 else { return }
      if (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) {
        if let dir = path.withCString({ cPath in unsafe opendir(cPath) }) {
          defer { _ = unsafe closedir(dir) }
          while let entry = unsafe readdir(dir) {
            let name = unsafe Self.readDirentName(entry)
            if !name.isEmpty && name != "." && name != ".." {
              Self.removeTree("\(path)/\(name)")
            }
          }
        }
        _ = path.withCString { cPath in unsafe rmdir(cPath) }
      } else {
        _ = path.withCString { cPath in unsafe unlink(cPath) }
      }
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func readDirentName(_ entryPtr: UnsafeMutablePointer<dirent>) -> String {
      guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name),
        let reclenOffset = MemoryLayout<dirent>.offset(of: \.d_reclen)
      else {
        return ""
      }
      let rawBase = UnsafeRawPointer(entryPtr)
      let reclen = Int(unsafe rawBase.loadUnaligned(fromByteOffset: reclenOffset, as: UInt16.self))
      let maxLen = max(reclen - nameOffset, 0)
      guard maxLen > 0 else { return "" }
      let nameBase = unsafe rawBase.advanced(by: nameOffset)
      var bytes: [UInt8] = []
      for idx in 0..<maxLen {
        let byte = unsafe nameBase.load(fromByteOffset: idx, as: UInt8.self)
        if byte == 0 { break }
        bytes.append(byte)
      }
      return String(decoding: bytes, as: UTF8.self)
    }
  #endif
}

@AppActor
@Observable
private final class MCPTestCounterModel {
  var count: Int = 0
}

private struct MCPTestCounterView: View {
  let model: MCPTestCounterModel

  var body: some View {
    let theme = UIEnvironment.current.theme
    VStack(spacing: theme.spacing.md) {
      Text("Count: \(model.count)")
        .font(theme.typography.headline)
        .id("mcp-count-label")
      Button("Increment") {
        model.count += 1
      }
      .id("mcp-inc-button")
    }
    .padding(theme.spacing.lg)
    .fill(theme.palette.surface)
    .id("mcp-root")
  }
}

@Suite("CLI Routing, Scaffolder & Dev Loop")
struct SerenaInitAndDevTests {
  @Test("SerenaCLICommand routes init, dev, mcp, default package, version, help, and unknown")
  func cliRoutingAllCommands() throws {
    #expect(
      try SerenaCLICommand.route(["init", "--name", "Demo"]) == .initProject(["--name", "Demo"]))
    #expect(try SerenaCLICommand.route(["dev", "--dry-run"]) == .dev(["--dry-run"]))
    #expect(try SerenaCLICommand.route(["mcp", "--help"]) == .mcp(["--help"]))
    #expect(try SerenaCLICommand.route([]) == .package([]))
    #expect(try SerenaCLICommand.route(["--format", "app"]) == .package(["--format", "app"]))
    #expect(try SerenaCLICommand.route(["--version"]) == .version)
    #expect(
      try SerenaCLICommand.route(["--version", "1.2.0"]) == .package(["--version", "1.2.0"])
    )
    #expect(try SerenaCLICommand.route(["help"]) == .help)
    #expect(try SerenaCLICommand.route(["--help"]) == .help)
    #expect(throws: PackageError.unknownCommand("unknown-sub")) {
      _ = try SerenaCLICommand.route(["unknown-sub"])
    }
  }

  @Test("ProjectScaffolder generates valid counter and workspace templates with tokens.json")
  func scaffoldCounterAndWorkspaceTemplates() throws {
    let root = try DevTestFS.makeTempDir(prefix: "serena-init-test")
    defer { DevTestFS.removeTree(root) }

    let counterDir = "\(root)/CounterApp"
    let counterOpts = InitOptions(
      name: "CounterApp",
      outputDirectory: counterDir,
      template: .counter,
      serenaPath: "/tmp/local-serena"
    )
    let counterResult = try ProjectScaffolder.scaffold(counterOpts)
    #expect(counterResult.writtenFiles.count == 6)

    let manifest = try POSIXFileIO.readUTF8(at: "\(counterDir)/Package.swift")
    #expect(manifest.contains("// swift-tools-version: 6.4"))
    #expect(manifest.contains(".macOS(\"27.0\")"))
    #expect(manifest.contains(".iOS(\"27.0\")"))
    #expect(manifest.contains(".package(path: \"/tmp/local-serena\")"))
    #expect(manifest.contains("name: \"CounterApp\""))

    let swiftVersion = try POSIXFileIO.readUTF8(at: "\(counterDir)/.swift-version")
    #expect(swiftVersion.trimmingPrefix(" ") == "6.4\n")

    let counterMain = try POSIXFileIO.readUTF8(at: "\(counterDir)/Sources/CounterApp/main.swift")
    #expect(counterMain.contains("@AppActor"))
    #expect(counterMain.contains("@Observable"))
    #expect(counterMain.contains("@Environment(\\.theme)"))
    #expect(counterMain.contains("SerenaAppRunner.run"))

    let tokensText = try POSIXFileIO.readUTF8(at: "\(counterDir)/tokens.json")
    let parsedPatch = try TokenPatch.parse(tokensText)
    #expect(parsedPatch.colorScheme == .dark)
    #expect(parsedPatch.accent != nil)

    let readme = try POSIXFileIO.readUTF8(at: "\(counterDir)/README.md")
    #expect(readme.contains("swift run"))
    #expect(readme.contains("swift package serena dev"))
    #expect(readme.contains("swift package serena"))

    let workspaceDir = "\(root)/StudioApp"
    let workspaceOpts = try InitOptions.parse([
      "--name", "StudioApp",
      "--output", workspaceDir,
      "--template", "workspace",
      "--serena-version", "0.2.0",
    ])
    _ = try ProjectScaffolder.scaffold(workspaceOpts)
    let wsManifest = try POSIXFileIO.readUTF8(at: "\(workspaceDir)/Package.swift")
    #expect(wsManifest.contains("https://github.com/vercel-labs/serena.git"))
    #expect(wsManifest.contains("from: \"0.2.0\""))

    let wsMain = try POSIXFileIO.readUTF8(at: "\(workspaceDir)/Sources/StudioApp/main.swift")
    #expect(wsMain.contains("SplitPane"))
    #expect(wsMain.contains("Card"))
    #expect(wsMain.contains("Badge"))
    #expect(wsMain.contains("CodeView"))
    #expect(wsMain.contains("List"))
    #expect(wsMain.contains(".preferredTheme("))
    #expect(wsMain.contains("SerenaAppRunner.run"))
  }

  @Test("ProjectScaffolder enforces --force protection and rejects unsafe project names")
  func scaffolderForceAndNameValidation() throws {
    let root = try DevTestFS.makeTempDir(prefix: "serena-force-test")
    defer { DevTestFS.removeTree(root) }

    let targetDir = "\(root)/Demo"
    try ProjectScaffolder.scaffold(InitOptions(name: "Demo", outputDirectory: targetDir))

    #expect(throws: PackageError.self) {
      try ProjectScaffolder.scaffold(
        InitOptions(name: "Demo", outputDirectory: targetDir, overwrite: false)
      )
    }

    let forced = try ProjectScaffolder.scaffold(
      InitOptions(name: "Demo", outputDirectory: targetDir, template: .workspace, overwrite: true)
    )
    #expect(forced.template == .workspace)

    let invalidNames = [
      "",
      "../escape",
      "-leading-dash",
      ".hidden",
      "bad/slash",
      "123NumericStart",
      "has-hyphen",
      "has space",
      "_",
    ]
    for bad in invalidNames {
      #expect(throws: PackageError.self) {
        try InitOptions.validatePackageName(bad)
      }
    }
  }

  @Test("DevOptions.parse, dry-run plan, and poll-ms clamping work deterministically")
  func devOptionsAndPlan() throws {
    let parsed = try DevOptions.parse([
      "--product", "serena-studio",
      "--package-path", "/tmp/pkg",
      "--watch", "Sources",
      "--watch=Assets",
      "--tokens", "/tmp/pkg/tokens.json",
      "--inspector-sock", "/tmp/custom-dev.sock",
      "--poll-ms", "10",
      "--once",
      "--dry-run",
      "--",
      "--scene", "diff-review",
    ])
    #expect(parsed.product == "serena-studio")
    #expect(parsed.packagePath == "/tmp/pkg")
    #expect(parsed.watchPaths == ["Sources", "Assets"])
    #expect(parsed.tokensPath == "/tmp/pkg/tokens.json")
    #expect(parsed.inspectorSocketPath == "/tmp/custom-dev.sock")
    #expect(parsed.pollIntervalMs == 50)
    #expect(parsed.once)
    #expect(parsed.dryRun)
    #expect(parsed.passThroughArguments == ["--scene", "diff-review"])

    let clampedHigh = try DevOptions.parse(["--poll-ms", "99999"])
    #expect(clampedHigh.pollIntervalMs == 5_000)

    let plan = try DevRunner.plan(parsed)
    #expect(plan.count == 5)
    #expect(plan.contains { $0.contains("serena-studio") })
    #expect(plan.contains { $0.contains("--inspector-sock /tmp/custom-dev.sock") })
    #expect(plan.contains { $0.contains("--hot-tokens /tmp/pkg/tokens.json") })
    #expect(plan.contains { $0.contains("--scene diff-review") })
  }

  @Test("SourceTreeSnapshot.diff separates JSON token edits from Swift edits and ignores .build")
  func sourceTreeSnapshotDiffing() throws {
    let root = try DevTestFS.makeTempDir(prefix: "serena-snap-test")
    defer { DevTestFS.removeTree(root) }

    try DevTestFS.mkdirP("\(root)/Sources/App")
    try DevTestFS.mkdirP("\(root)/.build/debug")
    try POSIXFileIO.writeUTF8("let v = 1\n", to: "\(root)/Sources/App/Main.swift")
    try POSIXFileIO.writeUTF8("{\"accent\":\"#38bdf8\"}\n", to: "\(root)/tokens.json")
    try POSIXFileIO.writeUTF8("let ignored = 1\n", to: "\(root)/.build/debug/Gen.swift")

    let snap0 = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: root)
    #expect(snap0.entries.keys.allSatisfy { !$0.contains("/.build/") })

    // Edit .build file -> zero changes detected.
    try POSIXFileIO.writeUTF8("let ignored = 22222\n", to: "\(root)/.build/debug/Gen.swift")
    let snap1 = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: root)
    let ignoredDiff = SourceTreeSnapshot.diff(from: snap0, to: snap1)
    #expect(!ignoredDiff.hasChanges)

    // Edit tokens.json -> tokenFileChanged == true, swiftFilesChanged empty!
    try POSIXFileIO.writeUTF8(
      "{\"colorScheme\":\"light\",\"accent\":\"#2563eb\"}\n",
      to: "\(root)/tokens.json"
    )
    let snap2 = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: root)
    let tokenDiff = SourceTreeSnapshot.diff(from: snap1, to: snap2)
    #expect(tokenDiff.tokenFileChanged)
    #expect(tokenDiff.swiftFilesChanged.isEmpty)
    #expect(!tokenDiff.requiresRebuild)

    // Edit Main.swift -> exact Swift file reported!
    try POSIXFileIO.writeUTF8("let v = 123456789\n", to: "\(root)/Sources/App/Main.swift")
    let snap3 = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: root)
    let swiftDiff = SourceTreeSnapshot.diff(from: snap2, to: snap3)
    #expect(!swiftDiff.tokenFileChanged)
    #expect(swiftDiff.requiresRebuild)
    #expect(swiftDiff.swiftFilesChanged == ["\(root)/Sources/App/Main.swift"])
  }
}

@Suite("MCP Bridge Options & Live UDS End-to-End")
struct SerenaMCPBridgeTests {
  @Test("MCPOptions parses --inspector-sock, SERENA_INSPECTOR_SOCK env fallback, and --help")
  func mcpOptionsParsing() throws {
    let explicit = try MCPOptions.parse(
      ["--inspector-sock", "/tmp/live.sock"],
      environment: { _ in nil }
    )
    #expect(explicit.socketPath == "/tmp/live.sock")
    #expect(!explicit.showHelp)

    let fromEnv = try MCPOptions.parse(
      [],
      environment: { name in name == "SERENA_INSPECTOR_SOCK" ? "/tmp/env.sock" : nil }
    )
    #expect(fromEnv.socketPath == "/tmp/env.sock")

    let help = try MCPOptions.parse(["--help"], environment: { _ in nil })
    #expect(help.showHelp)

    #expect(throws: PackageError.self) {
      _ = try MCPOptions.parse([], environment: { _ in nil })
    }
  }

  @Test("MCPServerBridge drives real InspectorServer over Unix Domain Socket end-to-end")
  func mcpBridgeRealUDSEndToEnd() async throws {
    let socketPath = DevTestFS.uniqueSocketPath(prefix: "serena-mcp-e2e")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let (adapter, model) = await Self.makeTestAdapter()
    let server = InspectorServer(transport: .unixDomainSocket(path: socketPath), target: adapter)
    let serverTask = Task { try await server.run() }

    do {
      _ = try await server.waitUntilListening()
      let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
      let transport = LiveMCPInspectorTransport(client: client)

      try await Self.verifyHandshakeAndToolsList(transport: transport)
      try await Self.verifyToolCalls(transport: transport, model: model)
      try await Self.verifyProtocolErrors(transport: transport)

      await client.close()
      serverTask.cancel()
      _ = try? await serverTask.value
    } catch {
      serverTask.cancel()
      _ = try? await serverTask.value
      throw error
    }
  }

  private static func verifyHandshakeAndToolsList(
    transport: any MCPInspectorTransport
  ) async throws {
    let initRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}",
      client: transport
    )
    let initResp = try JSONRPCResponse.parse(#require(initRaw))
    #expect(initResp.result?["protocolVersion"]?.stringValue == "2025-03-26")
    #expect(initResp.result?["capabilities"]?["tools"]?.objectValue != nil)
    #expect(initResp.result?["serverInfo"]?["name"]?.stringValue == "serena-mcp")
    #expect(initResp.result?["serverInfo"]?["version"]?.stringValue == "0.2.0")

    let notifRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
      client: transport
    )
    #expect(notifRaw == nil)

    let pingRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}",
      client: transport
    )
    let pingResp = try JSONRPCResponse.parse(#require(pingRaw))
    #expect(pingResp.result == .object([:]))

    let listRaw = await MCPServerBridge.handleLine(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}",
      client: transport
    )
    let listResp = try JSONRPCResponse.parse(#require(listRaw))
    let tools = try #require(listResp.result?["tools"]?.arrayValue)
    let names = Set(tools.compactMap { $0["name"]?.stringValue })
    #expect(
      names == [
        "serena_tree_dump", "serena_capture_png", "serena_action_invoke",
        "serena_input_dispatch", "serena_knob_list", "serena_knob_set",
        "serena_layout_explain", "serena_pick_pixel", "serena_perf_metrics",
      ]
    )
  }

  private static func verifyToolCalls(
    transport: any MCPInspectorTransport,
    model: MCPTestCounterModel
  ) async throws {
    let treeReq = JSONRPCRequest(
      id: .int(4),
      method: "tools/call",
      params: .object(["name": .string("serena_tree_dump"), "arguments": .object([:])])
    ).encode()
    let treeResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine(treeReq, client: transport))
    )
    let treeText = try #require(treeResp.result?["content"]?[0]?["text"]?.stringValue)
    #expect(treeText.contains("mcp-inc-button"))
    #expect(treeResp.result?["isError"] == nil)

    let perfReq = JSONRPCRequest(
      id: .int(5),
      method: "tools/call",
      params: .object([
        "name": .string("serena_perf_metrics"),
        "arguments": .object(["recentLimit": .int(4)]),
      ])
    ).encode()
    let perfResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine(perfReq, client: transport))
    )
    let perfText = try #require(perfResp.result?["content"]?[0]?["text"]?.stringValue)
    let perfJSON = try JSONValue.parse(perfText)
    #expect(perfJSON["backendKind"]?.stringValue != nil)
    #expect(perfJSON["residentBytes"]?.intValue != nil)

    let invokeReq = JSONRPCRequest(
      id: .int(6),
      method: "tools/call",
      params: .object([
        "name": .string("serena_action_invoke"),
        "arguments": .object(["key": .string("mcp-inc-button"), "action": .string("press")]),
      ])
    ).encode()
    let invokeResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine(invokeReq, client: transport))
    )
    let invokeText = try #require(invokeResp.result?["content"]?[0]?["text"]?.stringValue)
    #expect(try JSONValue.parse(invokeText)["invoked"]?.boolValue == true)
    #expect(await Self.readCount(model) == 1)
  }

  private static func verifyProtocolErrors(
    transport: any MCPInspectorTransport
  ) async throws {
    let rpcErrReq = JSONRPCRequest(
      id: .int(7),
      method: "tools/call",
      params: .object([
        "name": .string("serena_action_invoke"),
        "arguments": .object(["key": .string("missing-node"), "action": .string("press")]),
      ])
    ).encode()
    let rpcErrResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine(rpcErrReq, client: transport))
    )
    #expect(rpcErrResp.result?["isError"]?.boolValue == true)

    let badToolReq = JSONRPCRequest(
      id: .int(8),
      method: "tools/call",
      params: .object(["name": .string("serena_nope"), "arguments": .object([:])])
    ).encode()
    let badToolResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine(badToolReq, client: transport))
    )
    #expect(badToolResp.error?.code == JSONRPCError.invalidParams)

    let badJSONResp = try JSONRPCResponse.parse(
      #require(await MCPServerBridge.handleLine("{not-json", client: transport))
    )
    #expect(badJSONResp.error?.code == JSONRPCError.parseError)

    let badMethodResp = try JSONRPCResponse.parse(
      #require(
        await MCPServerBridge.handleLine(
          "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"foo/bar\"}",
          client: transport
        )
      )
    )
    #expect(badMethodResp.error?.code == JSONRPCError.methodNotFound)
  }

  @AppActor
  private static func makeTestAdapter() async -> (
    AppHostInspectorAdapter<MCPTestCounterView>,
    MCPTestCounterModel
  ) {
    let model = MCPTestCounterModel()
    let host = await SerenaAppHost.start(
      root: MCPTestCounterView(model: model),
      width: 400,
      height: 300,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try? await adapter.commitAndRender(recordTrace: false)
    return (adapter, model)
  }

  @AppActor
  private static func readCount(_ model: MCPTestCounterModel) -> Int {
    model.count
  }
}
