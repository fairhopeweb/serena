public import NIOCore
public import NIOPosix
private import Synchronization

/// Typed parse errors for loopback-only TCP endpoint strings (`PORT`, `127.0.0.1:PORT`,
/// `localhost:PORT`, `[::1]:PORT`).
public enum LoopbackTCPParseError: Error, Sendable, Equatable, CustomStringConvertible {
  case empty
  case invalidFormat(String)
  case nonLoopbackHost(String)
  case invalidPort(String, minPort: Int)

  public var description: String {
    switch self {
    case .empty:
      return "TCP endpoint value must not be empty"
    case .invalidFormat(let raw):
      return
        "Invalid TCP endpoint '\(raw)'; expected PORT, 127.0.0.1:PORT, localhost:PORT, "
        + "or [::1]:PORT"
    case .nonLoopbackHost(let host):
      return
        "Non-loopback TCP host '\(host)' is rejected; only 127.0.0.1, localhost, or ::1 allowed"
    case .invalidPort(let raw, let minPort):
      return "Invalid TCP port '\(raw)'; expected integer digits in \(minPort)...65535"
    }
  }
}

extension InspectorTransport {
  /// Parses and validates a loopback-only TCP endpoint (`PORT`, `127.0.0.1:PORT`, `localhost:PORT`,
  /// or `[::1]:PORT`), requiring strict ASCII digits for the port and rejecting non-loopback hosts.
  public static func parseLoopbackTCP(
    _ raw: String,
    allowZeroPort: Bool
  ) throws(LoopbackTCPParseError) -> (host: String, port: Int) {
    let minPort = allowZeroPort ? 0 : 1
    let trimmed = Self.trimASCIIWhitespace(raw)
    guard !trimmed.isEmpty else {
      throw .empty
    }
    let withoutScheme =
      trimmed.lowercased().hasPrefix("tcp://")
      ? String(trimmed.dropFirst("tcp://".count))
      : trimmed
    guard !withoutScheme.isEmpty else {
      throw .invalidFormat(raw)
    }

    if !withoutScheme.contains(":") {
      let port = try Self.parseStrictASCIIDigitPort(withoutScheme, minPort: minPort)
      return ("127.0.0.1", port)
    }

    let host: String
    let portText: String
    if withoutScheme.hasPrefix("[") {
      guard let closeBracket = withoutScheme.firstIndex(of: "]") else {
        throw .invalidFormat(raw)
      }
      let hostStart = withoutScheme.index(after: withoutScheme.startIndex)
      let innerHost = String(withoutScheme[hostStart..<closeBracket])
      let afterBracket = withoutScheme.index(after: closeBracket)
      guard afterBracket < withoutScheme.endIndex, withoutScheme[afterBracket] == ":" else {
        throw .invalidFormat(raw)
      }
      host = innerHost
      portText = String(withoutScheme[withoutScheme.index(after: afterBracket)...])
    } else {
      let parts = withoutScheme.split(separator: ":", omittingEmptySubsequences: false)
      guard parts.count == 2 else {
        throw .invalidFormat(raw)
      }
      host = String(parts[0])
      portText = String(parts[1])
    }

    guard !host.isEmpty else {
      throw .invalidFormat(raw)
    }
    guard InspectorServer.isLoopbackHost(host) else {
      throw .nonLoopbackHost(host)
    }
    let port = try Self.parseStrictASCIIDigitPort(portText, minPort: minPort)
    return (InspectorServer.normalizeLoopbackHost(host), port)
  }

  private static func parseStrictASCIIDigitPort(
    _ text: String,
    minPort: Int
  ) throws(LoopbackTCPParseError) -> Int {
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
      let port = Int(text),
      port >= minPort && port <= 65_535
    else {
      throw .invalidPort(text, minPort: minPort)
    }
    return port
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    var start = text.startIndex
    var end = text.endIndex
    while start < end && Self.isASCIIWS(text[start]) {
      start = text.index(after: start)
    }
    while end > start && Self.isASCIIWS(text[text.index(before: end)]) {
      end = text.index(before: end)
    }
    return String(text[start..<end])
  }

  private static func isASCIIWS(_ ch: Character) -> Bool {
    ch == " " || ch == "\t" || ch == "\r" || ch == "\n"
  }
}

