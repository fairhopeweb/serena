public import Logging
public import NIOCore
public import NIOPosix
private import SerenaCore
public import ServiceLifecycle
private import Synchronization

/// Transport endpoint for Serena's embedded live agent inspector server and client.
public enum InspectorTransport: Sendable, Equatable, CustomStringConvertible {
  case unixDomainSocket(path: String)
  case loopbackTCP(host: String = "127.0.0.1", port: Int = 0)

  public var description: String {
    switch self {
    case .unixDomainSocket(let path):
      return "unix://\(path)"
    case .loopbackTCP(let host, let port):
      return "tcp://\(host):\(port)"
    }
  }
}

/// Lifecycle and transport safety errors thrown by `InspectorServer`.
public enum InspectorServerError: Error, Sendable, Equatable {
  case missingBoundAddress
  case stoppedBeforeBind
  case unixSocketPathNotASocket(path: String)
  case unixSocketCleanupFailed(path: String, errno: Int32)
  case nonLoopbackHostRejected(host: String)
}

/// Embedded `SwiftNIO` + `ServiceLifecycle` live JSON-RPC 2.0 inspector server supporting Unix
/// Domain Sockets and loopback TCP with bounded line framing, structured cancellation, and
/// restartable lifecycle management.
public final class InspectorServer: Service, Sendable {
  /// Default per-line frame cap (4 MiB) to prevent unbounded memory growth.
  public static let defaultMaxLineBytes: Int = 4_194_304

  private struct BindState: Sendable {
    var address: SocketAddress?
    var failure: (any Error)?
    var nextWaiterID: UInt64 = 1
    var waiters: [UInt64: CheckedContinuation<SocketAddress, any Error>] = [:]
    var cancelledWaiters: Set<UInt64> = []
  }

  private struct ConnectionState: Sendable {
    var isShuttingDown: Bool = false
    var nextClientID: UInt64 = 1
    var activeChannels: [ObjectIdentifier: any Channel] = [:]
  }

  public let transport: InspectorTransport
  public let maxLineBytes: Int

  private let target: any InspectorTarget
  private let eventLoopGroup: any EventLoopGroup
  private let configuredLogger: Logger?
  private let bindState: Mutex<BindState>
  private let connections: Mutex<ConnectionState>

  public init(
    transport: InspectorTransport,
    target: any InspectorTarget,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    maxLineBytes: Int? = nil,
    logger: Logger? = nil
  ) {
    self.transport = transport
    self.target = target
    self.eventLoopGroup = eventLoopGroup
    self.maxLineBytes = max(maxLineBytes ?? Self.defaultMaxLineBytes, 1_024)
    self.configuredLogger = logger
    self.bindState = Mutex(BindState())
    self.connections = Mutex(ConnectionState())
  }

  /// Bound listening address while `run()` is actively listening, or `nil` before bind/after stop.
  public var boundAddress: SocketAddress? {
    bindState.withLock { $0.address }
  }

  /// Bound TCP port while `run()` is actively listening on loopback TCP, or `nil` otherwise.
  public var boundPort: Int? {
    boundAddress?.port
  }

