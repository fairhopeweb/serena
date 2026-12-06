import NIOCore
import NIOPosix
import Synchronization

/// Health probe snapshot produced by `StudioLoopbackService` over pure `NIOCore` + `NIOPosix`.
struct StudioLoopbackStatus: Sendable, Equatable {
  let endpoint: String
  let statusCode: Int
  let latencyMicros: Int
  let payloadSummary: String
  let isLiveProbe: Bool

  /// Formatted millisecond latency label (e.g. `"0.4ms"`).
  var formattedLatency: String {
    let tenths = max(1, (latencyMicros + 50) / 100)
    return "\(tenths / 10).\(tenths % 10)ms"
  }

  /// Repeatable loopback telemetry fixture used for deterministic headless scenes.
  static func deterministicFixture() -> Self {
    Self(
      endpoint: "http://127.0.0.1:8088/health",
      statusCode: 200,
      latencyMicros: 380,
      payloadSummary: "ok | nio-http/1.1 | 5 files",
      isLiveProbe: false
    )
  }
}

/// Errors emitted by `StudioLoopbackService` during loopback bind or HTTP probe execution.
enum StudioLoopbackError: Error, Sendable, Equatable {
  case missingBoundPort
  case invalidPath
  case timedOut
  case malformedHTTPResponse
  case responseTooLarge
}

/// Pure `NIOCore` + `NIOPosix` HTTP/1.1 loopback health/status server (`127.0.0.1:0`) and async
/// client probe proving real Swift-on-Server networking inside Serena with zero `Foundation`.
final class StudioLoopbackService: Sendable {
  private static let maxRequestBytes = 8_192
  private static let maxResponseBytes = 65_536

  private let channel: any Channel
  private let serveTask: Task<Void, Never>
  private let isStopped = Mutex(false)

  let boundPort: Int

  var endpointURL: String {
    "http://127.0.0.1:\(boundPort)/health"
  }

  private init(
    channel: any Channel,
    boundPort: Int,
    serveTask: Task<Void, Never>
  ) {
    self.channel = channel
    self.boundPort = boundPort
    self.serveTask = serveTask
  }

  deinit {
    closeAndCancel()
  }

  /// Starts a lightweight HTTP/1.1 loopback health server bound on `127.0.0.1:0`.
  static func start(
    snapshot: StudioGitSnapshot,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton
  ) async throws -> StudioLoopbackService {
    let jsonBody = Self.encodeHealthJSON(snapshot: snapshot)
    typealias RawChild = NIOAsyncChannel<ByteBuffer, ByteBuffer>

    let bootstrap = ServerBootstrap(group: eventLoopGroup)
      .serverChannelOption(.backlog, value: 32)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)

    let serverChannel = try await bootstrap.bind(
      host: "127.0.0.1",
      port: 0
    ) { childChannel in
      childChannel.eventLoop.makeCompletedFuture {
        try RawChild(wrappingChannelSynchronously: childChannel)
      }
    }

    guard let port = serverChannel.channel.localAddress?.port, port > 0 else {
      serverChannel.channel.close(promise: nil)
      throw StudioLoopbackError.missingBoundPort
    }

    let task = Task {
      await Self.acceptLoop(serverChannel: serverChannel, jsonBody: jsonBody)
    }
    return Self(
      channel: serverChannel.channel,
      boundPort: port,
      serveTask: task
    )
  }

  /// Connects to `127.0.0.1:port` over `NIOPosix`, sends HTTP/1.1 `GET`, and enforces `timeout`.
  static func probe(
    port: Int,
    path: String = "/health",
    timeout: Duration = .seconds(3),
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton
  ) async throws -> StudioLoopbackStatus {
    guard
      !path.isEmpty,
      path.hasPrefix("/"),
      !path.utf8.contains(where: { $0 == 0x0D || $0 == 0x0A || $0 == 0x20 || $0 == 0x09 })
    else {
      throw StudioLoopbackError.invalidPath
    }

    return try await withThrowingTaskGroup(of: StudioLoopbackStatus.self) { group in
      group.addTask {
        try await Self.performProbe(
          port: port,
          path: path,
          eventLoopGroup: eventLoopGroup
        )
      }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw StudioLoopbackError.timedOut
      }
      guard let first = try await group.next() else {
        throw StudioLoopbackError.timedOut
      }
      group.cancelAll()
      return first
    }
  }

  /// Starts an ephemeral loopback server, probes `/health` over TCP, and shuts down cleanly.
  static func runSelfProbe(
    snapshot: StudioGitSnapshot,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton
  ) async -> StudioLoopbackStatus {
    do {
      let server = try await Self.start(snapshot: snapshot, eventLoopGroup: eventLoopGroup)
      let status: StudioLoopbackStatus
      do {
        status = try await Self.probe(
          port: server.boundPort,
          timeout: .seconds(3),
          eventLoopGroup: eventLoopGroup
        )
      } catch {
        await server.shutdown()
        return .deterministicFixture()
      }
      await server.shutdown()
      return status
    } catch {
      return .deterministicFixture()
    }
  }

  /// Stops the loopback listener and awaits accept-loop completion.
  func shutdown() async {
    closeAndCancel()
    await serveTask.value
  }

  private func closeAndCancel() {
    let shouldClose = isStopped.withLock { stopped -> Bool in
      if stopped { return false }
      stopped = true
      return true
    }
    if shouldClose {
      channel.close(promise: nil)
    }
    serveTask.cancel()
  }
}

