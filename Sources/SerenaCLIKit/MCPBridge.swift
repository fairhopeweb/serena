package import Logging
private import SerenaCore
private import SerenaInspector
package import ServiceLifecycle

/// Pure-Swift JSON-RPC 2.0 Model Context Protocol (MCP) stdio bridge conforming to
/// `ServiceLifecycle.Service`, supporting native multimodal PNG image responses, all 23 annotated
/// tools, `resources/*`, `prompts/*`, workspace auto-discovery, and backoff reconnects.
package struct MCPServerBridge: Service, Sendable {
  package static let protocolVersion: String = "2025-03-26"
  package static let serverName: String = "serena-mcp"
  package static let serverVersion: String = "0.2.0"

  private enum StdioDriver: Sendable {
    case live
    case custom(
      makeLineStream: @Sendable () -> AsyncThrowingStream<String, any Error>,
      writeLine: @Sendable (String) throws(PackageError) -> Void
    )
  }

  private let socketPath: String?
  private let workspacePath: String
  private let transport: any MCPInspectorTransport
  private let stdioDriver: StdioDriver
  private let configuredLogger: Logger?

  package init(socketPath: String, logger: Logger? = nil) {
    self.socketPath = socketPath
    self.workspacePath = MCPDiscovery.currentWorkspacePath()
    self.transport = ReconnectingMCPInspectorTransport(socketPath: socketPath)
    self.stdioDriver = .live
    self.configuredLogger = logger
  }

  package init(options: MCPOptions, logger: Logger? = nil) {
    self.socketPath = options.socketPath.isEmpty ? nil : options.socketPath
    self.workspacePath = options.workspacePath
    self.transport = ReconnectingMCPInspectorTransport(options: options)
    self.stdioDriver = .live
    self.configuredLogger = logger
  }

  internal init(
    transport: any MCPInspectorTransport,
    workspacePath: String = MCPDiscovery.currentWorkspacePath(),
    makeLineStream: @escaping @Sendable () -> AsyncThrowingStream<String, any Error>,
    writeLine: @escaping @Sendable (String) throws(PackageError) -> Void = { _ in },
    logger: Logger? = nil
  ) {
    self.socketPath = nil
    self.workspacePath = workspacePath
    self.transport = transport
    self.stdioDriver = .custom(makeLineStream: makeLineStream, writeLine: writeLine)
    self.configuredLogger = logger
  }

  /// Processes one newline-delimited JSON-RPC 2.0 MCP request line and returns an encoded JSON
  /// response line, or `nil` for blank lines and notifications.
  package static func handleLine(
    _ line: String,
    client: any MCPInspectorTransport,
    workspacePath: String? = nil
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

    let resolvedWorkspace = workspacePath ?? MCPDiscovery.currentWorkspacePath()
    switch request.method {
    case "initialize":
      return Self.handleInitialize(id: id, params: request.params)
    case "ping":
      return JSONRPCResponse.success(id: id, result: .object([:])).encode()
    case "tools/list":
      return Self.handleToolsList(id: id, params: request.params)
    case "tools/call":
      return await Self.handleToolsCall(
        id: id,
        params: request.params,
        client: client,
        workspacePath: resolvedWorkspace
      )
    case "resources/list":
      return MCPResourcesAndPrompts.handleResourcesList(id: id, params: request.params)
    case "resources/read":
      return await MCPResourcesAndPrompts.handleResourcesRead(
        id: id,
        params: request.params,
        client: client,
        workspacePath: resolvedWorkspace
      )
    case "prompts/list":
      return MCPResourcesAndPrompts.handlePromptsList(id: id, params: request.params)
    case "prompts/get":
      return MCPResourcesAndPrompts.handlePromptsGet(id: id, params: request.params)
    default:
      return JSONRPCResponse.failure(
        id: id,
        error: .makeMethodNotFound(request.method)
      ).encode()
    }
  }

  /// Runs the MCP stdio bridge loop until stdin EOF, graceful shutdown, or task cancellation,
  /// always closing its inspector transport before returning.
  package func run() async throws {
    if let socketPath {
      try PackageOptions.validateFilePath(socketPath, field: "inspector socket")
    }
    var metadata: Logger.Metadata = ["workspace": "\(workspacePath)"]
    if let socketPath {
      metadata["inspector_socket"] = "\(socketPath)"
    }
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
  package static func runStdio(
    socketPath: String,
    logger: Logger? = nil
  ) async throws(PackageError) {
    try PackageOptions.validateFilePath(socketPath, field: "inspector socket")
    let options = MCPOptions(socketPath: socketPath, autoDiscover: false)
    try await Self.runStdio(options: options, logger: logger)
  }

  /// Runs `MCPServerBridge` configured by `MCPOptions` inside `ServiceGroup`.
  package static func runStdio(
    options: MCPOptions,
    logger: Logger? = nil
  ) async throws(PackageError) {
    if !options.socketPath.isEmpty {
      try PackageOptions.validateFilePath(options.socketPath, field: "inspector socket")
    }
    let bridge = MCPServerBridge(options: options, logger: logger)
    var metadata: Logger.Metadata = ["workspace": "\(options.workspacePath)"]
    if !options.socketPath.isEmpty {
      metadata["inspector_socket"] = "\(options.socketPath)"
    }
    if let port = options.tcpPort {
      metadata["inspector_tcp"] = "\(options.tcpHost ?? "127.0.0.1"):\(port)"
    }
    if var explicit = logger {
      explicit[metadataKey: "serena.component"] = "mcp"
      for (key, value) in metadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { _ async throws(PackageError) in
        try await bridge.runStdioGroup()
      }
    } else {
      try await SerenaLogging.withComponent("mcp", metadata: metadata) {
        _ async throws(PackageError) in
        try await bridge.runStdioGroup()
      }
    }
  }
}

extension MCPServerBridge {
  /// Stdin EOF is normal completion for a finite CLI service. Keep thrown failures fatal.
  internal func runStdioGroup() async throws(PackageError) {
    let configuration = ServiceGroupConfiguration(
      services: [.init(service: self, successTerminationBehavior: .gracefullyShutdownGroup)],
      gracefulShutdownSignals: LifecycleSignals.gracefulShutdown,
      logger: .current
    )
    do {
      try await ServiceGroup(configuration: configuration).run()
    } catch let error as PackageError {
      throw error
    } catch is CancellationError {
      return
    } catch {
      throw .fileOperationFailed(
        operation: "read", path: "stdin", reason: String(describing: error)
      )
    }
  }

  private func executeBridgeLoop(logger: Logger) async throws {
    logger.debug("Starting Serena MCP stdio bridge")
    let workspace = workspacePath
    var caughtError: (any Error)?
    do {
      try await cancelWhenGracefulShutdown {
        switch stdioDriver {
        case .live:
          try await MCPStdioSession.run { line in
            await Self.handleLine(line, client: transport, workspacePath: workspace)
          }
        case .custom(let makeLineStream, let writeLine):
          let lines = makeLineStream()
          for try await line in lines {
            if Task.isCancelled {
              break
            }
            if let responseLine = await Self.handleLine(
              line,
              client: transport,
              workspacePath: workspace
            ) {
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
      "capabilities": .object([
        "tools": .object([:]),
        "resources": .object([:]),
        "prompts": .object([:]),
      ]),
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
    client: any MCPInspectorTransport,
    workspacePath: String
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

    let argDict: [String: JSONValue]
    if let rawArgs = dict["arguments"], !rawArgs.isNull {
      guard case .object(let obj) = rawArgs else {
        return JSONRPCResponse.failure(
          id: id,
          error: .makeInvalidParams("tools/call 'arguments' must be a JSON object")
        ).encode()
      }
      argDict = obj
    } else {
      argDict = [:]
    }

    if MCPToolCatalog.isLocalDevTool(toolName) {
      return Self.handleLocalDevTool(
        id: id,
        toolName: toolName,
        args: argDict,
        workspacePath: workspacePath
      )
    }

    guard let inspectorMethod = MCPToolCatalog.inspectorMethod(for: toolName) else {
      return JSONRPCResponse.failure(
        id: id,
        error: .makeInvalidParams("Unknown MCP tool '\(toolName)'")
      ).encode()
    }

    do {
      let rpcResult = try await client.call(method: inspectorMethod, params: .object(argDict))
      return Self.formatToolSuccess(id: id, toolName: toolName, rpcResult: rpcResult)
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

  private static func handleLocalDevTool(
    id: JSONRPCID,
    toolName: String,
    args: [String: JSONValue],
    workspacePath: String
  ) -> String {
    do {
      let result: JSONValue
      switch toolName {
      case "serena_dev_status":
        result = try MCPDiscovery.handleDevStatus(args: args, defaultWorkspace: workspacePath)
      case "serena_dev_logs":
        result = try MCPDiscovery.handleDevLogs(args: args, defaultWorkspace: workspacePath)
      default:
        return JSONRPCResponse.failure(
          id: id,
          error: .makeInvalidParams("Unknown MCP tool '\(toolName)'")
        ).encode()
      }
      return Self.toolContentResponse(id: id, text: result.encode(), isError: false)
    } catch let rpcError as JSONRPCError {
      return Self.toolContentResponse(id: id, text: rpcError.toJSON().encode(), isError: true)
    } catch {
      let payload: JSONValue = .object(["error": .string(String(describing: error))])
      return Self.toolContentResponse(id: id, text: payload.encode(), isError: true)
    }
  }

  private static func formatToolSuccess(
    id: JSONRPCID,
    toolName: String,
    rpcResult: JSONValue
  ) -> String {
    guard let imageKey = MCPToolCatalog.multimodalImageKey(for: toolName),
      case .object(var metadata) = rpcResult
    else {
      return Self.toolContentResponse(id: id, text: rpcResult.encode(), isError: false)
    }
    let base64Image = metadata.removeValue(forKey: imageKey)?.stringValue
    var blocks: [JSONValue] = []
    if let base64Image, !base64Image.isEmpty {
      blocks.append(
        .object([
          "type": .string("image"),
          "data": .string(base64Image),
          "mimeType": .string("image/png"),
        ])
      )
    }
    blocks.append(
      .object([
        "type": .string("text"),
        "text": .string(JSONValue.object(metadata).encode()),
      ])
    )
    return JSONRPCResponse.success(
      id: id,
      result: .object(["content": .array(blocks)])
    ).encode()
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
