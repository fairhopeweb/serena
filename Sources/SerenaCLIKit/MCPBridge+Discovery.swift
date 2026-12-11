private import SerenaCore
package import SerenaInspector
private import SerenaTesting

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Resolved inspector connection endpoint for `serena mcp`.
package enum MCPEndpoint: Sendable, Equatable {
  case unixDomainSocket(path: String)
  case loopbackTCP(host: String, port: Int)

  package var inspectorTransport: InspectorTransport {
    switch self {
    case .unixDomainSocket(let path):
      return .unixDomainSocket(path: path)
    case .loopbackTCP(let host, let port):
      return .loopbackTCP(host: host, port: port)
    }
  }
}

/// Errors thrown when auto-discovery cannot locate an active Serena dev session endpoint.
package enum MCPDiscoveryError: Error, Sendable, Equatable, CustomStringConvertible {
  case noActiveSession(workspacePath: String)

  package var description: String {
    switch self {
    case .noActiveSession(let workspacePath):
      return
        "No active Serena inspector endpoint found from workspace '\(workspacePath)'. "
        + "Start 'serena dev', pass --socket/--tcp, or set SERENA_INSPECTOR_SOCK / "
        + "SERENA_INSPECTOR_TCP."
    }
  }
}

/// Discovered `.serena/dev-session.json` snapshot paired with its enclosing workspace root.
package struct DiscoveredDevSession: Sendable, Equatable {
  package let workspaceRoot: String
  package let sessionFilePath: String
  package let metadata: DevSessionMetadata

  package init(workspaceRoot: String, sessionFilePath: String, metadata: DevSessionMetadata) {
    self.workspaceRoot = workspaceRoot
    self.sessionFilePath = sessionFilePath
    self.metadata = metadata
  }

  /// Preferred `MCPEndpoint` advertised by this dev session.
  package var preferredEndpoint: MCPEndpoint? {
    if !metadata.socketPath.isEmpty {
      return .unixDomainSocket(path: metadata.socketPath)
    }
    if let port = metadata.tcpPort, port >= 1 && port <= 65_535 {
      let host = metadata.tcpHost ?? "127.0.0.1"
      guard InspectorServer.isLoopbackHost(host) else {
        return nil
      }
      return .loopbackTCP(host: InspectorServer.normalizeLoopbackHost(host), port: port)
    }
    return nil
  }
}

