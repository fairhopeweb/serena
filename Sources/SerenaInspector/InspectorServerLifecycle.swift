internal import NIOCore
internal import SerenaCore
private import Synchronization

/// Serializes transitions with their publication and socket ownership changes. Continuations and
/// channel closes always run outside the lock, after the transition has claimed those resources.
internal final class InspectorServerLifecycle: Sendable {
  private typealias Waiter = CheckedContinuation<SocketAddress, any Error>

  private struct State: Sendable {
    var machine = StateMachineRunner<InspectorServerMachine>(initialState: .idle)
    var bindResult: Result<SocketAddress, any Error>?
    var nextWaiterID: UInt64 = 1
    var waiters: [UInt64: Waiter] = [:]
    var nextClientID: UInt64 = 1
    var clients: [ObjectIdentifier: any Channel] = [:]

    mutating func takeWaiters() -> [Waiter] {
      defer { waiters.removeAll() }
      return Array(waiters.values)
    }

    mutating func takeClients() -> [any Channel] {
      defer { clients.removeAll() }
      return Array(clients.values)
    }
  }

  private let state = Mutex(State())

  var lifecycleState: InspectorServerMachine.State {
    state.withLock { $0.machine.state }
  }

  var boundAddress: SocketAddress? {
    state.withLock { try? $0.bindResult?.get() }
  }

  func waitUntilListening() async throws -> SocketAddress {
    try Task.checkCancellation()
    let id = state.withLock { current in
      defer { current.nextWaiterID &+= 1 }
      return current.nextWaiterID
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let result: Result<SocketAddress, any Error>? = state.withLock { current in
          if Task.isCancelled { return .failure(CancellationError()) }
          if let result = current.bindResult { return result }
          current.waiters[id] = continuation
          return nil
        }
        if let result { continuation.resume(with: result) }
      }
    } onCancel: {
      let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.resume(throwing: CancellationError())
    }
  }

  func start() throws -> Attempt {
    try state.withLock { current in
      guard case .one(.beginBind(let attempt)) = current.machine.send(.start) else {
        throw InspectorServerError.alreadyRunning
      }
      current.bindResult = nil
      return attempt
    }
  }

  /// A rejected completion owns only its channel, never the socket path or the live waiters.
  func publishBoundAddress(_ address: SocketAddress, attempt: Attempt) -> Bool {
    let waiters: [Waiter]? = state.withLock { current in
      let effects = current.machine.send(.bindSucceeded(attempt: attempt))
      guard effects == .one(.publishAddress(attempt)) else { return nil }
      current.bindResult = .success(address)
      return current.takeWaiters()
    }
    guard let waiters else { return false }
    for waiter in waiters { waiter.resume(returning: address) }
    return true
  }

  func publishBindFailure(
    _ error: any Error, attempt: Attempt, boundTransport: InspectorTransport? = nil
  ) {
    let (waiters, clients): ([Waiter], [any Channel]) = state.withLock { current in
      let effects = current.machine.send(.bindFailed(attempt: attempt))
      guard effects == .one(.publishBindFailure(attempt)) else { return ([], []) }
      Self.cleanupSocket(boundTransport)
      current.bindResult = .failure(error)
      return (current.takeWaiters(), current.takeClients())
    }
    for client in clients { client.close(promise: nil) }
    for waiter in waiters { waiter.resume(throwing: error) }
  }

  func beginShutdown(attempt: Attempt) {
    let clients: [any Channel] = state.withLock { current in
      let effects = current.machine.send(.shutdownRequested(attempt: attempt))
      guard effects == .one(.beginShutdown(attempt)) else { return [] }
      current.bindResult = nil
      return current.takeClients()
    }
    for client in clients { client.close(promise: nil) }
  }

  func finishShutdown(attempt: Attempt, boundTransport: InspectorTransport?) {
    beginShutdown(attempt: attempt)
    let waiters: [Waiter] = state.withLock { current in
      let effects = current.machine.send(.shutdownCompleted(attempt: attempt))
      guard effects == .one(.completeShutdown(attempt)) else { return [] }
      Self.cleanupSocket(boundTransport)
      return current.takeWaiters()
    }
    for waiter in waiters { waiter.resume(throwing: InspectorServerError.stoppedBeforeBind) }
  }

  /// NIO can accept before `bind` resumes. Own each socket before it enters the accept queue,
  /// even if the listener shuts down without ever consuming that queue.
  func register(_ channel: any Channel, attempt: Attempt) -> UInt64? {
    state.withLock { current in
      let state = current.machine.state
      guard state == .starting(attempt) || state == .listening(attempt) else { return nil }
      current.clients[ObjectIdentifier(channel)] = channel
      defer { current.nextClientID &+= 1 }
      return current.nextClientID
    }
  }

  func unregister(_ channel: any Channel, attempt: Attempt) {
    state.withLock { current in
      guard current.machine.state == .listening(attempt) else { return }
      current.clients.removeValue(forKey: ObjectIdentifier(channel))
    }
  }

  /// Unlink before releasing the lock that admits a restart on the same path.
  private static func cleanupSocket(_ boundTransport: InspectorTransport?) {
    if case .unixDomainSocket(let path) = boundTransport {
      POSIXSocketSupport.unlinkIfSocket(path: path)
    }
  }
}
