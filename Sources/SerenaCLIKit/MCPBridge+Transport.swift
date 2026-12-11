public import SerenaInspector

/// Abstract inspector RPC transport used by `MCPServerBridge` for UDS/TCP connections and tests.
public protocol MCPInspectorTransport: Sendable {
  func call(method: String, params: JSONValue?) async throws -> JSONValue
  func close() async
}

extension MCPInspectorTransport {
  public func close() async {}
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

  public func close() async {
    await client.close()
  }
}

/// Lazily connecting, auto-reconnecting inspector transport for `serena mcp` supporting Unix Domain
/// Sockets, loopback TCP, dynamic `.serena/dev-session.json` re-resolution, and bounded exponential
/// retry backoff across `serena dev` cold restarts.
///
/// Preserves healthy connections across task cancellations, deduplicates concurrent reconnects,
/// and rejects new calls once closed.
public actor ReconnectingMCPInspectorTransport: MCPInspectorTransport {
  public static let defaultMaxReconnectAttempts: Int = 6
  public static let defaultInitialBackoff: Duration = .milliseconds(50)
  public static let defaultMaxBackoff: Duration = .milliseconds(800)

  internal typealias Connector = @Sendable () async throws -> InspectorClient
  private typealias ConnectWaiter = CheckedContinuation<InspectorClient, any Error>

  private struct ConnectAttempt {
    var task: Task<Void, Never>?
    var activeWaiterIDs: Set<UInt64>
    var continuations: [UInt64: ConnectWaiter] = [:]
    var completedResult: Result<InspectorClient, any Error>?
  }

  private let connector: Connector
  private let maxReconnectAttempts: Int
  private let initialBackoff: Duration
  private let maxBackoff: Duration
  private var activeClient: InspectorClient?
  private var activeConnectGeneration: UInt64?
  private var connectAttempts: [UInt64: ConnectAttempt] = [:]
  private var nextConnectGeneration: UInt64 = 1
  private var nextConnectWaiterID: UInt64 = 1
  private var isClosed = false

  public init(
    socketPath: String,
    maxReconnectAttempts: Int = defaultMaxReconnectAttempts,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    self.init(
      transport: .unixDomainSocket(path: socketPath),
      maxReconnectAttempts: maxReconnectAttempts,
      initialBackoff: initialBackoff,
      maxBackoff: maxBackoff
    )
  }

  public init(
    transport: InspectorTransport,
    maxReconnectAttempts: Int = defaultMaxReconnectAttempts,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    self.init(
      endpointResolver: { transport },
      maxReconnectAttempts: maxReconnectAttempts,
      initialBackoff: initialBackoff,
      maxBackoff: maxBackoff
    )
  }

  public init(
    options: MCPOptions,
    maxReconnectAttempts: Int = defaultMaxReconnectAttempts,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    self.init(
      endpointResolver: { try MCPDiscovery.resolveLiveTransport(for: options) },
      maxReconnectAttempts: maxReconnectAttempts,
      initialBackoff: initialBackoff,
      maxBackoff: maxBackoff
    )
  }

  public init(
    endpointResolver: @escaping @Sendable () throws -> InspectorTransport,
    maxReconnectAttempts: Int = defaultMaxReconnectAttempts,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    let clampedAttempts = max(maxReconnectAttempts, 1)
    let safeInitial = max(initialBackoff, .zero)
    let safeMax = max(maxBackoff, safeInitial)
    self.maxReconnectAttempts = clampedAttempts
    self.initialBackoff = safeInitial
    self.maxBackoff = safeMax
    self.connector = {
      let endpoint = try endpointResolver()
      return try await InspectorClient.connect(to: endpoint)
    }
  }

  internal init(
    connector: @escaping Connector,
    maxReconnectAttempts: Int = 1,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    let safeInitial = max(initialBackoff, .zero)
    self.connector = connector
    self.maxReconnectAttempts = max(maxReconnectAttempts, 1)
    self.initialBackoff = safeInitial
    self.maxBackoff = max(maxBackoff, safeInitial)
  }

  internal var inFlightConnectWaiterCount: Int {
    guard let generation = activeConnectGeneration,
      let attempt = connectAttempts[generation]
    else {
      return 0
    }
    return attempt.continuations.count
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

    var lastError: (any Error)?
    var delay = initialBackoff
    for attempt in 0..<maxReconnectAttempts {
      try Task.checkCancellation()
      guard !isClosed else {
        throw InspectorClientError.connectionClosed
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
        lastError = error
        guard !isClosed, attempt + 1 < maxReconnectAttempts else {
          throw error
        }
        if delay > .zero {
          try await Task.sleep(for: delay)
          delay = min(delay * 2, maxBackoff)
        }
      }
    }
    throw lastError ?? InspectorClientError.connectionClosed
  }

  public func close() async {
    isClosed = true
    activeConnectGeneration = nil
    let attempts = Array(connectAttempts.values)
    connectAttempts.removeAll()
    for attempt in attempts {
      attempt.task?.cancel()
      for waiter in attempt.continuations.values {
        waiter.resume(throwing: InspectorClientError.connectionClosed)
      }
    }

    guard let client = activeClient else { return }
    activeClient = nil
    await client.close()
  }
}