/// Workspace auto-discovery, loopback TCP validation, and offline dev-session inspection helpers.
package enum MCPDiscovery {
  package static let maxResourceReadBytes: Int = 4 * 1_024 * 1_024

  /// Returns the normalized current working directory path.
  package static func currentWorkspacePath() -> String {
    DevOptions.normalizedPackagePath(FileManager.default.currentDirectoryPath)
  }

  /// Parses and validates a loopback-only TCP endpoint (`host:port`, `[::1]:port`, or bare `port`).
  package static func parseLoopbackTCP(
    _ raw: String
  ) throws(PackageError) -> (host: String, port: Int) {
    do {
      return try InspectorTransport.parseLoopbackTCP(raw, allowZeroPort: false)
    } catch LoopbackTCPParseError.empty {
      throw .emptyValue(flag: "--tcp")
    } catch {
      throw .invalidConfiguration(error.description)
    }
  }

  /// Walks upward from `workspacePath` looking for `.serena/dev-session.json`.
  package static func discoverDevSession(
    startingAt workspacePath: String
  ) -> DiscoveredDevSession? {
    var current = DevOptions.normalizedPackagePath(workspacePath)
    var visited: Set<String> = []
    while !current.isEmpty && visited.insert(current).inserted {
      let sessionPath = DevRunner.devSessionFilePath(forPackagePath: current)
      if PackageFileSystem.isRegularFile(at: sessionPath),
        let meta = try? DevRunner.readDevSession(inPackagePath: current)
      {
        return DiscoveredDevSession(
          workspaceRoot: current,
          sessionFilePath: sessionPath,
          metadata: meta
        )
      }
      let parent = PackageFileSystem.parentDirectory(of: current)
      if parent == current || parent == "." {
        break
      }
      current = parent
    }
    return nil
  }

  /// Walks upward from `workspacePath` looking for a regular file at relative path `relativePath`.
  package static func discoverFileUpward(
    relativePath: String,
    startingAt workspacePath: String
  ) -> String? {
    var current = DevOptions.normalizedPackagePath(workspacePath)
    var visited: Set<String> = []
    while !current.isEmpty && visited.insert(current).inserted {
      let candidate = PackageFileSystem.joinPath(current, relativePath)
      if PackageFileSystem.isRegularFile(at: candidate) {
        return candidate
      }
      let parent = PackageFileSystem.parentDirectory(of: current)
      if parent == current || parent == "." {
        break
      }
      current = parent
    }
    return nil
  }

  /// Resolves the active `InspectorTransport` for `options`, dynamically refreshing
  /// `.serena/dev-session.json` when auto-discovery is enabled.
  package static func resolveLiveTransport(
    for options: MCPOptions,
    environment: (@Sendable (String) -> String?)? = nil
  ) throws -> InspectorTransport {
    if !options.autoDiscover {
      if let endpoint = options.endpoint {
        return endpoint.inspectorTransport
      }
      throw MCPDiscoveryError.noActiveSession(workspacePath: options.workspacePath)
    }
    if let discovered = Self.discoverDevSession(startingAt: options.workspacePath),
      let endpoint = discovered.preferredEndpoint
    {
      return endpoint.inspectorTransport
    }
    if let endpoint = options.endpoint {
      return endpoint.inspectorTransport
    }
    if let envEndpoint = try Self.endpointFromEnvironment(environment) {
      return envEndpoint.inspectorTransport
    }
    throw MCPDiscoveryError.noActiveSession(workspacePath: options.workspacePath)
  }

  internal static func endpointFromEnvironment(
    _ environment: (@Sendable (String) -> String?)?
  ) throws(PackageError) -> MCPEndpoint? {
    let sock =
      environment?("SERENA_INSPECTOR_SOCK")
      ?? (environment == nil ? SerenaConfiguration.string(forKey: "serena.inspector.sock") : nil)
    if let sock, !sock.isEmpty {
      try PackageOptions.validateFilePath(sock, field: "inspector socket")
      return .unixDomainSocket(path: sock)
    }
    let tcp =
      environment?("SERENA_INSPECTOR_TCP")
      ?? (environment == nil ? SerenaConfiguration.string(forKey: "serena.inspector.tcp") : nil)
    if let tcp, !tcp.isEmpty {
      let (host, port) = try Self.parseLoopbackTCP(tcp)
      return .loopbackTCP(host: host, port: port)
    }
    return nil
  }

  internal static func isPath(_ path: String, insideDirectory directory: String) -> Bool {
    guard POSIXFileIO.isValidPath(path), POSIXFileIO.isValidPath(directory) else { return false }
    let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    let resolvedDir = Self.trimTrailingSlash(
      URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
    )
    if resolvedDir == "/" {
      return resolvedPath.hasPrefix("/")
    }
    return resolvedPath == resolvedDir || resolvedPath.hasPrefix(resolvedDir + "/")
  }

  private static func trimTrailingSlash(_ path: String) -> String {
    var result = path
    while result.count > 1 && result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }

  internal static func safeDevLogPath(for discovered: DiscoveredDevSession) -> String {
    let defaultPath = DevRunner.devLogFilePath(forPackagePath: discovered.workspaceRoot)
    let candidate = discovered.metadata.logPath
    guard !candidate.isEmpty, POSIXFileIO.isValidPath(candidate) else {
      return defaultPath
    }
    let serenaDir = DevRunner.serenaStateDirectory(forPackagePath: discovered.workspaceRoot)
    guard Self.isPath(candidate, insideDirectory: serenaDir) else {
      return defaultPath
    }
    return candidate
  }

  internal static func readBoundedUTF8(
    at path: String,
    withinDirectory directory: String? = nil,
    maxBytes: Int = maxResourceReadBytes,
    noFollow: Bool = false
  ) -> String? {
    guard POSIXFileIO.isValidPath(path) else {
      return nil
    }
    if let directory, !Self.isPath(path, insideDirectory: directory) {
      return nil
    }
    guard
      let bytes = try? BoundedFileIO.readAll(at: path, maxBytes: maxBytes, noFollow: noFollow)
    else {
      return nil
    }
    return String(validating: bytes, as: UTF8.self)
  }

  internal static func handleDevStatus(
    args: [String: JSONValue],
    defaultWorkspace: String
  ) throws -> JSONValue {
    let workspace = try Self.resolveWorkspaceArg(args, defaultWorkspace: defaultWorkspace)
    if let discovered = Self.discoverDevSession(startingAt: workspace) {
      let meta = discovered.metadata
      let socketExists =
        !meta.socketPath.isEmpty && PackageFileSystem.fileExists(at: meta.socketPath)
      let logPath = Self.safeDevLogPath(for: discovered)
      let logBytes =
        PackageFileSystem.isRegularFile(at: logPath)
        ? PackageFileSystem.fileSize(at: logPath)
        : 0
      return .object([
        "active": .bool(true),
        "workspacePath": .string(discovered.workspaceRoot),
        "sessionFilePath": .string(discovered.sessionFilePath),
        "appName": .string(meta.appName),
        "product": .string(meta.product),
        "pid": .int(Int64(meta.pid)),
        "status": .string(meta.status),
        "lastBuildStatus": .string(meta.lastBuildStatus),
        "socketPath": meta.socketPath.isEmpty ? .null : .string(meta.socketPath),
        "socketExists": .bool(socketExists),
        "tcpHost": meta.tcpHost.map { .string($0) } ?? .null,
        "tcpPort": meta.tcpPort.map { .int(Int64($0)) } ?? .null,
        "logPath": .string(logPath),
        "logBytes": .int(logBytes),
        "updatedAt": .int(meta.updatedAt),
      ])
    }
    let fallbackLog =
      Self.discoverFileUpward(relativePath: ".serena/dev.log", startingAt: workspace)
      ?? DevRunner.devLogFilePath(forPackagePath: workspace)
    let logBytes =
      PackageFileSystem.isRegularFile(at: fallbackLog)
      ? PackageFileSystem.fileSize(at: fallbackLog)
      : 0
    return .object([
      "active": .bool(false),
      "workspacePath": .string(workspace),
      "sessionFilePath": .null,
      "appName": .null,
      "product": .null,
      "pid": .null,
      "status": .string("offline"),
      "lastBuildStatus": .string("unknown"),
      "socketPath": .null,
      "socketExists": .bool(false),
      "tcpHost": .null,
      "tcpPort": .null,
      "logPath": .string(fallbackLog),
      "logBytes": .int(logBytes),
      "updatedAt": .null,
    ])
  }

  internal static func handleDevLogs(
    args: [String: JSONValue],
    defaultWorkspace: String
  ) throws -> JSONValue {
    let workspace = try Self.resolveWorkspaceArg(args, defaultWorkspace: defaultWorkspace)
    let maxLines: Int
    if let rawLines = args["maxLines"], !rawLines.isNull {
      guard let parsed = rawLines.intValue else {
        throw JSONRPCError.makeInvalidParams("Parameter 'maxLines' must be an integer")
      }
      maxLines = Int(min(max(parsed, Int64(1)), Int64(2_000)))
    } else {
      maxLines = 100
    }
    let logPath: String
    if let discovered = Self.discoverDevSession(startingAt: workspace) {
      logPath = Self.safeDevLogPath(for: discovered)
    } else if let found = Self.discoverFileUpward(
      relativePath: ".serena/dev.log",
      startingAt: workspace
    ) {
      logPath = found
    } else {
      logPath = DevRunner.devLogFilePath(forPackagePath: workspace)
    }
    let tail = DevRunner.readDevLogTail(at: logPath, maxLines: maxLines)
    return .object([
      "logPath": .string(tail.logPath),
      "exists": .bool(tail.exists),
      "lineCount": .int(Int64(tail.lines.count)),
      "truncated": .bool(tail.truncated),
      "lines": .array(tail.lines.map { .string($0) }),
    ])
  }

  private static func resolveWorkspaceArg(
    _ args: [String: JSONValue],
    defaultWorkspace: String
  ) throws -> String {
    guard let raw = args["workspace"], !raw.isNull else {
      return defaultWorkspace
    }
    guard let path = raw.stringValue, !path.isEmpty, !path.utf8.contains(0) else {
      throw JSONRPCError.makeInvalidParams(
        "Parameter 'workspace' must be a non-empty path without NUL bytes"
      )
    }
    return DevOptions.normalizedPackagePath(path)
  }
}
