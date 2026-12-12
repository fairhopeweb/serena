import SerenaCore
import SerenaInspector
import Synchronization
import Testing

@testable import SerenaCLIKit

private final class MCPTestGate: Sendable {
  private struct State: Sendable {
    var isOpen = false
    var nextID: UInt64 = 1
    var waiters: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    var cancelledIDs: Set<UInt64> = []
    var uncancellableWaiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  func wait() async throws {
    try Task.checkCancellation()
    let id: UInt64? = state.withLock { s in
      if s.isOpen { return nil }
      let next = s.nextID
      s.nextID &+= 1
      return next
    }
    guard let id else { return }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<Void, any Error>? = state.withLock { s in
          if s.isOpen { return .success(()) }
          if s.cancelledIDs.remove(id) != nil { return .failure(CancellationError()) }
          s.waiters[id] = continuation
          return nil
        }
        if let immediate {
          continuation.resume(with: immediate)
        }
      }
    } onCancel: {
      let waiter: CheckedContinuation<Void, any Error>? = state.withLock { s in
        if let existing = s.waiters.removeValue(forKey: id) { return existing }
        if !s.isOpen { s.cancelledIDs.insert(id) }
        return nil
      }
      waiter?.resume(throwing: CancellationError())
    }
  }

  func waitIgnoringCancellation() async {
    let shouldWait: Bool = state.withLock { !$0.isOpen }
    guard shouldWait else { return }
    await withCheckedContinuation { continuation in
      let immediate: Bool = state.withLock { s in
        if s.isOpen { return true }
        s.uncancellableWaiters.append(continuation)
        return false
      }
      if immediate {
        continuation.resume()
      }
    }
  }

  func open() {
    let pending = state.withLock {
      s -> (
        cancellable: [CheckedContinuation<Void, any Error>],
        uncancellable: [CheckedContinuation<Void, Never>]
      ) in
      s.isOpen = true
      let cancellable = Array(s.waiters.values)
      let uncancellable = s.uncancellableWaiters
      s.waiters.removeAll()
      s.cancelledIDs.removeAll()
      s.uncancellableWaiters.removeAll()
      return (cancellable, uncancellable)
    }
    for waiter in pending.cancellable {
      waiter.resume()
    }
    for waiter in pending.uncancellable {
      waiter.resume()
    }
  }
}

private enum SimulatedConnectError: Error, Sendable, Equatable {
  case backendUnavailable
}

private final class EchoGenerationTarget: InspectorTarget {
  let generation: Int64

  init(generation: Int64) {
    self.generation = generation
  }

  func handle(method: String, params: JSONValue?) async throws -> JSONValue {
    .object(["generation": .int(generation), "method": .string(method)])
  }
}

private func uniqueMCPSocketPath(prefix: String) -> String {
  PackageFileSystem.joinPath(
    POSIXFileIO.temporaryDirectory,
    "\(prefix)-\(CoreAtomicFileIO.currentProcessID())-\(UInt32.random(in: 100_000...999_999)).sock"
  )
}

@Suite("ReconnectingMCPInspectorTransport Concurrency & Single-Flight Reconnect")
struct MCPTransportConcurrencyTests {
  @Test("Concurrent callers share exactly one in-flight connect attempt")
  func concurrentCallersDeduplicateConnect() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-dedup")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 7)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    let connectStarted = MCPTestGate()
    let releaseConnect = MCPTestGate()
    let connectAttempts = Mutex(0)

    let transport = ReconnectingMCPInspectorTransport {
      connectAttempts.withLock { $0 += 1 }
      connectStarted.open()
      try await releaseConnect.wait()
      return try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }

    let callerCount = 16
    let responses = try await Self.runConcurrentWave(
      transport: transport,
      count: callerCount,
      started: connectStarted,
      release: releaseConnect
    )

    #expect(responses.count == callerCount)
    #expect(responses.allSatisfy { $0 == 7 })
    #expect(connectAttempts.withLock { $0 } == 1)

