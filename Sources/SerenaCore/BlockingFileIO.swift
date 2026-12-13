private import DequeModule
private import Synchronization

#if canImport(Dispatch)
  private import Dispatch
#endif

/// Shared admission limit for synchronous file reads and directory scans. Only admitted calls
/// reach the blocking queue. Callers waiting for capacity suspend without occupying a worker.
package final class BlockingFileIO: Sendable {
  package static let shared = BlockingFileIO(limit: 4)

  private typealias Permit = CheckedContinuation<Void, any Error>
  private struct State: Sendable {
    var available: Int
    var pending: Deque<(id: ObjectIdentifier, permit: Permit)> = []
  }

  #if canImport(Dispatch)
    private let queue = DispatchQueue(label: "serena.file-io", attributes: .concurrent)
  #endif
  private let state: Mutex<State>

  package init(limit: Int) {
    precondition(limit > 0)
    state = Mutex(State(available: limit))
  }

  internal var pendingCount: Int { state.withLock { $0.pending.count } }

  /// Cancellation withdraws a queued call or promptly discards a running call's result.
  /// A running syscall keeps its permit until it actually returns.
  package func run<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    #if canImport(Dispatch)
      let reply = Reply<Value>()
      // Both handlers retain the reply throughout admission, so its identity cannot be reused.
      let id = ObjectIdentifier(reply)
      return try await withTaskCancellationHandler {
        try await acquire(id)
        return try await withCheckedThrowingContinuation { continuation in
          reply.waiter.withLock { $0 = continuation }
          guard !Task.isCancelled else {
            release()
            reply.finish(.failure(CancellationError()))
            return
          }
          queue.async { [self] in
            defer { release() }
            guard reply.waiter.withLock({ $0 != nil }) else { return }
            reply.finish(Result(catching: work))
          }
        }
      } onCancel: {
        let pending = state.withLock { s -> Permit? in
          guard let i = s.pending.firstIndex(where: { $0.id == id }) else { return nil }
          return s.pending.remove(at: i).permit
        }
        pending?.resume(throwing: CancellationError())
        reply.finish(.failure(CancellationError()))
      }
    #else
      throw BoundedFileReadError.ioFailed(code: -1)
    #endif
  }

  private func acquire(_ id: ObjectIdentifier) async throws {
    try await withCheckedThrowingContinuation { (permit: Permit) in
      let result: Result<Void, any Error>? = state.withLock { s in
        guard !Task.isCancelled else { return .failure(CancellationError()) }
        if s.available > 0 {
          s.available -= 1
          return .success(())
        }
        s.pending.append((id, permit))
        return nil
      }
      if let result { permit.resume(with: result) }
    }
  }

  private func release() {
    let next = state.withLock { s -> Permit? in
      if let next = s.pending.popFirst() { return next.permit }
      s.available += 1
      return nil
    }
    next?.resume()
  }

  private final class Reply<Value: Sendable>: Sendable {
    let waiter = Mutex<CheckedContinuation<Value, any Error>?>(nil)

    func finish(_ result: Result<Value, any Error>) {
      let continuation = waiter.withLock { $0.take() }
      continuation?.resume(with: result)
    }
  }
}
