public import Logging
public import NIOCore
public import NIOPosix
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
/// Domain Sockets and loopback TCP with bounded line framing and deterministic graceful shutdown.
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

  private final class InFlightTaskBox: Sendable {
    private struct BoxState: Sendable {
      var cancelled: Bool = false
      var task: Task<JSONRPCResponse?, Never>?
    }

    private let state = Mutex(BoxState())

    func set(_ task: Task<JSONRPCResponse?, Never>) {
      let shouldCancel: Bool = state.withLock { current in
        if current.cancelled {
          return true
        }
        current.task = task
        return false
      }
      if shouldCancel {
        task.cancel()
      }
    }

    func clear() {
      state.withLock { $0.task = nil }
    }

    func cancel() {
      let existing: Task<JSONRPCResponse?, Never>? = state.withLock { current in
        current.cancelled = true
        let task = current.task
        current.task = nil
        return task
      }
      existing?.cancel()
    }
  }

  private struct ActiveClient: Sendable {
    let channel: any Channel
    let cancelInFlight: @Sendable () -> Void
  }

  private struct ConnectionState: Sendable {
    var isShuttingDown: Bool = false
    var clients: [ObjectIdentifier: ActiveClient] = [:]
  }

  public let transport: InspectorTransport
  public let maxLineBytes: Int

  private let target: any InspectorTarget
  private let eventLoopGroup: any EventLoopGroup
  private let logger: Logger
  private let bindState: Mutex<BindState>
  private let connections: Mutex<ConnectionState>

  public init(
    transport: InspectorTransport,
    target: any InspectorTarget,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    maxLineBytes: Int? = nil,
    logger: Logger = Logger(label: "serena.inspector")
  ) {
    self.transport = transport
    self.target = target
    self.eventLoopGroup = eventLoopGroup
    self.maxLineBytes = max(maxLineBytes ?? Self.defaultMaxLineBytes, 1_024)
    self.logger = logger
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
          if state.cancelledWaiters.remove(waiterID) != nil {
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
    if Task.isCancelled {
      let error = InspectorServerError.stoppedBeforeBind
      publishBindFailure(error)
      throw error
    }

    let serverChannel: NIOAsyncChannel<NIOAsyncChannel<String, String>, Never>
    do {
      serverChannel = try await bindServerChannel()
    } catch {
      publishBindFailure(error)
      throw error
    }

    guard let localAddress = serverChannel.channel.localAddress else {
      serverChannel.channel.close(promise: nil)
      cleanupUnixSocketIfNeeded()
      let error = InspectorServerError.missingBoundAddress
      publishBindFailure(error)
      throw error
    }
    publishBoundAddress(localAddress)
    logger.info("Serena inspector listening on \(localAddress)")

    do {
      try await serveUntilShutdown(serverChannel: serverChannel)
      clearBoundAddress()
      cleanupUnixSocketIfNeeded()
    } catch {
      clearBoundAddress()
      cleanupUnixSocketIfNeeded()
      throw error
    }
  }
}

extension InspectorServer {
  internal static func isLoopbackHost(_ host: String) -> Bool {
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
        host: host,
        port: port,
        childChannelInitializer: childInitializer
      )
    }
  }

  private func serveUntilShutdown(
    serverChannel: NIOAsyncChannel<NIOAsyncChannel<String, String>, Never>
  ) async throws {
    let listeningChannel = serverChannel.channel
    try await withTaskCancellationOrGracefulShutdownHandler {
      try await serverChannel.executeThenClose { inbound in
        await withDiscardingTaskGroup { group in
          do {
            for try await clientChannel in inbound {
              group.addTask {
                await self.serveClient(clientChannel)
              }
            }
          } catch {
            logger.debug("Inspector accept loop exited: \(error)")
          }
        }
      }
    } onCancelOrGracefulShutdown: {
      listeningChannel.close(promise: nil)
      self.closeAllActiveClients()
    }
  }

  private func serveClient(_ clientChannel: NIOAsyncChannel<String, String>) async {
    let rawChannel = clientChannel.channel
    let inFlight = InFlightTaskBox()
    guard registerClient(channel: rawChannel, cancelInFlight: { inFlight.cancel() }) else {
      rawChannel.close(promise: nil)
      return
    }
    defer {
      inFlight.cancel()
      unregisterClient(channel: rawChannel)
    }
    do {
      try await clientChannel.executeThenClose { inbound, outbound in
        for try await line in inbound {
          let trimmed = Self.trimASCIIWhitespace(line)
          if trimmed.isEmpty {
            continue
          }
          let task = Task { await self.processRequestLine(trimmed) }
          inFlight.set(task)
          let response = await task.value
          inFlight.clear()
          if let response {
            try await outbound.write(response.encode())
          }
        }
      }
    } catch {
      logger.debug("Inspector client disconnected: \(error)")
    }
  }

  private func processRequestLine(_ line: String) async -> JSONRPCResponse? {
    switch JSONRPCRequest.parse(line) {
    case .failure(let failure):
      return .failure(id: failure.id, error: failure.error)
    case .success(let request):
      do {
        let result = try await target.handle(method: request.method, params: request.params)
        guard let id = request.id else { return nil }
        return .success(id: id, result: result)
      } catch let rpcError as JSONRPCError {
        guard let id = request.id else { return nil }
        return .failure(id: id, error: rpcError)
      } catch {
        guard let id = request.id else { return nil }
        return .failure(id: id, error: .makeInternalError(String(describing: error)))
      }
    }
  }

  private func publishBoundAddress(_ address: SocketAddress) {
    let waiters: [CheckedContinuation<SocketAddress, any Error>] = bindState.withLock { state in
      state.address = address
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

  private func clearBoundAddress() {
    bindState.withLock { state in
      state.address = nil
    }
  }

  private func registerClient(
    channel: any Channel,
    cancelInFlight: @escaping @Sendable () -> Void
  ) -> Bool {
    connections.withLock { state in
      guard !state.isShuttingDown else { return false }
      state.clients[ObjectIdentifier(channel)] = ActiveClient(
        channel: channel,
        cancelInFlight: cancelInFlight
      )
      return true
    }
  }

  private func unregisterClient(channel: any Channel) {
    connections.withLock { state in
      _ = state.clients.removeValue(forKey: ObjectIdentifier(channel))
    }
  }

  private func closeAllActiveClients() {
    let activeClients: [ActiveClient] = connections.withLock { state in
      state.isShuttingDown = true
      let current = Array(state.clients.values)
      state.clients.removeAll()
      return current
    }
    for client in activeClients {
      client.cancelInFlight()
      client.channel.close(promise: nil)
    }
  }

  private func cleanupUnixSocketIfNeeded() {
    if case .unixDomainSocket(let path) = transport {
      POSIXSocketSupport.unlinkIfSocket(path: path)
    }
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var start = 0
    var end = bytes.count
    while start < end && isASCIIWhitespace(bytes[start]) {
      start += 1
    }
    while end > start && isASCIIWhitespace(bytes[end - 1]) {
      end -= 1
    }
    if start == 0 && end == bytes.count {
      return text
    }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }
}
