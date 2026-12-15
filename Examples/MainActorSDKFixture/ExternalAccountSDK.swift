private import Synchronization

/// Deterministic synchronization gate used to hold and release background SDK replies in any
/// order without timing-dependent sleeps.
public final class SDKReplyGate: Sendable {
  private struct State: Sendable {
    var arrived = false
    var arrivalWaiter: CheckedContinuation<Void, Never>?
    var outcome: Result<String, ExternalAccountSDK.SDKError>?
    var cancelled = false
    var replyWaiter: CheckedContinuation<String, any Error>?
  }

  private let state = Mutex(State())

  public init() {}

  /// Suspends until the SDK background fetch has reached this gate.
  public func waitUntilArrived() async {
    await withCheckedContinuation { continuation in
      let alreadyArrived = state.withLock { current -> Bool in
        if current.arrived { return true }
        current.arrivalWaiter = continuation
        return false
      }
      if alreadyArrived {
        continuation.resume()
      }
    }
  }

  /// Resolves the gated background fetch with a value or error.
  public func resolve(_ outcome: Result<String, ExternalAccountSDK.SDKError>) {
    let waiter = state.withLock { current -> CheckedContinuation<String, any Error>? in
      current.outcome = outcome
      let pending = current.replyWaiter
      current.replyWaiter = nil
      return pending
    }
    waiter?.resume(with: outcome.mapError { $0 as any Error })
  }

  /// Cancels the gated background fetch with `CancellationError`.
  public func cancel() {
    let waiter = state.withLock { current -> CheckedContinuation<String, any Error>? in
      current.cancelled = true
      let pending = current.replyWaiter
      current.replyWaiter = nil
      return pending
    }
    waiter?.resume(throwing: CancellationError())
  }

  internal func awaitReply() async throws -> String {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let (arrivalWaiter, immediate) = state.withLock {
          current -> (CheckedContinuation<Void, Never>?, Result<String, any Error>?) in
          current.arrived = true
          let arrived = current.arrivalWaiter
          current.arrivalWaiter = nil
          if current.cancelled || Task.isCancelled {
            return (arrived, .failure(CancellationError()))
          }
          if let outcome = current.outcome {
            return (arrived, outcome.mapError { $0 as any Error })
          }
          current.replyWaiter = continuation
          return (arrived, nil)
        }
        arrivalWaiter?.resume()
        if let immediate {
          continuation.resume(with: immediate)
        }
      }
    } onCancel: {
      self.cancel()
    }
  }
}

/// Unmodified `@MainActor` SDK fixture with zero Serena dependencies.
///
/// Exercises `@MainActor` initialization, genuinely suspended `async throws` calls with
/// background-thread replies, cooperative cancellation, error propagation, and delayed
/// main-actor delivery.
@MainActor
public final class ExternalAccountSDK {
  public enum SDKError: Error, Sendable, Equatable {
    case fetchFailed(String)
  }

  private enum ScriptedStep: Sendable {
    case gate(SDKReplyGate)
    case value(String, Duration?)
    case failure(SDKError, Duration?)
  }

  private final class BackgroundCounter: Sendable {
    private let storage = Mutex(0)
    func increment() { storage.withLock { $0 += 1 } }
    var value: Int { storage.withLock { $0 } }
  }

  public private(set) var cachedName: String
  public private(set) var requestCount = 0
  public private(set) var activeRequestCount = 0
  public private(set) var cancelledRequestCount = 0
  public private(set) var deliveredCallbacks: [String] = []

  private var pendingSteps: [ScriptedStep] = []
  private let backgroundCounter = BackgroundCounter()

  public var backgroundFetchCount: Int {
    backgroundCounter.value
  }

  public init(initialName: String = "Ada") {
    MainActor.preconditionIsolated()
    self.cachedName = initialName
  }

  /// Queues a deterministic gate controlling when the next `displayName()` background reply
  /// completes.
  public func enqueueGate(_ gate: SDKReplyGate) {
    MainActor.preconditionIsolated()
    pendingSteps.append(.gate(gate))
  }

  /// Queues a scripted reply value returned after a real background suspension.
  public func enqueueValue(_ name: String, delay: Duration? = nil) {
    MainActor.preconditionIsolated()
    pendingSteps.append(.value(name, delay))
  }

  /// Queues a scripted error thrown after a real background suspension.
  public func enqueueFailure(_ error: SDKError, delay: Duration? = nil) {
    MainActor.preconditionIsolated()
    pendingSteps.append(.failure(error, delay))
  }

  /// Fetches the account display name by hopping off `@MainActor` onto Swift's concurrent pool
  /// and returning the result on `@MainActor`.
  public func displayName() async throws -> String {
    MainActor.preconditionIsolated()
    requestCount += 1
    activeRequestCount += 1
    let step = pendingSteps.isEmpty ? nil : pendingSteps.removeFirst()
    let fallback = cachedName
    let counter = backgroundCounter
    defer {
      MainActor.preconditionIsolated()
      activeRequestCount -= 1
    }
    do {
      let value = try await Self.fetchOffMainActor(
        step: step, fallback: fallback, counter: counter
      )
      MainActor.preconditionIsolated()
      cachedName = value
      return value
    } catch is CancellationError {
      MainActor.preconditionIsolated()
      cancelledRequestCount += 1
      throw CancellationError()
    }
  }

  /// Schedules delayed delivery back onto `@MainActor` and invokes `deliver` there.
  @discardableResult
  public func scheduleDelayedDelivery(
    value: String,
    after delay: Duration,
    deliver: @escaping @MainActor @Sendable (String) -> Void
  ) -> Task<Void, Never> {
    MainActor.preconditionIsolated()
    return Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return
      }
      MainActor.preconditionIsolated()
      self?.cachedName = value
      self?.deliveredCallbacks.append(value)
      deliver(value)
    }
  }

  @concurrent
  private static func fetchOffMainActor(
    step: ScriptedStep?,
    fallback: String,
    counter: BackgroundCounter
  ) async throws -> String {
    counter.increment()
    switch step {
    case .gate(let gate):
      return try await gate.awaitReply()
    case .value(let name, let delay):
      try await suspendBriefly(delay: delay)
      return name
    case .failure(let error, let delay):
      try await suspendBriefly(delay: delay)
      throw error
    case nil:
      try await suspendBriefly(delay: nil)
      return fallback
    }
  }

  @concurrent
  private static func suspendBriefly(delay: Duration?) async throws {
    if let delay {
      try await Task.sleep(for: delay)
    } else {
      await Task.yield()
    }
    try Task.checkCancellation()
  }
}