/// Errors thrown by `InspectorClient` on transport closure or protocol violations.
public enum InspectorClientError: Error, Sendable, Equatable {
  case connectionClosed
  case unexpectedResponseID(expected: JSONRPCID, received: JSONRPCID)
}

/// Lightweight async `NIOPosix` JSON-RPC 2.0 client for talking to a live `InspectorServer` over
/// Unix Domain Sockets or loopback TCP.
public final class InspectorClient: Sendable {
  private final class PendingRequest: Sendable {
    let token: UInt64
    let rawLine: String
    private let continuation: Mutex<CheckedContinuation<String, any Error>?>

    init(token: UInt64, rawLine: String, continuation: CheckedContinuation<String, any Error>) {
      self.token = token
      self.rawLine = rawLine
      self.continuation = Mutex(continuation)
    }

    var isResolved: Bool {
      continuation.withLock { $0 == nil }
    }

    @discardableResult
    func resume(with result: Result<String, any Error>) -> Bool {
      let taken: CheckedContinuation<String, any Error>? = continuation.withLock { slot in
        let existing = slot
        slot = nil
        return existing
      }
      guard let taken else { return false }
      taken.resume(with: result)
      return true
    }
  }

  private struct State: Sendable {
    var nextRequestID: Int64 = 1
    var nextCallToken: UInt64 = 1
    var isClosed: Bool = false
    var pendingByToken: [UInt64: PendingRequest] = [:]
    var cancelledTokens: Set<UInt64> = []
  }

  private final class StateBox: Sendable {
    let mutex = Mutex(State())
  }

  private let channel: any Channel
  private let requestContinuation: AsyncStream<PendingRequest>.Continuation
  private let driverTask: Task<Void, Never>
  private let stateBox: StateBox

  private init(asyncChannel: NIOAsyncChannel<String, String>) {
    self.channel = asyncChannel.channel
    let box = StateBox()
    self.stateBox = box

    let (stream, continuation) = AsyncStream.makeStream(of: PendingRequest.self)
    self.requestContinuation = continuation

    self.driverTask = Task {
      await Self.driveConnection(
        asyncChannel: asyncChannel,
        requests: stream,
        requestContinuation: continuation,
        stateBox: box
      )
    }
  }

  deinit {
    stateBox.mutex.withLock { $0.isClosed = true }
    requestContinuation.finish()
    channel.close(promise: nil)
  }

  /// Connects to a running `InspectorServer` at `transport`.
  public static func connect(
    to transport: InspectorTransport,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
    maxLineBytes: Int = InspectorServer.defaultMaxLineBytes
  ) async throws -> InspectorClient {
    let lineCap = max(maxLineBytes, 1_024)
    var bootstrap = ClientBootstrap(group: eventLoopGroup)
      .connectTimeout(.seconds(5))
    if case .loopbackTCP = transport {
      bootstrap = bootstrap.channelOption(.tcpOption(.tcp_nodelay), value: 1)
    }

    typealias ClientChannel = NIOAsyncChannel<String, String>
    let initializer: @Sendable (any Channel) -> EventLoopFuture<ClientChannel> = { channel in
      channel.eventLoop.makeCompletedFuture {
        try channel.pipeline.syncOperations.addHandler(
          ByteToMessageHandler(LineFramingDecoder(maxLineBytes: lineCap))
        )
        try channel.pipeline.syncOperations.addHandler(
          MessageToByteHandler(LineFramingEncoder())
        )
        return try ClientChannel(wrappingChannelSynchronously: channel)
      }
    }

    let asyncChannel: ClientChannel
    switch transport {
    case .unixDomainSocket(let path):
      asyncChannel = try await bootstrap.connect(
        unixDomainSocketPath: path,
        channelInitializer: initializer
      )
    case .loopbackTCP(let host, let port):
      guard InspectorServer.isLoopbackHost(host) else {
        throw InspectorServerError.nonLoopbackHostRejected(host: host)
      }
      asyncChannel = try await bootstrap.connect(
        host: InspectorServer.normalizeLoopbackHost(host),
        port: port,
        channelInitializer: initializer
      )
    }
    return InspectorClient(asyncChannel: asyncChannel)
  }

