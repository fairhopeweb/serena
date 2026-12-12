private import SerenaCore
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#endif

/// One-shot synchronous OS thread latch for running startup and teardown async work off Thread 0
/// without entering `@MainActor` or `swift_task_asyncMainDrainQueue()`.
///
/// Built on `SerenaCore.OSConditionLock`. Reserved for synchronous scene construction and
/// live-session startup/teardown handoffs. Operations must not need the
/// caller's executor, the main actor, or a running native event pump, even during cancellation.
@safe
package enum MainThreadAwaiter {
  /// A synchronous wrapper can hide a Swift task from `noasync`. Never block a task's executor
  /// at a public launch boundary. AppKit also requires the physical process main thread.
  package static func canBlockForLaunch(nativeWindow: Bool) -> Bool {
    #if canImport(Darwin)
      if nativeWindow && pthread_main_np() == 0 { return false }
    #endif
    // Only test for presence. No task handle escapes the scoped borrow.
    return unsafe withUnsafeCurrentTask { unsafe $0 == nil }
  }

  /// Runs `operation` on a detached background task and blocks the calling OS thread until it
  /// completes, returning its result without scheduling work on `@MainActor`.
  @available(*, noasync)
  package static func wait<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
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
  @available(*, noasync)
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
