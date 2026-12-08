public import SerenaInspector

/// Abstract inspector RPC transport used by `MCPServerBridge` for UDS connections and unit tests.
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

/// Lazily connecting, auto-reconnecting Unix-domain-socket transport for `serena mcp`.
///
/// Preserves healthy connections across task cancellations, deduplicates concurrent reconnects,
/// and rejects new calls once closed.
public actor ReconnectingMCPInspectorTransport: MCPInspectorTransport {
  internal typealias Connector = @Sendable () async throws -> InspectorClient
  private typealias ConnectWaiter = CheckedContinuation<InspectorClient, any Error>

  private struct ConnectAttempt {
    var task: Task<Void, Never>?
    var activeWaiterIDs: Set<UInt64>
    var continuations: [UInt64: ConnectWaiter] = [:]
    var completedResult: Result<InspectorClient, any Error>?
  }

  private let connector: Connector
  private var activeClient: InspectorClient?
  private var activeConnectGeneration: UInt64?
  private var connectAttempts: [UInt64: ConnectAttempt] = [:]
  private var nextConnectGeneration: UInt64 = 1
  private var nextConnectWaiterID: UInt64 = 1
  private var isClosed = false

  public init(socketPath: String) {
    self.connector = {
      try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    }
  }

  internal init(connector: @escaping Connector) {
    self.connector = connector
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
      throw error
    }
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
            connector: connector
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
    connector: @escaping Connector
  ) -> Task<Void, Never> {
    Task {
      do {
        try Task.checkCancellation()
        let client = try await connector()
        await transport.finishConnect(generation: generation, result: .success(client))
      } catch {
        await transport.finishConnect(generation: generation, result: .failure(error))
      }
    }
  }
}
