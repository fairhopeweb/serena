public import SerenaInspector

/// Configuration for `serena mcp` stdio Model Context Protocol server bridge.
public struct MCPOptions: Sendable, Equatable {
  public var socketPath: String
  public var showHelp: Bool

  public init(socketPath: String = "", showHelp: Bool = false) {
    self.socketPath = socketPath
    self.showHelp = showHelp
  }

  /// Formatted CLI help text describing all `serena mcp` options.
  public static let usageText: String = """
    Usage: serena mcp [options]

    Expose a running Serena application's live inspector over stdio Model Context Protocol (MCP).

    Options:
      --inspector-sock <path>  Unix domain socket of the live Serena inspector
                               (defaults to SERENA_INSPECTOR_SOCK environment variable)
      -h, --help               Show this help message and exit
    """

  /// Parses CLI arguments passed after `serena mcp`.
  public static func parse(
    _ arguments: [String],
    environment: (@Sendable (String) -> String?)? = nil
  ) throws(PackageError) -> MCPOptions {
    let lookupEnvironment = environment ?? PackageFileSystem.environmentVariable
    var socketPath: String?
    var showHelp = false

    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      index += 1
      let (flag, inlineValue) = Self.splitFlag(token)
      switch flag {
      case "--help", "-h":
        if inlineValue != nil {
          throw .unknownFlag("\(flag)=...")
        }
        showHelp = true
      case "--inspector-sock":
        let raw: String
        if let inlineValue {
          raw = inlineValue
        } else {
          guard index < arguments.count else {
            throw .missingValue(flag: flag)
          }
          raw = arguments[index]
          index += 1
        }
        guard !raw.isEmpty else {
          throw .emptyValue(flag: flag)
        }
        socketPath = raw
      default:
        if flag.hasPrefix("-") {
          throw .unknownFlag(flag)
        }
        throw .unexpectedArgument(flag)
      }
    }

    let resolvedSocket = socketPath ?? lookupEnvironment("SERENA_INSPECTOR_SOCK") ?? ""
    if showHelp {
      return MCPOptions(socketPath: resolvedSocket, showHelp: true)
    }
    guard !resolvedSocket.isEmpty else {
      throw .invalidConfiguration(
        "Missing inspector socket path; pass --inspector-sock <path> or set SERENA_INSPECTOR_SOCK"
      )
    }
    try PackageOptions.validateFilePath(resolvedSocket, field: "inspector socket")
    return MCPOptions(socketPath: resolvedSocket, showHelp: false)
  }

  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    return (String(token[..<eqIndex]), String(token[token.index(after: eqIndex)...]))
  }
}

/// Abstract inspector RPC transport used by `MCPServerBridge` for UDS connections and unit tests.
public protocol MCPInspectorTransport: Sendable {
  func call(method: String, params: JSONValue?) async throws -> JSONValue
}

/// Concrete `MCPInspectorTransport` forwarding calls over an established `InspectorClient`.
public struct LiveMCPInspectorTransport: MCPInspectorTransport {
  private let client: InspectorClient

  public init(client: InspectorClient) {
    self.client = client
  }

  public func call(method: String, params: JSONValue?) async throws -> JSONValue {
    try await client.call(method: method, params: params)
  }
}

/// Lazily connecting, auto-reconnecting Unix-domain-socket transport for `serena mcp`.
///
/// Preserves healthy connections across task cancellations, deduplicates concurrent reconnects,
/// and rejects new calls once closed.
public actor ReconnectingMCPInspectorTransport: MCPInspectorTransport {
  private let socketPath: String
  private var activeClient: InspectorClient?
  private var isClosed = false

  public init(socketPath: String) {
    self.socketPath = socketPath
  }

  public func call(method: String, params: JSONValue?) async throws -> JSONValue {
    try Task.checkCancellation()
    guard !isClosed else {
      throw InspectorClientError.connectionClosed
    }
    if let existing = activeClient {
      do {
        return try await existing.call(method: method, params: params)
      } catch is CancellationError {
        throw CancellationError()
      } catch let rpcError as JSONRPCError {
        throw rpcError
      } catch {
        if activeClient === existing {
          activeClient = nil
          await existing.close()
        }
      }
    }

    let client = try await self.acquireConnectedClient()
    do {
      return try await client.call(method: method, params: params)
    } catch is CancellationError {
      throw CancellationError()
    } catch let rpcError as JSONRPCError {
      throw rpcError
    } catch {
      if activeClient === client {
        activeClient = nil
        await client.close()
      }
      throw error
    }
  }

  public func close() async {
    isClosed = true
    guard let client = activeClient else { return }
    activeClient = nil
    await client.close()
  }

  private func acquireConnectedClient() async throws -> InspectorClient {
    try Task.checkCancellation()
    guard !isClosed else {
      throw InspectorClientError.connectionClosed
    }
    if let existing = activeClient {
      return existing
    }
    let connected = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    if isClosed {
      await connected.close()
      throw InspectorClientError.connectionClosed
    }
    if let winner = activeClient {
      await connected.close()
      return winner
    }
    activeClient = connected
    return connected
  }
}

/// Pure-Swift JSON-RPC 2.0 Model Context Protocol (MCP) stdio bridge forwarding to
/// `SerenaInspector`.
public struct MCPServerBridge: Sendable {
  public static let protocolVersion: String = "2025-03-26"
  public static let serverName: String = "serena-mcp"
  public static let serverVersion: String = "0.2.0"

  public init() {}

  /// Processes one newline-delimited JSON-RPC 2.0 MCP request line and returns an encoded JSON
  /// response line, or `nil` for blank lines and notifications.
  public static func handleLine(
    _ line: String,
    client: any MCPInspectorTransport
  ) async -> String? {
    let trimmed = PackageCommandRunner.trimASCIIWhitespace(line)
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

  /// Runs the stdio MCP loop reading newline-delimited JSON-RPC off the cooperative thread pool
  /// and flushing responses directly to stdout until EOF or cancellation.
  public static func runStdio(socketPath: String) async throws(PackageError) {
    try PackageOptions.validateFilePath(socketPath, field: "inspector socket")
    let transport = ReconnectingMCPInspectorTransport(socketPath: socketPath)
    let lines = MCPStdioStream.makeLineStream()

    do {
      for try await line in lines {
        if Task.isCancelled {
          break
        }
        if let responseLine = await Self.handleLine(line, client: transport) {
          try MCPStdioWriter.writeLine(responseLine)
        }
      }
    } catch let error as PackageError {
      await transport.close()
      throw error
    } catch is CancellationError {
      await transport.close()
      return
    } catch {
      await transport.close()
      throw .fileOperationFailed(
        operation: "read",
        path: "stdin",
        reason: String(describing: error)
      )
    }
    await transport.close()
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
      return Self.toolContentResponse(id: id, text: rpcError.toJSON().encode(), isError: true)
    } catch {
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