extension ReconnectingMCPInspectorTransport {
  private func acquireConnectedClient() async throws -> InspectorClient {
    try Task.checkCancellation()
    guard !isClosed else {
      throw InspectorClientError.connectionClosed
    }
    if let existing = activeClient {
      return existing
    }

    let waiterID = nextConnectWaiterID
    nextConnectWaiterID &+= 1

    let generation: UInt64
    if let currentGeneration = activeConnectGeneration,
      var attempt = connectAttempts[currentGeneration]
    {
      generation = currentGeneration
      attempt.activeWaiterIDs.insert(waiterID)
      connectAttempts[currentGeneration] = attempt
    } else {
      generation = nextConnectGeneration
      nextConnectGeneration &+= 1
      activeConnectGeneration = generation
      connectAttempts[generation] = ConnectAttempt(activeWaiterIDs: [waiterID])
    }

    let attempts = maxReconnectAttempts
    let initial = initialBackoff
    let cap = maxBackoff
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard var attempt = connectAttempts[generation],
          attempt.activeWaiterIDs.contains(waiterID)
        else {
          continuation.resume(
            throwing: isClosed ? InspectorClientError.connectionClosed : CancellationError()
          )
          return
        }
        if let completed = attempt.completedResult {
          attempt.activeWaiterIDs.remove(waiterID)
          if attempt.activeWaiterIDs.isEmpty {
            connectAttempts.removeValue(forKey: generation)
          } else {
            connectAttempts[generation] = attempt
          }
          continuation.resume(with: completed)
          return
        }
        attempt.continuations[waiterID] = continuation
        if attempt.task == nil {
          attempt.task = Self.makeConnectTask(
            transport: self,
            generation: generation,
            connector: connector,
            maxReconnectAttempts: attempts,
            initialBackoff: initial,
            maxBackoff: cap
          )
        }
        connectAttempts[generation] = attempt
      }
    } onCancel: {
      Task {
        await self.cancelConnectWaiter(id: waiterID, generation: generation)
      }
    }
  }

  private func cancelConnectWaiter(id: UInt64, generation: UInt64) {
    guard var attempt = connectAttempts[generation] else {
      return
    }
    let removedActive = attempt.activeWaiterIDs.remove(id) != nil
    let continuation = attempt.continuations.removeValue(forKey: id)
    guard removedActive || continuation != nil else {
      return
    }
    continuation?.resume(throwing: CancellationError())
    if attempt.activeWaiterIDs.isEmpty {
      if activeConnectGeneration == generation {
        activeConnectGeneration = nil
      }
      let taskToCancel = attempt.completedResult == nil ? attempt.task : nil
      connectAttempts.removeValue(forKey: generation)
      taskToCancel?.cancel()
    } else {
      connectAttempts[generation] = attempt
    }
  }

  private func finishConnect(
    generation: UInt64,
    result: Result<InspectorClient, any Error>
  ) async {
    guard var attempt = connectAttempts[generation] else {
      if case .success(let staleClient) = result {
        await staleClient.close()
      }
      return
    }
    if activeConnectGeneration == generation {
      activeConnectGeneration = nil
    }
    let waiters = Array(attempt.continuations.values)
    for waiterID in attempt.continuations.keys {
      attempt.activeWaiterIDs.remove(waiterID)
    }
    attempt.continuations.removeAll()
    attempt.task = nil

    let delivered: Result<InspectorClient, any Error>
    var clientToClose: InspectorClient?
    switch result {
    case .success(let client):
      if isClosed {
        delivered = .failure(InspectorClientError.connectionClosed)
        clientToClose = client
      } else if let existing = activeClient {
        delivered = .success(existing)
        clientToClose = client
      } else {
        activeClient = client
        delivered = .success(client)
      }
    case .failure(let error):
      delivered = .failure(isClosed ? InspectorClientError.connectionClosed : error)
    }

    if attempt.activeWaiterIDs.isEmpty {
      connectAttempts.removeValue(forKey: generation)
    } else {
      attempt.completedResult = delivered
      connectAttempts[generation] = attempt
    }

    for waiter in waiters {
      waiter.resume(with: delivered)
    }
    if let clientToClose {
      await clientToClose.close()
    }
  }

  private nonisolated static func makeConnectTask(
    transport: ReconnectingMCPInspectorTransport,
    generation: UInt64,
    connector: @escaping Connector,
    maxReconnectAttempts: Int,
    initialBackoff: Duration,
    maxBackoff: Duration
  ) -> Task<Void, Never> {
    Task {
      let attempts = max(maxReconnectAttempts, 1)
      var delay = initialBackoff
      var lastError: any Error = InspectorClientError.connectionClosed
      for attempt in 1...attempts {
        do {
          try Task.checkCancellation()
          let client = try await connector()
          await transport.finishConnect(generation: generation, result: .success(client))
          return
        } catch is CancellationError {
          await transport.finishConnect(
            generation: generation,
            result: .failure(CancellationError())
          )
          return
        } catch {
          lastError = error
          if attempt < attempts {
            if delay > .zero {
              do {
                try await Task.sleep(for: delay)
              } catch {
                await transport.finishConnect(
                  generation: generation,
                  result: .failure(CancellationError())
                )
                return
              }
            } else if Task.isCancelled {
              await transport.finishConnect(
                generation: generation,
                result: .failure(CancellationError())
              )
              return
            }
            delay = delay < maxBackoff ? min(delay + delay, maxBackoff) : maxBackoff
          }
        }
      }
      await transport.finishConnect(generation: generation, result: .failure(lastError))
    }
  }
}