extension StudioLoopbackService {
  private static func performProbe(
    port: Int,
    path: String,
    eventLoopGroup: any EventLoopGroup
  ) async throws -> StudioLoopbackStatus {
    let clock = ContinuousClock()
    let startedAt = clock.now
    typealias RawClient = NIOAsyncChannel<ByteBuffer, ByteBuffer>

    let bootstrap = ClientBootstrap(group: eventLoopGroup)
      .connectTimeout(.seconds(3))
      .channelOption(.tcpOption(.tcp_nodelay), value: 1)

    let asyncChannel = try await bootstrap.connect(
      host: "127.0.0.1",
      port: port
    ) { channel in
      channel.eventLoop.makeCompletedFuture {
        try RawClient(wrappingChannelSynchronously: channel)
      }
    }

    if Task.isCancelled {
      asyncChannel.channel.close(promise: nil)
      throw CancellationError()
    }

    let rawChannel = asyncChannel.channel
    let rawResponse: [UInt8] = try await withTaskCancellationHandler {
      try await asyncChannel.executeThenClose { inbound, outbound in
        var requestBuffer = rawChannel.allocator.buffer(capacity: 128)
        requestBuffer.writeString(
          "GET \(path) HTTP/1.1\r\n"
            + "Host: 127.0.0.1:\(port)\r\n"
            + "User-Agent: serena-studio/8.0\r\n"
            + "Connection: close\r\n\r\n"
        )
        try await outbound.write(requestBuffer)

        var collected: [UInt8] = []
        for try await var chunk in inbound {
          let readable = chunk.readableBytes
          if collected.count + readable > Self.maxResponseBytes {
            throw StudioLoopbackError.responseTooLarge
          }
          if let bytes = chunk.readBytes(length: readable) {
            collected.append(contentsOf: bytes)
          }
        }
        return collected
      }
    } onCancel: {
      rawChannel.close(promise: nil)
    }

    let elapsed = startedAt.duration(to: clock.now)
    let micros = Self.durationMicros(elapsed)
    let (statusCode, body) = try Self.parseHTTPResponse(rawResponse)
    return StudioLoopbackStatus(
      endpoint: "http://127.0.0.1:\(port)\(path)",
      statusCode: statusCode,
      latencyMicros: max(1, micros),
      payloadSummary: body,
      isLiveProbe: true
    )
  }

  private static func acceptLoop(
    serverChannel: NIOAsyncChannel<NIOAsyncChannel<ByteBuffer, ByteBuffer>, Never>,
    jsonBody: String
  ) async {
    do {
      try await serverChannel.executeThenClose { inbound in
        await withDiscardingTaskGroup { group in
          do {
            for try await clientChannel in inbound {
              group.addTask {
                await Self.handleClient(clientChannel, jsonBody: jsonBody)
              }
            }
          } catch {
            // Shutdown closes the listening socket and ends the accept stream cleanly.
          }
        }
      }
    } catch {
      // Listener closed.
    }
  }

