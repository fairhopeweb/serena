public import ArgumentParser
public import Logging
private import SerenaCore
private import SerenaInspector
public import ServiceLifecycle

/// `ArgumentParser` option group for `serena mcp`.
public struct MCPCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("inspector-sock"),
    help: ArgumentHelp(
      "Unix domain socket of the live Serena inspector (defaults to SERENA_INSPECTOR_SOCK).",
      valueName: "path"
    )
  )
  public var inspectorSocketPath: String?

  public init() {}

  /// Resolves the socket path (flag or `SERENA_INSPECTOR_SOCK` via `SerenaConfiguration`) and
  /// validates it into `MCPOptions`.
  public func toMCPOptions(
    environment: (@Sendable (String) -> String?)? = nil
  ) throws(PackageError) -> MCPOptions {
    if let explicit = inspectorSocketPath {
      guard !explicit.isEmpty else {
        throw .emptyValue(flag: "--inspector-sock")
      }
      try PackageOptions.validateFilePath(explicit, field: "inspector socket")
      return MCPOptions(socketPath: explicit, showHelp: false)
    }
    let fromEnv: String?
    if let environment {
      fromEnv = environment("SERENA_INSPECTOR_SOCK")
    } else {
      fromEnv = SerenaConfiguration.string(forKey: "serena.inspector.sock")
    }
    guard let resolved = fromEnv, !resolved.isEmpty else {
      throw .invalidConfiguration(
        "Missing inspector socket path; pass --inspector-sock <path> or set SERENA_INSPECTOR_SOCK"
      )
    }
    try PackageOptions.validateFilePath(resolved, field: "inspector socket")
    return MCPOptions(socketPath: resolved, showHelp: false)
  }
}

/// Configuration for `serena mcp` stdio Model Context Protocol server bridge.
public struct MCPOptions: Sendable, Equatable {
  public var socketPath: String
  public var showHelp: Bool

  public init(socketPath: String = "", showHelp: Bool = false) {
    self.socketPath = socketPath
    self.showHelp = showHelp
  }

  /// Parses CLI arguments via `MCPCLIOptions` (`ArgumentParser`) with `SERENA_INSPECTOR_SOCK`
  /// fallback through `SerenaConfiguration`.
  public static func parse(
    _ arguments: [String],
    environment: (@Sendable (String) -> String?)? = nil
  ) throws(PackageError) -> MCPOptions {
    let parsed: MCPCLIOptions
    do {
      parsed = try MCPCLIOptions.parse(arguments)
    } catch {
      if error is CleanExit || MCPCLIOptions.exitCode(for: error).isSuccess {
        let fallback =
          environment?("SERENA_INSPECTOR_SOCK")
          ?? SerenaConfiguration.string(forKey: "serena.inspector.sock")
          ?? ""
        return MCPOptions(socketPath: fallback, showHelp: true)
      }
      throw ArgumentParserErrorMapper.packageError(from: error, type: MCPCLIOptions.self)
    }
    return try parsed.toMCPOptions(environment: environment)
  }
}

/// Pure-Swift JSON-RPC 2.0 Model Context Protocol (MCP) stdio bridge conforming to
/// `ServiceLifecycle.Service` and forwarding tool calls to `SerenaInspector`.
public struct MCPServerBridge: Service, Sendable {
  public static let protocolVersion: String = "2025-03-26"
  public static let serverName: String = "serena-mcp"
  public static let serverVersion: String = "0.2.0"

  private enum StdioDriver: Sendable {
    case live
    case custom(
      makeLineStream: @Sendable () -> AsyncThrowingStream<String, any Error>,
      writeLine: @Sendable (String) throws(PackageError) -> Void
    )
  }

  private let socketPath: String?
  private let transport: any MCPInspectorTransport
  private let stdioDriver: StdioDriver
  private let configuredLogger: Logger?

  public init(socketPath: String, logger: Logger? = nil) {
    self.socketPath = socketPath
    self.transport = ReconnectingMCPInspectorTransport(socketPath: socketPath)
    self.stdioDriver = .live
    self.configuredLogger = logger
  }