  /// Suspends until the server has bound its listening socket, respecting task cancellation.
  public func waitUntilListening() async throws -> SocketAddress {
    try Task.checkCancellation()
    if let immediate = checkImmediateBindState() {
      return try immediate.get()
    }
    let waiterID: UInt64 = bindState.withLock { state in
      let id = state.nextWaiterID
      state.nextWaiterID &+= 1
      return id
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<SocketAddress, any Error>? = bindState.withLock { state in
          if let address = state.address {
            return .success(address)
          }
          if let failure = state.failure {
            return .failure(failure)
          }
          if state.cancelledWaiters.remove(waiterID) != nil || Task.isCancelled {
            return .failure(CancellationError())
          }
          state.waiters[waiterID] = continuation
          return nil
        }
        if let immediate {
          continuation.resume(with: immediate)
        }
      }
    } onCancel: {
      let waiter: CheckedContinuation<SocketAddress, any Error>? = bindState.withLock { state in
        if let existing = state.waiters.removeValue(forKey: waiterID) {
          return existing
        }
        state.cancelledWaiters.insert(waiterID)
        return nil
      }
      waiter?.resume(throwing: CancellationError())
    }
  }

  /// Runs the inspector accept loop until graceful shutdown or task cancellation.
  public func run() async throws {
    try await runWithScopedLogger { baseLogger in
      prepareForRun()

      if Task.isCancelled {
        try failBeforeBind(InspectorServerError.stoppedBeforeBind)
      }
      if Task.isShuttingDownGracefully {
        resetStateForRestart(waiterError: InspectorServerError.stoppedBeforeBind)
        return
      }

      let serverChannel: NIOAsyncChannel<NIOAsyncChannel<String, String>, Never>
      do {
        serverChannel = try await bindServerChannel()
      } catch {
        baseLogger.error("Serena inspector failed to bind", error: error)
        try failBeforeBind(error)
      }

      if Task.isCancelled {
        try? await serverChannel.channel.close().get()
        cleanupUnixSocketIfNeeded()
        try failBeforeBind(InspectorServerError.stoppedBeforeBind)
      }
      if Task.isShuttingDownGracefully {
        try? await serverChannel.channel.close().get()
        cleanupUnixSocketIfNeeded()
        resetStateForRestart(waiterError: InspectorServerError.stoppedBeforeBind)
        return
      }

      guard let localAddress = serverChannel.channel.localAddress else {
        try? await serverChannel.channel.close().get()
        cleanupUnixSocketIfNeeded()
        let error = InspectorServerError.missingBoundAddress
        baseLogger.error("Serena inspector missing bound address", error: error)
        try failBeforeBind(error)
      }

      publishBoundAddress(localAddress)
      defer {
        resetStateForRestart(waiterError: InspectorServerError.stoppedBeforeBind)
        cleanupUnixSocketIfNeeded()
      }

      try await withLogger(mergingMetadata: ["address": "\(localAddress)"]) { listeningLogger in
        listeningLogger.info("Serena inspector listening")
        try await serveUntilShutdown(serverChannel: serverChannel, logger: listeningLogger)
        listeningLogger.debug("Serena inspector stopped")
      }
    }
  }
}