  private static func handleClient(
    _ clientChannel: NIOAsyncChannel<ByteBuffer, ByteBuffer>,
    jsonBody: String
  ) async {
    do {
      try await clientChannel.executeThenClose { inbound, outbound in
        var requestBytes: [UInt8] = []
        var sawTerminator = false
        var exceededLimit = false

        for try await var chunk in inbound {
          let readable = chunk.readableBytes
          if requestBytes.count + readable > Self.maxRequestBytes {
            exceededLimit = true
            break
          }
          if let bytes = chunk.readBytes(length: readable) {
            requestBytes.append(contentsOf: bytes)
          }
          if Self.containsHeaderTerminator(requestBytes) {
            sawTerminator = true
            break
          }
        }

        let response: String
        if exceededLimit && !sawTerminator {
          response =
            "HTTP/1.1 431 Request Header Fields Too Large\r\n"
            + "Connection: close\r\n"
            + "Content-Length: 0\r\n\r\n"
        } else if !sawTerminator {
          response =
            "HTTP/1.1 400 Bad Request\r\n"
            + "Connection: close\r\n"
            + "Content-Length: 0\r\n\r\n"
        } else {
          response = Self.buildHTTPResponse(requestBytes: requestBytes, jsonBody: jsonBody)
        }
        var outBuffer = clientChannel.channel.allocator.buffer(capacity: response.utf8.count)
        outBuffer.writeString(response)
        try await outbound.write(outBuffer)
      }
    } catch {
      // Client disconnected.
    }
  }

  private static func buildHTTPResponse(requestBytes: [UInt8], jsonBody: String) -> String {
    let requestText = String(decoding: requestBytes, as: UTF8.self)
    let firstLine = requestText.split(separator: "\n", maxSplits: 1).first ?? ""
    let isKnownRoute =
      firstLine.hasPrefix("GET /health ") || firstLine.hasPrefix("GET /status ")
      || firstLine.hasPrefix("GET / ")
    let statusLine = isKnownRoute ? "HTTP/1.1 200 OK" : "HTTP/1.1 404 Not Found"
    let body = isKnownRoute ? jsonBody : "{\"status\":\"not_found\"}"
    return "\(statusLine)\r\n"
      + "Content-Type: application/json\r\n"
      + "Content-Length: \(body.utf8.count)\r\n"
      + "Connection: close\r\n\r\n"
      + body
  }

  private static func parseHTTPResponse(_ bytes: [UInt8]) throws -> (Int, String) {
    guard let splitIndex = Self.headerTerminatorIndex(bytes) else {
      throw StudioLoopbackError.malformedHTTPResponse
    }
    let headerBlock = String(decoding: bytes[..<splitIndex], as: UTF8.self)
    let bodyStart = splitIndex + 4
    let body = String(decoding: bytes[bodyStart...], as: UTF8.self)
    let statusLine = headerBlock.split(separator: "\n", maxSplits: 1).first ?? ""
    let cleanStatus = statusLine.hasSuffix("\r") ? statusLine.dropLast() : statusLine
    let parts = cleanStatus.split(separator: " ")
    guard parts.count >= 2, let code = Int(parts[1]) else {
      throw StudioLoopbackError.malformedHTTPResponse
    }
    return (code, body)
  }

  private static func containsHeaderTerminator(_ bytes: [UInt8]) -> Bool {
    Self.headerTerminatorIndex(bytes) != nil
  }

  private static func headerTerminatorIndex(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 4 else { return nil }
    for idx in 0...(bytes.count - 4) {
      if bytes[idx] == 0x0D && bytes[idx + 1] == 0x0A
        && bytes[idx + 2] == 0x0D && bytes[idx + 3] == 0x0A
      {
        return idx
      }
    }
    return nil
  }

  private static func encodeHealthJSON(snapshot: StudioGitSnapshot) -> String {
    let branch = Self.escapeJSON(snapshot.branch)
    let repo = Self.escapeJSON(snapshot.repoName)
    return "{\"status\":\"ok\",\"repo\":\"\(repo)\","
      + "\"branch\":\"\(branch)\",\"changes\":\(snapshot.changes.count)}"
  }

  private static func escapeJSON(_ text: String) -> String {
    var escaped = ""
    escaped.reserveCapacity(text.count)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22: escaped += "\\\""
      case 0x5C: escaped += "\\\\"
      case 0x0A: escaped += "\\n"
      case 0x0D: escaped += "\\r"
      case 0x09: escaped += "\\t"
      default:
        if scalar.value >= 0x20 {
          escaped.unicodeScalars.append(scalar)
        }
      }
    }
    return escaped
  }

  private static func durationMicros(_ duration: Duration) -> Int {
    let components = duration.components
    let fromSeconds = components.seconds * 1_000_000
    let fromAttoseconds = components.attoseconds / 1_000_000_000_000
    return Int(max(0, fromSeconds + fromAttoseconds))
  }
}
