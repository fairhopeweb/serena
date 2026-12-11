import NIOCore
import SerenaCore
import Testing

@testable import SerenaInspector

private final class RequestGate: InspectorTarget {
  let started = AsyncStream<Void>.makeStream()
  let release = AsyncStream<Void>.makeStream()

  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    if method == "hold" {
      started.continuation.yield(())
      for await _ in release.stream { break }
      try Task.checkCancellation()
    }
    return .string(method)
  }

  func waitUntilStarted() async {
    for await _ in started.stream { break }
  }
}

@Suite("Inspector listener ownership and client lifecycle", .timeLimit(.minutes(1)))
struct InspectorOwnershipTests {
  @Test("Starting and stopping reject overlaps without changing the next attempt")
  func overlapWhileTransitioning() async throws {
    let lifecycle = InspectorServerLifecycle()
    let first = try lifecycle.start()
    #expect(throws: InspectorServerError.alreadyRunning) { try lifecycle.start() }
    #expect(lifecycle.lifecycleState == .starting(first))
    lifecycle.beginShutdown(attempt: first)
    #expect(lifecycle.lifecycleState == .stopping(first))
    #expect(throws: InspectorServerError.alreadyRunning) { try lifecycle.start() }
    lifecycle.finishShutdown(attempt: first, boundTransport: nil)

    let second = try lifecycle.start()
    #expect(second.rawValue == first.rawValue + 1)
    let waiter = Task { try await lifecycle.waitUntilListening() }
    defer { waiter.cancel() }
    let stale = try SocketAddress(ipAddress: "127.0.0.1", port: 8_001)
    let address = try SocketAddress(ipAddress: "127.0.0.1", port: 8_002)
    lifecycle.publishBindFailure(InspectorServerError.missingBoundAddress, attempt: first)
    #expect(!lifecycle.publishBoundAddress(stale, attempt: first))
    lifecycle.finishShutdown(attempt: first, boundTransport: nil)
    #expect(lifecycle.lifecycleState == .starting(second))
    #expect(lifecycle.boundAddress == nil)
    #expect(lifecycle.publishBoundAddress(address, attempt: second))
    #expect(try await waiter.value == address)
    lifecycle.beginShutdown(attempt: second)
    lifecycle.finishShutdown(attempt: first, boundTransport: nil)
    #expect(lifecycle.lifecycleState == .stopping(second))
    lifecycle.finishShutdown(attempt: second, boundTransport: nil)
    #expect(lifecycle.lifecycleState == .stopped)
  }

  @Test("Rejected run keeps a live TCP listener and existing client intact")
  func overlappingTCPRun() async throws {
    let server = InspectorServer(transport: .loopbackTCP(), target: RequestGate())
    let owner = Task { try await server.run() }
    defer { owner.cancel() }
    let address = try await server.waitUntilListening()
    let attempt = try #require(server.lifecycleState.activeAttempt)
    let port = try #require(address.port)
    let client = try await InspectorClient.connect(to: .loopbackTCP(port: port))
    #expect(try await client.call(method: "before") == .string("before"))
    await #expect(throws: InspectorServerError.alreadyRunning) { try await server.run() }
    #expect(server.lifecycleState == .listening(attempt))
    #expect(try await server.waitUntilListening() == address)
    #expect(try await client.call(method: "after") == .string("after"))
    await client.close()
    owner.cancel()
    _ = await owner.result
    #expect(server.lifecycleState == .stopped)
    #expect(server.boundAddress == nil)
  }

  #if !os(Windows)
    @Test("Stale completions after Unix restart cannot unlink the socket or evict live clients")
    func staleUnixCompletions() async throws {
      let path = "/tmp/serena-owner-\(UInt64.random(in: 1...UInt64.max)).sock"
      let transport = InspectorTransport.unixDomainSocket(path: path)
      let server = InspectorServer(transport: transport, target: RequestGate())
      let first = Task { try await server.run() }
      defer { first.cancel() }
      _ = try await server.waitUntilListening()
      let stale = try #require(server.lifecycleState.activeAttempt)
      first.cancel()
      _ = await first.result
      #expect(POSIXSocketSupport.inspectPath(path) == .missing)

      let second = Task { try await server.run() }
      defer { second.cancel() }
      let address = try await server.waitUntilListening()
      let active = try #require(server.lifecycleState.activeAttempt)
      #expect(active != stale)
      let client = try await InspectorClient.connect(to: transport)
      #expect(try await client.call(method: "before") == .string("before"))
      await #expect(throws: InspectorServerError.alreadyRunning) { try await server.run() }
      server.lifecycle.publishBindFailure(
        InspectorServerError.missingBoundAddress, attempt: stale, boundTransport: transport
      )
      #expect(!server.lifecycle.publishBoundAddress(address, attempt: stale))
      server.lifecycle.beginShutdown(attempt: stale)
      server.lifecycle.finishShutdown(attempt: stale, boundTransport: transport)
      #expect(server.lifecycleState == .listening(active))
      #expect(server.boundAddress == address)
      #expect(try await server.waitUntilListening() == address)
      #expect(POSIXSocketSupport.inspectPath(path) == .socket)
      #expect(try await client.call(method: "after") == .string("after"))
      let fresh = try await InspectorClient.connect(to: transport)
      #expect(try await fresh.call(method: "new") == .string("new"))
      await fresh.close()
      await client.close()
      second.cancel()
      _ = await second.result
      #expect(POSIXSocketSupport.inspectPath(path) == .missing)
    }
  #endif

  @Test("Cancelled in-flight reply is drained before reuse and invalid calls never reach the wire")
  func cancelledCallAndReuse() async throws {
    let gate = RequestGate()
    let server = InspectorServer(transport: .loopbackTCP(), target: gate)
    let owner = Task { try await server.run() }
    defer { owner.cancel() }
    let address = try await server.waitUntilListening()
    let client = try await InspectorClient.connect(to: .loopbackTCP(port: #require(address.port)))
    let held = Task { try await client.call(method: "hold") }
    await gate.waitUntilStarted()
    held.cancel()
    await #expect(throws: CancellationError.self) { try await held.value }
    gate.release.continuation.yield(())
    #expect(try await client.call(method: "next") == .string("next"))
    do {
      _ = try await client.call(method: "invalid", params: .object(["x": .double(.nan)]))
      Issue.record("Expected non-finite parameters to be rejected")
    } catch let error as JSONRPCError {
      #expect(error.code == JSONRPCError.invalidParams)
    }
    await client.close()
    owner.cancel()
    _ = await owner.result
  }

  @Test("Concurrent close resolves all queued and in-flight requests and rejects subsequent calls")
  func closeDuringCalls() async throws {
    let gate = RequestGate()
    let server = InspectorServer(transport: .loopbackTCP(), target: gate)
    let owner = Task { try await server.run() }
    defer { owner.cancel() }
    let address = try await server.waitUntilListening()
    let client = try await InspectorClient.connect(to: .loopbackTCP(port: #require(address.port)))
    let held = Task { try await client.call(method: "hold") }
    await gate.waitUntilStarted()
    let queued = (1...16).map { id in Task { try await client.call(method: "call-\(id)") } }
    async let close: Void = client.close()
    await client.close()
    await close
    for call in [held] + queued {
      await #expect(throws: InspectorClientError.connectionClosed) { try await call.value }
    }
    await #expect(throws: InspectorClientError.connectionClosed) {
      try await client.call(method: "closed")
    }
    gate.release.continuation.finish()
    owner.cancel()
    _ = await owner.result
  }
}
