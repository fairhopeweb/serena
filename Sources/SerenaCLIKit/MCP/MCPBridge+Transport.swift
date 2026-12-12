internal import SerenaCore
package import SerenaInspector

/// Abstract inspector RPC transport used by `MCPServerBridge` for UDS/TCP connections and tests.
package protocol MCPInspectorTransport: Sendable {
  func call(method: String, params: JSONValue?) async throws -> JSONValue
  func close() async
}

extension MCPInspectorTransport {
  package func close() async {}
}

/// Concrete `MCPInspectorTransport` forwarding calls over an established `InspectorClient`.
package struct LiveMCPInspectorTransport: MCPInspectorTransport {
  private let client: InspectorClient

  package init(client: InspectorClient) {
    self.client = client
  }

  package func call(method: String, params: JSONValue?) async throws -> JSONValue {
    try await client.call(method: method, params: params)
  }

  package func close() async {
    await client.close()
  }
}

/// Lazily connecting, auto-reconnecting inspector transport for `serena mcp` supporting Unix Domain
/// Sockets, loopback TCP, dynamic `.serena/dev-session.json` re-resolution, and bounded exponential
/// retry backoff across `serena dev` cold restarts.
///
/// Preserves healthy connections across task cancellations, deduplicates concurrent reconnects,
/// and rejects new calls once closed.
package actor ReconnectingMCPInspectorTransport: MCPInspectorTransport {
  package static let defaultMaxReconnectAttempts: Int = 6
  package static let defaultInitialBackoff: Duration = .milliseconds(50)
  package static let defaultMaxBackoff: Duration = .milliseconds(800)

  internal typealias Connector = @Sendable () async throws -> InspectorClient
  private typealias Connection = (client: InspectorClient, attempt: Attempt)
  private typealias ConnectWaiter = CheckedContinuation<Connection, any Error>

  private let connector: Connector
  private let sleep: @Sendable (Duration) async -> Void
  private let retry: MCPConnectionMachine.RetryPolicy
  private var machine = StateMachineRunner<MCPConnectionMachine>(initialState: .disconnected)
  private var activeClient: InspectorClient?
  private var flight: Task<Void, Never>?
  private var waiters: [Attempt: ConnectWaiter] = [:]
  private var waiterSequence = AttemptSequence()

  package init(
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

  package init(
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

  package init(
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

  package init(
    endpointResolver: @escaping @Sendable () throws -> InspectorTransport,
    maxReconnectAttempts: Int = defaultMaxReconnectAttempts,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff
  ) {
    self.init(
      connector: { try await InspectorClient.connect(to: endpointResolver()) },
      maxReconnectAttempts: maxReconnectAttempts,
      initialBackoff: initialBackoff,
      maxBackoff: maxBackoff
    )
  }

  internal init(
    connector: @escaping Connector,
    maxReconnectAttempts: Int = 1,
    initialBackoff: Duration = defaultInitialBackoff,
    maxBackoff: Duration = defaultMaxBackoff,
    sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  ) {
    self.connector = connector
    self.sleep = sleep
    self.retry = .init(
      attempts: maxReconnectAttempts, initial: initialBackoff, maximum: maxBackoff
    )
  }

  internal var inFlightConnectWaiterCount: Int { waiters.count }
  package var state: MCPConnectionMachine.State { machine.state }

  package func call(method: String, params: JSONValue?) async throws -> JSONValue {
    var failures = activeClient == nil ? 1 : 0
    var connection = try await acquireClient(delay: .zero)
    while true {
      try Task.checkCancellation()
      do {
        return try await connection.client.call(method: method, params: params)
      } catch is CancellationError {
        throw CancellationError()
      } catch let rpcError as JSONRPCError {
        throw rpcError
      } catch {
        let lost = machine.send(.connectionLost(attempt: connection.attempt))
        let dropped: InspectorClient?
        if case .one(.closeActiveClient) = lost {
          dropped = activeClient
          activeClient = nil
        } else {
          dropped = nil
        }
        // Register the retry before yielding the actor to other requests on the lost client.
        async let closing: Void? = dropped?.close()
        // An effect can run without a commit, so a revision is not an idempotency key.
        if method == "action.invoke", error as? InspectorClientError != .connectionClosed {
          throw JSONRPCError(
            code: JSONRPCError.actionDeliveryUnknown,
            message: "Action delivery is uncertain. Do not replay it. Call serena_tree_dump "
              + "and verify the result before deciding whether a new action is needed."
          )
        }
        guard state != .closed else { throw InspectorClientError.connectionClosed }
        guard let delay = retry.delay(after: failures) else { throw error }
        failures += 1
        connection = try await acquireClient(delay: delay)
        _ = await closing
      }
    }
  }

  package func close() async {
    var closing: InspectorClient?
    let effects = machine.send(.close)
    effects.forEachEffect { effect in
      switch effect {
      case .closeActiveClient:
        closing = activeClient
        activeClient = nil
      case .cancelConnect:
        cancelFlight()
      case .failWaitersClosed:
        resumeWaiters(with: .failure(InspectorClientError.connectionClosed))
      default:
        preconditionFailure("Unexpected close effect: \(effect)")
      }
    }
    await closing?.close()
  }

  private func acquireClient(delay: Duration) async throws -> Connection {
    try Task.checkCancellation()
    if case .connected(let attempt) = state, let activeClient {
      return (activeClient, attempt)
    }
    let id = waiterSequence.next()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        // Register and dispatch in one actor turn, including immediate connector failures.
        guard !Task.isCancelled else {
          continuation.resume(throwing: CancellationError())
          return
        }
        waiters[id] = continuation
        dispatch(machine.send(.connectRequested(delay: delay)))
      }
    } onCancel: {
      Task { await self.cancelWaiter(id) }
    }
  }

  private func cancelWaiter(_ id: Attempt) {
    guard let waiter = waiters.removeValue(forKey: id) else { return }
    waiter.resume(throwing: CancellationError())
    if waiters.isEmpty, let attempt = state.activeConnectAttempt {
      dispatch(machine.send(.allWaitersCancelled(attempt: attempt)))
    }
  }

  private func cancelFlight() {
    flight?.cancel()
    flight = nil
  }

  private func resumeWaiters(with result: Result<Connection, any Error>) {
    flight = nil
    for waiter in waiters.values { waiter.resume(with: result) }
    waiters.removeAll(keepingCapacity: true)
  }

  /// There is exactly one owned task: a connector or its interruptible delay, never both.
  private func dispatch(
    _ effects: Effects<MCPConnectionMachine.Effect>,
    failure: (any Error)? = nil
  ) {
    effects.forEachEffect { effect in
      switch effect {
      case .startConnect(let attempt):
        flight = Task { await connect(attempt) }
      case .scheduleBackoff(let timer, let delay):
        flight = Task {
          await sleep(delay)
          guard !Task.isCancelled else { return }
          dispatch(machine.send(.backoffElapsed(timer)))
        }
      case .cancelConnect:
        cancelFlight()
      case .failWaiters:
        guard let failure else { preconditionFailure("Missing connector error") }
        resumeWaiters(with: .failure(failure))
      case .failWaitersClosed:
        resumeWaiters(with: .failure(InspectorClientError.connectionClosed))
      default:
        preconditionFailure("Unexpected flight effect: \(effect)")
      }
    }
  }

  private func connect(_ attempt: Attempt) async {
    do {
      try Task.checkCancellation()
      let client = try await connector()
      switch machine.send(.connectSucceeded(attempt: attempt)) {
      case .one(.acceptClient(let accepted)):
        activeClient = client
        resumeWaiters(with: .success((client, accepted)))
      case .one(.closeStaleClient):
        await client.close()
      default:
        preconditionFailure("Unresolved connector success")
      }
    } catch {
      let effects = machine.send(
        .connectFailed(attempt: attempt, retry: error is CancellationError ? nil : retry)
      )
      dispatch(effects, failure: error)
    }
  }
}
