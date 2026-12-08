import Logging
import NIOCore
import NIOPosix
import ServiceLifecycle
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
  case stoppedBeforeBind
  case invalidPath
  case timedOut
  case malformedHTTPResponse
  case responseTooLarge
}

/// Pure `NIOCore` + `NIOPosix` HTTP/1.1 loopback health/status server (`127.0.0.1:0`) conforming to
/// `ServiceLifecycle.Service` with structured cancellation and graceful shutdown.
final class StudioLoopbackService: Service, Sendable {
  private static let maxRequestBytes = 8_192
  private static let maxResponseBytes = 65_536

  private struct BindState: Sendable {
    var port: Int?
    var failure: (any Error)?
    var nextWaiterID: UInt64 = 1
    var waiters: [UInt64: CheckedContinuation<Int, any Error>] = [:]
    var cancelledWaiters: Set<UInt64> = []
  }

  private let jsonBody: String
  private let eventLoopGroup: any EventLoopGroup
  private let bindState = Mutex(BindState())

  init(
    snapshot: StudioGitSnapshot,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton
  ) {
    self.jsonBody = Self.encodeHealthJSON(snapshot: snapshot)
    self.eventLoopGroup = eventLoopGroup
  }

  var boundPort: Int? { bindState.withLock { $0.port } }

  var endpointURL: String? { boundPort.map { "http://127.0.0.1:\($0)/health" } }

  /// Suspends until the loopback listener has bound an ephemeral TCP port.
  func waitUntilBound() async throws -> Int {
    try Task.checkCancellation()
    let waiterID: UInt64 = bindState.withLock { state in
      let id = state.nextWaiterID
      state.nextWaiterID &+= 1
      return id
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<Int, any Error>? = bindState.withLock { state in
          if let port = state.port { return .success(port) }
          if let failure = state.failure { return .failure(failure) }
          if state.cancelledWaiters.remove(waiterID) != nil || Task.isCancelled {
            return .failure(CancellationError())
          }
          state.waiters[waiterID] = continuation
          return nil
        }
        if let immediate { continuation.resume(with: immediate) }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Int, any Error>? = bindState.withLock { state in
        if let existing = state.waiters.removeValue(forKey: waiterID) { return existing }
        state.cancelledWaiters.insert(waiterID)
        return nil
      }
      waiter?.resume(throwing: CancellationError())
    }
  }

  /// Binds `127.0.0.1:0` and serves HTTP/1.1 health requests until graceful shutdown.
  func run() async throws {
    bindState.withLock { state in
      state.port = nil
      state.failure = nil
    }
    if Task.isCancelled {
      finishBind(port: nil, failure: StudioLoopbackError.stoppedBeforeBind)
      throw CancellationError()
    }
    if Task.isShuttingDownGracefully {
      finishBind(port: nil, failure: nil, waiterError: StudioLoopbackError.stoppedBeforeBind)
      return
    }

    let serverChannel: NIOAsyncChannel<NIOAsyncChannel<ByteBuffer, ByteBuffer>, Never>
    do {
      serverChannel = try await bindServerChannel()
    } catch {
      Logger.current.warning(
        "Studio loopback failed to bind",
        error: error,
        metadata: ["serena.component": "studio.loopback"]
      )
      finishBind(port: nil, failure: error)
      throw error
    }

    if Task.isCancelled {
      try? await serverChannel.channel.close().get()
      finishBind(port: nil, failure: StudioLoopbackError.stoppedBeforeBind)
      throw CancellationError()
    }
    if Task.isShuttingDownGracefully {
      try? await serverChannel.channel.close().get()
      finishBind(port: nil, failure: nil, waiterError: StudioLoopbackError.stoppedBeforeBind)
      return
    }

    guard let port = serverChannel.channel.localAddress?.port, port > 0 else {
      try? await serverChannel.channel.close().get()
      let error = StudioLoopbackError.missingBoundPort
      Logger.current.warning(
        "Studio loopback missing bound port",
        error: error,
        metadata: ["serena.component": "studio.loopback"]
      )
      finishBind(port: nil, failure: error)
      throw error
    }

    finishBind(port: port, failure: nil)
    defer {
      finishBind(port: nil, failure: nil, waiterError: StudioLoopbackError.stoppedBeforeBind)
    }

    Logger.current.debug(
      "Studio loopback listening",
      metadata: ["serena.component": "studio.loopback", "port": "\(port)"]
    )
    try await serveUntilShutdown(serverChannel: serverChannel, port: port)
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
        try await Self.performProbe(port: port, path: path, eventLoopGroup: eventLoopGroup)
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

  /// Runs an ephemeral loopback server inside a `ServiceGroup`, probes `/health` over TCP, and
  /// triggers graceful shutdown cleanly.
  static func runSelfProbe(
    snapshot: StudioGitSnapshot,
    eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton
  ) async -> StudioLoopbackStatus {
    let service = StudioLoopbackService(snapshot: snapshot, eventLoopGroup: eventLoopGroup)
    let serviceGroup = ServiceGroup(services: [service])

    do {
      return try await withThrowingTaskGroup(of: StudioLoopbackStatus?.self) { tasks in
        tasks.addTask {
          try await serviceGroup.run()
          return nil
        }
        tasks.addTask {
          do {
            let port = try await service.waitUntilBound()
            let status = try await Self.probe(
              port: port,
              timeout: .seconds(3),
              eventLoopGroup: eventLoopGroup
            )
            await serviceGroup.triggerGracefulShutdown()
            return status
          } catch {
            await serviceGroup.triggerGracefulShutdown()
            throw error
          }
        }

        var probeStatus: StudioLoopbackStatus?
        while let result = try await tasks.next() {
          if let status = result { probeStatus = status }
        }
        return probeStatus ?? .deterministicFixture()
      }
    } catch is CancellationError {
      Logger.current.debug(
        "Studio loopback self-probe cancelled; using deterministic fixture",
        metadata: ["serena.component": "studio.loopback"]
      )
      return .deterministicFixture()
    } catch {
      Logger.current.warning(
        "Studio loopback self-probe failed; using deterministic fixture",
        error: error,
        metadata: [
          "serena.component": "studio.loopback",
          "repo": "\(snapshot.repoName)",
          "branch": "\(snapshot.branch)",
        ]
      )
      return .deterministicFixture()
    }
  }
}

extension StudioLoopbackService {
  private func finishBind(
    port: Int?,
    failure: (any Error)?,
    waiterError: (any Error)? = nil
  ) {
    let waiters: [CheckedContinuation<Int, any Error>] = bindState.withLock { state in
      state.port = port
      state.failure = failure
      let pending = Array(state.waiters.values)
      state.waiters.removeAll(keepingCapacity: false)
      state.cancelledWaiters.removeAll(keepingCapacity: false)
      return pending
    }
    let result: Result<Int, any Error>
    if let port {
      result = .success(port)
    } else {
      result = .failure(waiterError ?? failure ?? StudioLoopbackError.stoppedBeforeBind)
    }
    for waiter in waiters {
      waiter.resume(with: result)
    }
  }