  internal init(
    transport: any MCPInspectorTransport,
    makeLineStream: @escaping @Sendable () -> AsyncThrowingStream<String, any Error>,
    writeLine: @escaping @Sendable (String) throws(PackageError) -> Void = { _ in },
    logger: Logger? = nil
  ) {
    self.socketPath = nil
    self.transport = transport
    self.stdioDriver = .custom(makeLineStream: makeLineStream, writeLine: writeLine)
    self.configuredLogger = logger
  }

  /// Processes one newline-delimited JSON-RPC 2.0 MCP request line and returns an encoded JSON
  /// response line, or `nil` for blank lines and notifications.
  public static func handleLine(
    _ line: String,
    client: any MCPInspectorTransport
  ) async -> String? {
    let trimmed = line.trimmingASCIIWhitespace()
    if trimmed.isEmpty {
      return nil
    }

    let request: JSONRPCRequest
    switch JSONRPCRequest.parse(trimmed) {
    case .failure(let failure):
      return JSONRPCResponse.failure(id: failure.id, error: failure.error).encode()
    case .success(let parsed):
      request = parsed
    }

    guard let id = request.id else {
      return nil
    }

    switch request.method {
    case "initialize":
      return Self.handleInitialize(id: id, params: request.params)
    case "ping":
      return JSONRPCResponse.success(id: id, result: .object([:])).encode()
    case "tools/list":
      return Self.handleToolsList(id: id, params: request.params)
    case "tools/call":
      return await Self.handleToolsCall(id: id, params: request.params, client: client)
    default:
      return JSONRPCResponse.failure(
        id: id,
        error: .makeMethodNotFound(request.method)
      ).encode()
    }
  }

  /// Runs the MCP stdio bridge loop until stdin EOF, graceful shutdown, or task cancellation,
  /// always closing its inspector transport before returning.
  public func run() async throws {
    if let socketPath {
      try PackageOptions.validateFilePath(socketPath, field: "inspector socket")
    }
    let metadata: Logger.Metadata = socketPath.map { ["inspector_socket": "\($0)"] } ?? [:]
    if var explicit = configuredLogger {
      explicit[metadataKey: "serena.component"] = "mcp"
      for (key, value) in metadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { scoped in
        try await executeBridgeLoop(logger: scoped)
      }
    } else {
      try await SerenaLogging.withComponent("mcp", metadata: metadata) { scoped in
        try await executeBridgeLoop(logger: scoped)
      }
    }
  }

  /// Runs `MCPServerBridge` inside `ServiceGroup` with `SIGINT`/`SIGTERM` graceful shutdown.
  public static func runStdio(
    socketPath: String,
    logger: Logger? = nil
  ) async throws(PackageError) {
    try PackageOptions.validateFilePath(socketPath, field: "inspector socket")
    let bridge = MCPServerBridge(socketPath: socketPath, logger: logger)
    let runGroup: @Sendable () async throws(PackageError) -> Void = {
      let serviceGroup = ServiceGroup(
        services: [bridge],
        gracefulShutdownSignals: LifecycleSignals.gracefulShutdown
      )
      do {
        try await serviceGroup.run()
      } catch let error as PackageError {
        throw error
      } catch is CancellationError {
        return
      } catch {
        throw .fileOperationFailed(
          operation: "read",
          path: "stdin",
          reason: String(describing: error)
        )
      }
    }

    let metadata: Logger.Metadata = ["inspector_socket": "\(socketPath)"]
    if var explicit = logger {
      explicit[metadataKey: "serena.component"] = "mcp"
      for (key, value) in metadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { _ async throws(PackageError) in
        try await runGroup()
      }
    } else {
      try await SerenaLogging.withComponent("mcp", metadata: metadata) {
        _ async throws(PackageError) in
        try await runGroup()
      }
    }
  }

