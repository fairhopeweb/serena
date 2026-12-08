import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import ServiceLifecycle
import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Health probe snapshot produced by `StudioLoopbackService` over `NIOHTTP1` + `NIOPosix`.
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

/// `NIOHTTP1` + `NIOPosix` HTTP/1.1 loopback health/status server (`127.0.0.1:0`) conforming to
/// `ServiceLifecycle.Service` with structured cancellation and graceful shutdown.
final class StudioLoopbackService: Service, Sendable {
  private static let maxResponseBytes = 65_536

  private typealias HTTPServerChannel = NIOAsyncChannel<
    HTTPServerRequestPart, HTTPServerResponsePart
  >
  private typealias HTTPClientChannel = NIOAsyncChannel<
    HTTPClientResponsePart, HTTPClientRequestPart
  >

  private struct HealthPayload: Codable, Sendable {
    let status: String
    let repo: String
    let branch: String
    let changes: Int
  }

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

    let serverChannel: NIOAsyncChannel<HTTPServerChannel, Never>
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

  /// Connects to `127.0.0.1:port` over `NIOHTTP1`, sends HTTP/1.1 `GET`, and enforces `timeout`.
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

  private func bindServerChannel() async throws -> NIOAsyncChannel<HTTPServerChannel, Never> {
    let bootstrap = ServerBootstrap(group: eventLoopGroup)
      .serverChannelOption(.backlog, value: 32)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)

    return try await bootstrap.bind(host: "127.0.0.1", port: 0) { childChannel in
      childChannel.eventLoop.makeCompletedFuture {
        try childChannel.pipeline.syncOperations.configureHTTPServerPipeline(
          withErrorHandling: true
        )
        return try HTTPServerChannel(wrappingChannelSynchronously: childChannel)
      }
    }
  }

  private func serveUntilShutdown(
    serverChannel: NIOAsyncChannel<HTTPServerChannel, Never>,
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

    let bootstrap = ClientBootstrap(group: eventLoopGroup)
      .connectTimeout(.seconds(3))
      .channelOption(.tcpOption(.tcp_nodelay), value: 1)

    let asyncChannel = try await bootstrap.connect(host: "127.0.0.1", port: port) { channel in
      channel.eventLoop.makeCompletedFuture {
        try channel.pipeline.syncOperations.addHTTPClientHandlers()
        return try HTTPClientChannel(wrappingChannelSynchronously: channel)
      }
    }

    if Task.isCancelled {
      asyncChannel.channel.close(promise: nil)
      throw CancellationError()
    }

    let rawChannel = asyncChannel.channel
    let (statusCode, body): (Int, String) = try await withTaskCancellationHandler {
      try await asyncChannel.executeThenClose { inbound, outbound in
        var headers = HTTPHeaders()
        headers.add(name: "Host", value: "127.0.0.1:\(port)")
        headers.add(name: "User-Agent", value: "serena-studio/8.0")
        headers.add(name: "Connection", value: "close")
        let requestHead = HTTPRequestHead(
          version: .http1_1,
          method: .GET,
          uri: path,
          headers: headers
        )
        try await outbound.write(.head(requestHead))
        try await outbound.write(.end(nil))

        var statusCode: Int?
        var bodyBytes: [UInt8] = []
        readLoop: for try await part in inbound {
          switch part {
          case .head(let head):
            statusCode = Int(head.status.code)
          case .body(var chunk):
            let readable = chunk.readableBytes
            if bodyBytes.count + readable > Self.maxResponseBytes {
              throw StudioLoopbackError.responseTooLarge
            }
            if let bytes = chunk.readBytes(length: readable) {
              bodyBytes.append(contentsOf: bytes)
            }
          case .end:
            break readLoop
          }
        }
        guard let resolvedStatus = statusCode else {
          throw StudioLoopbackError.malformedHTTPResponse
        }
        return (resolvedStatus, String(decoding: bodyBytes, as: UTF8.self))
      }
    } onCancel: {
      rawChannel.close(promise: nil)
    }

    let micros = Self.durationMicros(startedAt.duration(to: clock.now))
    return StudioLoopbackStatus(
      endpoint: "http://127.0.0.1:\(port)\(path)",
      statusCode: statusCode,
      latencyMicros: max(1, micros),
      payloadSummary: body,
      isLiveProbe: true
    )
  }

  private static func handleClient(
    _ clientChannel: HTTPServerChannel,
    jsonBody: String
  ) async {
    let rawChannel = clientChannel.channel
    do {
      try await withTaskCancellationHandler {
        try await clientChannel.executeThenClose { inbound, outbound in
          var requestHead: HTTPRequestHead?
          for try await part in inbound {
            switch part {
            case .head(let head):
              requestHead = head
            case .body:
              break
            case .end:
              guard let head = requestHead else {
                return
              }
              let isKnownRoute =
                head.method == .GET
                && (head.uri == "/health" || head.uri == "/status" || head.uri == "/")
              let status: HTTPResponseStatus = isKnownRoute ? .ok : .notFound
              let payload = isKnownRoute ? jsonBody : "{\"status\":\"not_found\"}"
              var headers = HTTPHeaders()
              headers.add(name: "Content-Type", value: "application/json")
              headers.add(name: "Content-Length", value: "\(payload.utf8.count)")
              headers.add(name: "Connection", value: "close")
              let responseHead = HTTPResponseHead(
                version: .http1_1,
                status: status,
                headers: headers
              )
              var outBuffer = rawChannel.allocator.buffer(capacity: payload.utf8.count)
              outBuffer.writeString(payload)
              try await outbound.write(.head(responseHead))
              try await outbound.write(.body(.byteBuffer(outBuffer)))
              try await outbound.write(.end(nil))
              return
            }
          }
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

  private static func encodeHealthJSON(snapshot: StudioGitSnapshot) -> String {
    let payload = HealthPayload(
      status: "ok",
      repo: snapshot.repoName,
      branch: snapshot.branch,
      changes: snapshot.changes.count
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(payload) else {
      return "{\"status\":\"ok\"}"
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func durationMicros(_ duration: Duration) -> Int {
    let components = duration.components
    let fromSeconds = components.seconds * 1_000_000
    let fromAttoseconds = components.attoseconds / 1_000_000_000_000
    return Int(max(0, fromSeconds + fromAttoseconds))
  }
}
