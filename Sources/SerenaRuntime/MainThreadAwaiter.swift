private import SerenaCore
private import Synchronization

/// One-shot synchronous OS thread latch for running startup and teardown async work off Thread 0
/// without entering `@MainActor` or `swift_task_asyncMainDrainQueue()`.
///
/// Built on `SerenaCore.OSConditionLock`. Reserved strictly for synchronous CLI startup, headless
/// runner bridging, and live-session startup/teardown handoffs.
@safe
package enum MainThreadAwaiter {
  private struct MetricsState: Sendable {
    var totalCount: Int = 0
    var perThread: [UInt64: Int] = [:]
  }

  private static let metrics = Mutex(MetricsState())

  /// Cumulative number of `wait` and `waitThrowing` invocations in this process.
  package static var invocationCount: Int {
    metrics.withLock { $0.totalCount }
  }

  /// Cumulative number of `wait` and `waitThrowing` invocations made on a specific OS thread ID.
  package static func invocationCount(onThread threadID: UInt64) -> Int {
    metrics.withLock { $0.perThread[threadID] ?? 0 }
  }

  private static func recordInvocation() {
    let tid = DedicatedThreadExecutor.currentThreadNumericID()
    metrics.withLock { state in
      state.totalCount += 1
      state.perThread[tid, default: 0] += 1
    }
  }

  /// Runs `operation` on a detached background task and blocks the calling OS thread until it
  /// completes, returning its result without scheduling work on `@MainActor`.
  package static func wait<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
    recordInvocation()
    let condition = OSConditionLock()
    let result = Mutex<T?>(nil)
    // The calling thread blocks, so the operation must not inherit its executor.
    Task.detached(priority: .userInitiated) {
      let value = await operation()
      condition.withLock {
        result.withLock { $0 = .some(value) }
        condition.signal()
      }
    }
    return condition.withLock {
      while true {
        if let value = result.withLock({ $0 }) { return value }
        condition.wait()
      }
    }
  }

  /// Runs a throwing `operation` on a detached background task and blocks the calling OS thread
  /// until it completes, returning its value or rethrowing its error without touching `@MainActor`.
  package static func waitThrowing<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) throws -> T {
    let result: Result<T, any Error> = wait {
      do {
        return .success(try await operation())
      } catch {
        return .failure(error)
      }
    }
    return try result.get()
  }
}
