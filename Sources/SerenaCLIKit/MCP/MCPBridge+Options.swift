package import ArgumentParser
private import SerenaCore
private import SerenaInspector

/// `ArgumentParser` option group for `serena mcp`.
package struct MCPCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: [.customLong("inspector-sock"), .customLong("socket")],
    help: ArgumentHelp(
      "Unix domain socket of the live Serena inspector (overrides auto-discovery).",
      valueName: "path"
    )
  )
  package var inspectorSocketPath: String?

  @Option(
    name: [.customLong("tcp"), .customLong("inspector-tcp")],
    help: ArgumentHelp(
      "Loopback TCP endpoint (127.0.0.1:port, localhost:port, or [::1]:port).",
      valueName: "host:port"
    ),
    transform: MCPDiscovery.parseLoopbackTCP
  )
  package var tcpEndpoint: (host: String, port: Int)?

  @Option(
    name: .customLong("workspace"),
    help: ArgumentHelp(
      "Workspace directory to walk upward for .serena/dev-session.json (default: cwd).",
      valueName: "dir"
    )
  )
  package var workspacePath: String?

  package init() {}

  /// Resolves explicit `--socket`/`--tcp`, upward `.serena/dev-session.json` discovery, or
  /// `SERENA_INSPECTOR_SOCK`/`SERENA_INSPECTOR_TCP` environment variables into `MCPOptions`.
  package func toMCPOptions(
    environment: (@Sendable (String) -> String?)? = nil
  ) throws(PackageError) -> MCPOptions {
    let resolvedWorkspace = try Self.resolveWorkspace(workspacePath)
    if inspectorSocketPath != nil && tcpEndpoint != nil {
      throw .invalidConfiguration("Pass at most one of --socket/--inspector-sock or --tcp")
    }
    if let explicitSock = inspectorSocketPath {
      guard !explicitSock.isEmpty else {
        throw .emptyValue(flag: "--inspector-sock")
      }
      try PackageOptions.validateFilePath(explicitSock, field: "inspector socket")
      return MCPOptions(
        socketPath: explicitSock,
        workspacePath: resolvedWorkspace,
        autoDiscover: false,
        showHelp: false
      )
    }
    if let (host, port) = tcpEndpoint {
      return MCPOptions(
        socketPath: "",
        tcpHost: host,
        tcpPort: port,
        workspacePath: resolvedWorkspace,
        autoDiscover: false,
        showHelp: false
      )
    }
    if let discovered = MCPDiscovery.discoverDevSession(startingAt: resolvedWorkspace) {
      let meta = discovered.metadata
      let rawHost = meta.tcpHost ?? "127.0.0.1"
      let validTCP = meta.tcpPort != nil && InspectorServer.isLoopbackHost(rawHost)
      return MCPOptions(
        socketPath: meta.socketPath,
        tcpHost: validTCP ? InspectorServer.normalizeLoopbackHost(rawHost) : nil,
        tcpPort: validTCP ? meta.tcpPort : nil,
        workspacePath: discovered.workspaceRoot,
        autoDiscover: true,
        showHelp: false
      )
    }
    if let envEndpoint = try MCPDiscovery.endpointFromEnvironment(environment) {
      return Self.options(from: envEndpoint, workspace: resolvedWorkspace)
    }
    return MCPOptions(
      socketPath: "",
      workspacePath: resolvedWorkspace,
      autoDiscover: true,
      showHelp: false
    )
  }

  private static func resolveWorkspace(_ explicit: String?) throws(PackageError) -> String {
    guard let explicit else {
      return MCPDiscovery.currentWorkspacePath()
    }
    guard !explicit.isEmpty else {
      throw .emptyValue(flag: "--workspace")
    }
    try PackageOptions.validateFilePath(explicit, field: "workspace")
    return DevOptions.normalizedPackagePath(explicit)
  }

  private static func options(from endpoint: MCPEndpoint, workspace: String) -> MCPOptions {
    switch endpoint {
    case .unixDomainSocket(let path):
      return MCPOptions(
        socketPath: path, workspacePath: workspace, autoDiscover: true, showHelp: false
      )
    case .loopbackTCP(let host, let port):
      return MCPOptions(
        socketPath: "",
        tcpHost: host,
        tcpPort: port,
        workspacePath: workspace,
        autoDiscover: true,
        showHelp: false
      )
    }
  }
}

extension MCPCLIOptions: CLIOptionGroup {
  internal static let diagnostics = CLIOptionDiagnostics(
    options: ["--inspector-sock", "--socket", "--tcp", "--inspector-tcp", "--workspace"],
    parseTCP: MCPDiscovery.parseLoopbackTCP
  )
}

/// Configuration for `serena mcp` stdio Model Context Protocol server bridge.
package struct MCPOptions: Sendable, Equatable {
  package var socketPath: String
  package var tcpHost: String?
  package var tcpPort: Int?
  package var workspacePath: String
  package var autoDiscover: Bool
  package var showHelp: Bool

  package init(
    socketPath: String = "",
    tcpHost: String? = nil,
    tcpPort: Int? = nil,
    workspacePath: String = MCPDiscovery.currentWorkspacePath(),
    autoDiscover: Bool = false,
    showHelp: Bool = false
  ) {
    self.socketPath = socketPath
    self.tcpHost = tcpHost
    self.tcpPort = tcpPort
    self.workspacePath = workspacePath
    self.autoDiscover = autoDiscover
    self.showHelp = showHelp
  }

  /// Resolved endpoint configured on this options value, if any.
  package var endpoint: MCPEndpoint? {
    if !socketPath.isEmpty {
      return .unixDomainSocket(path: socketPath)
    }
    if let tcpPort, tcpPort >= 1 && tcpPort <= 65_535 {
      return .loopbackTCP(host: tcpHost ?? "127.0.0.1", port: tcpPort)
    }
    return nil
  }

  /// Parses CLI arguments via `MCPCLIOptions` (`ArgumentParser`) with workspace auto-discovery
  /// and `SERENA_INSPECTOR_SOCK` / `SERENA_INSPECTOR_TCP` fallbacks.
  package static func parse(
    _ arguments: [String],
    environment: (@Sendable (String) -> String?)? = nil
  ) throws(PackageError) -> MCPOptions {
    guard let parsed = try MCPCLIOptions.parseOptions(arguments) else {
      let fallback =
        environment?("SERENA_INSPECTOR_SOCK")
        ?? SerenaConfiguration.string(forKey: "serena.inspector.sock")
        ?? ""
      return MCPOptions(socketPath: fallback, showHelp: true)
    }
    return try parsed.toMCPOptions(environment: environment)
  }
}