extension InspectorServer {
  /// Normalizes a bracketed IPv6 loopback host such as `[::1]` into `::1`.
  public static func normalizeLoopbackHost(_ host: String) -> String {
    if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
      return String(host.dropFirst().dropLast())
    }
    return host
  }

  /// Formats a loopback `(host, port)` pair for CLI flags and env vars (`[::1]:port` for IPv6).
  public static func formatLoopbackEndpoint(host: String, port: Int) -> String {
    let normalized = Self.normalizeLoopbackHost(host)
    if normalized.contains(":") {
      return "[\(normalized)]:\(port)"
    }
    return "\(normalized):\(port)"
  }

  /// Returns `true` when `host` resolves strictly to a local loopback address (`127.x.y.z`,
  /// `localhost`, or IPv6 `::1`).
  public static func isLoopbackHost(_ host: String) -> Bool {
    let lower = host.lowercased()
    if lower == "localhost" || lower == "::1" || lower == "[::1]" || lower == "0:0:0:0:0:0:0:1" {
      return true
    }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "127" else {
      return false
    }
    for octet in parts.dropFirst() {
      guard !octet.isEmpty, octet.count <= 3 else { return false }
      guard octet.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return false }
      guard let value = Int(octet), value >= 0 && value <= 255 else { return false }
    }
    return true
  }

  private func runWithScopedLogger(
    _ operation: (Logger) async throws -> Void
  ) async throws {
    let baseMetadata: Logger.Metadata = [
      "serena.component": "inspector",
      "transport": "\(transport)",
    ]
    if var explicit = configuredLogger {
      for (key, value) in baseMetadata {
        explicit[metadataKey: key] = value
      }
      try await withLogger(explicit) { scoped in
        try await operation(scoped)
      }
    } else {
      try await withLogger(mergingMetadata: baseMetadata) { scoped in
        try await operation(scoped)
      }
    }
  }

  private func checkImmediateBindState() -> Result<SocketAddress, any Error>? {
    bindState.withLock { state in
      if let address = state.address {
        return .success(address)
      }
      if let failure = state.failure {
        return .failure(failure)
      }
      return nil
    }
  }

  private func bindServerChannel() async throws -> NIOAsyncChannel<
    NIOAsyncChannel<String, String>, Never
  > {
    switch transport {
    case .unixDomainSocket(let path):
      try POSIXSocketSupport.removeStaleSocketIfSafe(at: path)
    case .loopbackTCP(let host, _):
      guard Self.isLoopbackHost(host) else {
        throw InspectorServerError.nonLoopbackHostRejected(host: host)
      }
    }

    let lineCap = maxLineBytes
    var bootstrap = ServerBootstrap(group: eventLoopGroup)
      .serverChannelOption(.backlog, value: 128)
      .childChannelOption(.maxMessagesPerRead, value: 16)

    if case .loopbackTCP = transport {
      bootstrap =
        bootstrap
        .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
        .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
    }

    typealias ChildChannel = NIOAsyncChannel<String, String>
    let childInitializer: @Sendable (any Channel) -> EventLoopFuture<ChildChannel> = { channel in
      channel.eventLoop.makeCompletedFuture {
        try channel.pipeline.syncOperations.addHandler(
          ByteToMessageHandler(LineFramingDecoder(maxLineBytes: lineCap))
        )
        try channel.pipeline.syncOperations.addHandler(
          MessageToByteHandler(LineFramingEncoder())
        )
        return try ChildChannel(wrappingChannelSynchronously: channel)
      }
    }

    switch transport {
    case .unixDomainSocket(let path):
      return try await bootstrap.bind(
        unixDomainSocketPath: path,
        cleanupExistingSocketFile: false,
        childChannelInitializer: childInitializer
      )
    case .loopbackTCP(let host, let port):
      return try await bootstrap.bind(
        host: Self.normalizeLoopbackHost(host),
        port: port,
        childChannelInitializer: childInitializer
      )
    }
  }

  private func serveUntilShutdown(
    serverChannel: NIOAsyncChannel<NIOAsyncChannel<String, String>, Never>,
    logger: Logger
  ) async throws {
    let listeningChannel = serverChannel.channel
    try await cancelWhenGracefulShutdown {
      try await withTaskCancellationHandler {
        try await serverChannel.executeThenClose { inbound in
          await withDiscardingTaskGroup { group in
            do {
              for try await clientChannel in inbound {
                let clientID = self.nextClientID()
                let added = group.addTaskUnlessCancelled {
                  await self.serveClient(clientChannel, clientID: clientID)
                }
                if !added {
                  clientChannel.channel.close(promise: nil)
                  break
                }
              }
            } catch is CancellationError {
              logger.debug("Serena inspector accept loop cancelled")
            } catch {
              logger.debug("Serena inspector accept loop exited", error: error)
            }
          }
        }
      } onCancel: {
        listeningChannel.close(promise: nil)
        self.closeAllActiveChannels()
      }
    }
  }

  private func serveClient(
    _ clientChannel: NIOAsyncChannel<String, String>,
    clientID: UInt64
  ) async {
    let rawChannel = clientChannel.channel
    guard !Task.isCancelled, registerChannel(rawChannel) else {
      rawChannel.close(promise: nil)
      return
    }
    defer {
      unregisterChannel(rawChannel)
    }

    let clientLabel = Self.describeClient(channel: rawChannel, id: clientID)
    await withLogger(mergingMetadata: ["client": "\(clientLabel)"]) { clientLogger in
      do {
        try await withTaskCancellationHandler {
          try await clientChannel.executeThenClose { inbound, outbound in
            for try await line in inbound {
              if Task.isCancelled {
                break
              }
              let trimmed = line.trimmingASCIIWhitespace()
              if trimmed.isEmpty {
                continue
              }
              let response = await self.processRequestLine(trimmed)
              if Task.isCancelled {
                break
              }
              if let response {
                try await outbound.write(response.encode())
              }
            }
          }
        } onCancel: {
          rawChannel.close(promise: nil)
        }
      } catch is CancellationError {
        clientLogger.debug("Serena inspector client cancelled")
      } catch {
        clientLogger.debug("Serena inspector client disconnected", error: error)
      }
    }
  }

  private func processRequestLine(_ line: String) async -> JSONRPCResponse? {
    switch JSONRPCRequest.parse(line) {
    case .failure(let failure):
      Logger.current.debug(
        "Serena inspector rejected malformed JSON-RPC request",
        error: failure.error
      )
      return .failure(id: failure.id, error: failure.error)
    case .success(let request):
      return await withLogger(mergingMetadata: ["method": "\(request.method)"]) { logger in
        do {
          let result = try await target.handle(method: request.method, params: request.params)
          guard let id = request.id else { return nil }
          return .success(id: id, result: result)
        } catch is CancellationError where Task.isCancelled {
          logger.debug("Serena inspector request cancelled")
          return nil
        } catch let rpcError as JSONRPCError {
          logger.debug("Serena inspector RPC error", error: rpcError)
          guard let id = request.id else { return nil }
          return .failure(id: id, error: rpcError)
        } catch {
          logger.warning("Serena inspector request failed", error: error)
          guard let id = request.id else { return nil }
          return .failure(id: id, error: .makeInternalError(String(describing: error)))
        }
      }
    }
  }
}