  private func bindServerChannel() async throws -> NIOAsyncChannel<
    NIOAsyncChannel<ByteBuffer, ByteBuffer>, Never
  > {
    typealias RawChild = NIOAsyncChannel<ByteBuffer, ByteBuffer>

    let bootstrap = ServerBootstrap(group: eventLoopGroup)
      .serverChannelOption(.backlog, value: 32)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)

    return try await bootstrap.bind(host: "127.0.0.1", port: 0) { childChannel in
      childChannel.eventLoop.makeCompletedFuture {
        try RawChild(wrappingChannelSynchronously: childChannel)
      }
    }
  }

  private func serveUntilShutdown(
    serverChannel: NIOAsyncChannel<NIOAsyncChannel<ByteBuffer, ByteBuffer>, Never>,
    port: Int
  ) async throws {
    let listeningChannel = serverChannel.channel
    let body = jsonBody
    try await cancelWhenGracefulShutdown {
      try await withTaskCancellationHandler {
        try await serverChannel.executeThenClose { inbound in
          await withDiscardingTaskGroup { group in
            do {
              for try await clientChannel in inbound {
                let added = group.addTaskUnlessCancelled {
                  await Self.handleClient(clientChannel, jsonBody: body)
                }
                if !added {
                  clientChannel.channel.close(promise: nil)
                  break
                }
              }
            } catch is CancellationError {
              Logger.current.debug(
                "Studio loopback accept loop cancelled",
                metadata: ["serena.component": "studio.loopback", "port": "\(port)"]
              )
            } catch {
              Logger.current.debug(
                "Studio loopback accept loop exited",
                error: error,
                metadata: ["serena.component": "studio.loopback", "port": "\(port)"]
              )
            }
          }
        }
      } onCancel: {
        listeningChannel.close(promise: nil)
      }
    }
  }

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

    let asyncChannel = try await bootstrap.connect(host: "127.0.0.1", port: port) { channel in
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

    let micros = Self.durationMicros(startedAt.duration(to: clock.now))
    let (statusCode, body) = try Self.parseHTTPResponse(rawResponse)
    return StudioLoopbackStatus(
      endpoint: "http://127.0.0.1:\(port)\(path)",
      statusCode: statusCode,
      latencyMicros: max(1, micros),
      payloadSummary: body,
      isLiveProbe: true
    )
  }

  private static func handleClient(
    _ clientChannel: NIOAsyncChannel<ByteBuffer, ByteBuffer>,
    jsonBody: String
  ) async {
    let rawChannel = clientChannel.channel
    do {
      try await withTaskCancellationHandler {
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
            if Self.headerTerminatorIndex(requestBytes) != nil {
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
          var outBuffer = rawChannel.allocator.buffer(capacity: response.utf8.count)
          outBuffer.writeString(response)
          try await outbound.write(outBuffer)
        }
      } onCancel: {
        rawChannel.close(promise: nil)
      }
    } catch is CancellationError {
      Logger.current.debug(
        "Studio loopback client cancelled",
        metadata: ["serena.component": "studio.loopback"]
      )
    } catch {
      Logger.current.debug(
        "Studio loopback client disconnected",
        error: error,
        metadata: ["serena.component": "studio.loopback"]
      )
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
    let body = String(decoding: bytes[(splitIndex + 4)...], as: UTF8.self)
    let statusLine = headerBlock.split(separator: "\n", maxSplits: 1).first ?? ""
    let cleanStatus = statusLine.hasSuffix("\r") ? statusLine.dropLast() : statusLine
    let parts = cleanStatus.split(separator: " ")
    guard parts.count >= 2, let code = Int(parts[1]) else {
      throw StudioLoopbackError.malformedHTTPResponse
    }
    return (code, body)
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
        if scalar.value >= 0x20 { escaped.unicodeScalars.append(scalar) }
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