    await transport.close()
    serverTask.cancel()
    _ = try? await serverTask.value
  }

  @Test("Failed shared connect clears in-flight state and allows clean concurrent retry")
  func retrySucceedsCleanlyAfterFailedConnect() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-retry")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 11)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    let firstStarted = MCPTestGate()
    let releaseFirst = MCPTestGate()
    let secondStarted = MCPTestGate()
    let releaseSecond = MCPTestGate()
    let connectAttempts = Mutex(0)

    let transport = ReconnectingMCPInspectorTransport {
      let attempt: Int = connectAttempts.withLock { count in
        count += 1
        return count
      }
      if attempt == 1 {
        firstStarted.open()
        try await releaseFirst.wait()
        throw SimulatedConnectError.backendUnavailable
      }
      secondStarted.open()
      try await releaseSecond.wait()
      return try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }

    let waveSize = 8
    let failureCount = await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<waveSize {
        group.addTask {
          do {
            _ = try await transport.call(method: "perf.metrics", params: nil)
            return false
          } catch let error as SimulatedConnectError {
            return error == .backendUnavailable
          } catch {
            return false
          }
        }
      }
      _ = try? await firstStarted.wait()
      while await transport.inFlightConnectWaiterCount < waveSize {
        await Task.yield()
      }
      releaseFirst.open()
      var count = 0
      for await matched in group where matched { count += 1 }
      return count
    }
    #expect(failureCount == waveSize)
    #expect(connectAttempts.withLock { $0 } == 1)

    let recovered = try await Self.runConcurrentWave(
      transport: transport,
      count: waveSize,
      started: secondStarted,
      release: releaseSecond
    )
    #expect(recovered.count == waveSize)
    #expect(recovered.allSatisfy { $0 == 11 })
    #expect(connectAttempts.withLock { $0 } == 2)

    await transport.close()
    serverTask.cancel()
    _ = try? await serverTask.value
  }

  @Test("Cancelling one caller during shared connect returns promptly without breaking peers")
  func cancellingOneConnectWaiterPreservesPeerCaller() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-cancel-peer")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 19)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    let connectStarted = MCPTestGate()
    let releaseConnect = MCPTestGate()
    let connectAttempts = Mutex(0)
    let connectWasCancelled = Mutex(false)

    let transport = ReconnectingMCPInspectorTransport {
      connectAttempts.withLock { $0 += 1 }
      connectStarted.open()
      do {
        try await releaseConnect.wait()
      } catch is CancellationError {
        connectWasCancelled.withLock { $0 = true }
        throw CancellationError()
      }
      return try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }

    let caller1 = Task { try await transport.call(method: "perf.metrics", params: nil) }
    try await connectStarted.wait()
    let caller2 = Task { try await transport.call(method: "perf.metrics", params: nil) }
    while await transport.inFlightConnectWaiterCount < 2 {
      await Task.yield()
    }

    caller1.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await caller1.value
    }
    #expect(connectWasCancelled.withLock { $0 } == false)
    #expect(await transport.inFlightConnectWaiterCount == 1)

    releaseConnect.open()
    let response2 = try await caller2.value
    #expect(response2["generation"]?.intValue == 19)
    #expect(connectAttempts.withLock { $0 } == 1)

    await transport.close()
    serverTask.cancel()
    _ = try? await serverTask.value
  }

  @Test("Cancelling the last connect waiter cancels the in-flight connect and recovers cleanly")
  func cancellingLastConnectWaiterCancelsAttemptAndRecovers() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-cancel-last")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 23)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    let firstStarted = MCPTestGate()
    let firstCancelled = MCPTestGate()
    let releaseFirst = MCPTestGate()
    let connectAttempts = Mutex(0)

    let transport = ReconnectingMCPInspectorTransport {
      let attempt: Int = connectAttempts.withLock { count in
        count += 1
        return count
      }
      if attempt == 1 {
        firstStarted.open()
        do {
          try await releaseFirst.wait()
        } catch is CancellationError {
          firstCancelled.open()
          throw CancellationError()
        }
      }
      return try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }

    let caller = Task { try await transport.call(method: "perf.metrics", params: nil) }
    try await firstStarted.wait()
    while await transport.inFlightConnectWaiterCount < 1 {
      await Task.yield()
    }

    caller.cancel()
    await #expect(throws: CancellationError.self) {
      _ = try await caller.value
    }
    try await firstCancelled.wait()

    let recovered = try await transport.call(method: "perf.metrics", params: nil)
    #expect(recovered["generation"]?.intValue == 23)
    #expect(connectAttempts.withLock { $0 } == 2)

    await transport.close()
    serverTask.cancel()
    _ = try? await serverTask.value
  }

  @Test("close() during an in-flight connect fails waiters immediately and closes late clients")
  func closeDuringInFlightConnectClosesLateClient() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-close-inflight")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 31)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    let lateClient = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    let probe = try await lateClient.call(method: "perf.metrics", params: nil)
    #expect(probe["generation"]?.intValue == 31)

    let connectStarted = MCPTestGate()
    let releaseLateConnect = MCPTestGate()

    let transport = ReconnectingMCPInspectorTransport {
      connectStarted.open()
      await releaseLateConnect.waitIgnoringCancellation()
      return lateClient
    }

    let caller = Task { try await transport.call(method: "perf.metrics", params: nil) }
    try await connectStarted.wait()
    while await transport.inFlightConnectWaiterCount < 1 {
      await Task.yield()
    }

    await transport.close()
    await #expect(throws: InspectorClientError.connectionClosed) {
      _ = try await caller.value
    }

    // Release the live client late and verify finishConnect closes it rather than leaking it.
    releaseLateConnect.open()
    let deadline = ContinuousClock.now + .seconds(5)
    var sawClosed = false
    while ContinuousClock.now < deadline {
      do {
        _ = try await lateClient.call(method: "perf.metrics", params: nil)
        try await Task.sleep(for: .milliseconds(5))
      } catch let error as InspectorClientError where error == .connectionClosed {
        sawClosed = true
        break
      }
    }
    #expect(sawClosed)
    await lateClient.close()

    serverTask.cancel()
    _ = try? await serverTask.value
  }

  @Test("Immediately failing connect propagates real connect error instead of CancellationError")
  func immediateConnectFailurePropagatesRealError() async throws {
    let socketPath = uniqueMCPSocketPath(prefix: "serena-mcp-imm-fail")
    defer { POSIXFileIO.removeIfExists(at: socketPath) }

    let shouldFail = Mutex(true)
    let transport = ReconnectingMCPInspectorTransport {
      if shouldFail.withLock({ $0 }) {
        throw SimulatedConnectError.backendUnavailable
      }
      return try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }

    // Hammer concurrent waves against a synchronously failing connector so connect completion
    // races directly with waiter registration; no caller may ever receive CancellationError.
    let rounds = 25
    let callersPerRound = 16
    for _ in 0..<rounds {
      let matched = await withTaskGroup(of: Bool.self) { group in
        for _ in 0..<callersPerRound {
          group.addTask {
            do {
              _ = try await transport.call(method: "perf.metrics", params: nil)
              return false
            } catch let error as SimulatedConnectError {
              return error == .backendUnavailable
            } catch {
              return false
            }
          }
        }
        var count = 0
        for await ok in group where ok { count += 1 }
        return count
      }
      #expect(matched == callersPerRound)
    }

    // Verify clean recovery once the backend becomes available.
    let server = InspectorServer(
      transport: .unixDomainSocket(path: socketPath),
      target: EchoGenerationTarget(generation: 42)
    )
    let serverTask = Task { try await server.run() }
    defer { serverTask.cancel() }
    _ = try await server.waitUntilListening()

    shouldFail.withLock { $0 = false }
    let recovered = try await transport.call(method: "perf.metrics", params: nil)
    #expect(recovered["generation"]?.intValue == 42)

    await transport.close()
    serverTask.cancel()
    _ = try? await serverTask.value
  }
}

extension MCPTransportConcurrencyTests {
  private static func runConcurrentWave(
    transport: ReconnectingMCPInspectorTransport,
    count: Int,
    started: MCPTestGate,
    release: MCPTestGate
  ) async throws -> [Int64] {
    try await withThrowingTaskGroup(of: Int64.self) { group in
      for _ in 0..<count {
        group.addTask {
          let result = try await transport.call(method: "perf.metrics", params: nil)
          return result["generation"]?.intValue ?? -1
        }
      }
      try await started.wait()
      while await transport.inFlightConnectWaiterCount < count {
        await Task.yield()
      }
      release.open()

      var values: [Int64] = []
      for try await value in group {
        values.append(value)
      }
      return values
    }
  }
}