extension InspectorServer {
  private func prepareForRun() {
    bindState.withLock { state in
      state.address = nil
      state.failure = nil
    }
    resetConnections()
  }

  private func failBeforeBind(_ error: any Error) throws -> Never {
    publishBindFailure(error)
    resetConnections()
    throw error
  }

  private func publishBoundAddress(_ address: SocketAddress) {
    let waiters: [CheckedContinuation<SocketAddress, any Error>] = bindState.withLock { state in
      state.address = address
      state.failure = nil
      let pending = Array(state.waiters.values)
      state.waiters.removeAll()
      state.cancelledWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(returning: address)
    }
  }

  private func publishBindFailure(_ error: any Error) {
    let waiters: [CheckedContinuation<SocketAddress, any Error>] = bindState.withLock { state in
      state.address = nil
      state.failure = error
      let pending = Array(state.waiters.values)
      state.waiters.removeAll()
      state.cancelledWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: error)
    }
  }

  private func resetStateForRestart(waiterError: any Error) {
    resetConnections()
    let waiters: [CheckedContinuation<SocketAddress, any Error>] = bindState.withLock { state in
      state.address = nil
      state.failure = nil
      let pending = Array(state.waiters.values)
      state.waiters.removeAll()
      state.cancelledWaiters.removeAll()
      return pending
    }
    for waiter in waiters {
      waiter.resume(throwing: waiterError)
    }
  }

  private func nextClientID() -> UInt64 {
    connections.withLock { state in
      let id = state.nextClientID
      state.nextClientID &+= 1
      return id
    }
  }

  private func registerChannel(_ channel: any Channel) -> Bool {
    connections.withLock { state in
      guard !state.isShuttingDown else { return false }
      state.activeChannels[ObjectIdentifier(channel)] = channel
      return true
    }
  }

  private func unregisterChannel(_ channel: any Channel) {
    connections.withLock { state in
      _ = state.activeChannels.removeValue(forKey: ObjectIdentifier(channel))
    }
  }

  private func closeAllActiveChannels() {
    let activeChannels: [any Channel] = connections.withLock { state in
      state.isShuttingDown = true
      let current = Array(state.activeChannels.values)
      state.activeChannels.removeAll()
      return current
    }
    for channel in activeChannels {
      channel.close(promise: nil)
    }
  }

  private func resetConnections() {
    let danglingChannels: [any Channel] = connections.withLock { state in
      state.isShuttingDown = false
      let current = Array(state.activeChannels.values)
      state.activeChannels.removeAll()
      return current
    }
    for channel in danglingChannels {
      channel.close(promise: nil)
    }
  }

  private static func describeClient(channel: any Channel, id: UInt64) -> String {
    if let remote = channel.remoteAddress {
      if let ip = remote.ipAddress, let port = remote.port {
        return "\(ip):\(port)"
      }
      if let path = remote.pathname, !path.isEmpty {
        return path
      }
    }
    return "client-\(id)"
  }

  private func cleanupUnixSocketIfNeeded() {
    if case .unixDomainSocket(let path) = transport {
      POSIXSocketSupport.unlinkIfSocket(path: path)
    }
  }
}