  /// Sends a JSON-RPC 2.0 request for `method` and returns its decoded `result` payload.
  public func call(method: String, params: JSONValue? = nil) async throws -> JSONValue {
    try Task.checkCancellation()
    let requestID: Int64 = stateBox.mutex.withLock { current in
      let id = current.nextRequestID
      current.nextRequestID &+= 1
      return id
    }
    let expectedID = JSONRPCID.int(requestID)
    let request = JSONRPCRequest(id: expectedID, method: method, params: params)
    let replyLine = try await sendRawLine(request.encode())
    let response = try JSONRPCResponse.parse(replyLine)
    guard response.id == expectedID else {
      throw InspectorClientError.unexpectedResponseID(expected: expectedID, received: response.id)
    }
    if let error = response.error {
      throw error
    }
    return response.result ?? .null
  }

  /// Sends a single newline-free JSON-RPC line and awaits the server's raw response line.
  public func sendRawLine(_ line: String) async throws -> String {
    try Task.checkCancellation()
    if line.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) {
      throw InspectorFramingError.embeddedNewline
    }
    let token: UInt64 = try stateBox.mutex.withLock { current in
      if current.isClosed {
        throw InspectorClientError.connectionClosed
      }
      let next = current.nextCallToken
      current.nextCallToken &+= 1
      return next
    }

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let pending = PendingRequest(token: token, rawLine: line, continuation: continuation)
        let immediateError: (any Error)? = stateBox.mutex.withLock { current in
          if current.isClosed {
            return InspectorClientError.connectionClosed
          }
          if current.cancelledTokens.remove(token) != nil {
            return CancellationError()
          }
          current.pendingByToken[token] = pending
          return nil
        }
        if let immediateError {
          pending.resume(with: .failure(immediateError))
          return
        }
        let yieldResult = requestContinuation.yield(pending)
        if case .terminated = yieldResult {
          stateBox.mutex.withLock { current in
            _ = current.pendingByToken.removeValue(forKey: token)
          }
          pending.resume(with: .failure(InspectorClientError.connectionClosed))
        }
      }
    } onCancel: {
      let cancelled: PendingRequest? = stateBox.mutex.withLock { current in
        if let existing = current.pendingByToken.removeValue(forKey: token) {
          return existing
        }
        current.cancelledTokens.insert(token)
        return nil
      }
      cancelled?.resume(with: .failure(CancellationError()))
    }
  }

  /// Closes the underlying connection and awaits full channel shutdown.
  public func close() async {
    stateBox.mutex.withLock { $0.isClosed = true }
    requestContinuation.finish()
    channel.close(promise: nil)
    await driverTask.value
  }

  private static func driveConnection(
    asyncChannel: NIOAsyncChannel<String, String>,
    requests: AsyncStream<PendingRequest>,
    requestContinuation: AsyncStream<PendingRequest>.Continuation,
    stateBox: StateBox
  ) async {
    var iterator = requests.makeAsyncIterator()
    var activeRequest: PendingRequest?
    var terminalError: any Error = InspectorClientError.connectionClosed

    do {
      try await asyncChannel.executeThenClose { inbound, outbound in
        var inboundIterator = inbound.makeAsyncIterator()
        while let pending = await iterator.next() {
          if pending.isResolved {
            continue
          }
          activeRequest = pending
          try await outbound.write(pending.rawLine)
          guard let reply = try await inboundIterator.next() else {
            activeRequest = nil
            stateBox.mutex.withLock { current in
              _ = current.pendingByToken.removeValue(forKey: pending.token)
            }
            pending.resume(with: .failure(InspectorClientError.connectionClosed))
            break
          }
          activeRequest = nil
          stateBox.mutex.withLock { current in
            _ = current.pendingByToken.removeValue(forKey: pending.token)
          }
          pending.resume(with: .success(reply))
        }
      }
    } catch let error as ChannelError
      where error == .ioOnClosedChannel || error == .eof || error == .alreadyClosed
    {
      terminalError = InspectorClientError.connectionClosed
    } catch {
      terminalError = error
    }

    let remainingFromMap: [PendingRequest] = stateBox.mutex.withLock { current in
      current.isClosed = true
      let pending = Array(current.pendingByToken.values)
      current.pendingByToken.removeAll()
      current.cancelledTokens.removeAll()
      return pending
    }
    requestContinuation.finish()

    if let inFlight = activeRequest {
      inFlight.resume(with: .failure(terminalError))
    }
    for pending in remainingFromMap {
      pending.resume(with: .failure(terminalError))
    }
    while let leftover = await iterator.next() {
      leftover.resume(with: .failure(terminalError))
    }
  }
}