  private func executeBridgeLoop(logger: Logger) async throws {
    logger.debug("Starting Serena MCP stdio bridge")
    var caughtError: (any Error)?
    do {
      try await cancelWhenGracefulShutdown {
        switch stdioDriver {
        case .live:
          try await MCPStdioSession.run { line in
            await Self.handleLine(line, client: transport)
          }
        case .custom(let makeLineStream, let writeLine):
          let lines = makeLineStream()
          for try await line in lines {
            if Task.isCancelled {
              break
            }
            if let responseLine = await Self.handleLine(line, client: transport) {
              try writeLine(responseLine)
            }
          }
        }
      }
    } catch is CancellationError {
      logger.debug("Serena MCP stdio bridge cancelled")
    } catch let error as PackageError {
      logger.warning("Serena MCP stdio bridge failed", error: error)
      caughtError = error
    } catch {
      let wrapped = PackageError.fileOperationFailed(
        operation: "read",
        path: "stdin",
        reason: String(describing: error)
      )
      logger.warning("Serena MCP stdio bridge failed", error: wrapped)
      caughtError = wrapped
    }
    await transport.close()
    logger.debug("Serena MCP stdio bridge stopped")
    if let caughtError {
      throw caughtError
    }
  }

  private static func handleInitialize(id: JSONRPCID, params: JSONValue?) -> String {
    if let params, !params.isNull, params.objectValue == nil {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("Initialize params must be a JSON object")
      ).encode()
    }
    let payload: JSONValue = .object([
      "protocolVersion": .string(Self.protocolVersion),
      "capabilities": .object(["tools": .object([:])]),
      "serverInfo": .object([
        "name": .string(Self.serverName),
        "version": .string(Self.serverVersion),
      ]),
    ])
    return JSONRPCResponse.success(id: id, result: payload).encode()
  }

  private static func handleToolsList(id: JSONRPCID, params: JSONValue?) -> String {
    if let params, !params.isNull, params.objectValue == nil {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("tools/list params must be a JSON object")
      ).encode()
    }
    return JSONRPCResponse.success(
      id: id,
      result: .object(["tools": .array(MCPToolCatalog.allToolsJSON)])
    ).encode()
  }

  private static func handleToolsCall(
    id: JSONRPCID,
    params: JSONValue?,
    client: any MCPInspectorTransport
  ) async -> String {
    guard let dict = params?.objectValue else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("tools/call requires an object 'params' payload")
      ).encode()
    }
    guard let toolName = dict["name"]?.stringValue, !toolName.isEmpty else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("tools/call requires non-empty string 'name'")
      ).encode()
    }
    guard let inspectorMethod = MCPToolCatalog.inspectorMethod(for: toolName) else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("Unknown MCP tool '\(toolName)'")
      ).encode()
    }

    let rpcParams: JSONValue
    if let rawArgs = dict["arguments"], !rawArgs.isNull {
      guard case .object = rawArgs else {
        return JSONRPCResponse.failure(
          id: id,
          error: .makeInvalidParams("tools/call 'arguments' must be a JSON object")
        ).encode()
      }
      rpcParams = rawArgs
    } else {
      rpcParams = .object([:])
    }

    do {
      let rpcResult = try await client.call(method: inspectorMethod, params: rpcParams)
      return Self.toolContentResponse(id: id, text: rpcResult.encode(), isError: false)
    } catch let rpcError as JSONRPCError {
      Logger.current.debug(
        "MCP tool call returned JSON-RPC error",
        error: rpcError,
        metadata: ["tool": "\(toolName)", "method": "\(inspectorMethod)"]
      )
      return Self.toolContentResponse(id: id, text: rpcError.toJSON().encode(), isError: true)
    } catch {
      Logger.current.warning(
        "MCP inspector tool call failed",
        error: error,
        metadata: ["tool": "\(toolName)", "method": "\(inspectorMethod)"]
      )
      let errorPayload: JSONValue = .object(["error": .string(String(describing: error))])
      return Self.toolContentResponse(id: id, text: errorPayload.encode(), isError: true)
    }
  }

  private static func toolContentResponse(id: JSONRPCID, text: String, isError: Bool) -> String {
    var payload: [String: JSONValue] = [
      "content": .array([
        .object([
          "type": .string("text"),
          "text": .string(text),
        ])
      ])
    ]
    if isError {
      payload["isError"] = .bool(true)
    }
    return JSONRPCResponse.success(id: id, result: .object(payload)).encode()
  }
}
