internal import SerenaRuntime
private import Synchronization

#if os(Windows)
  private import WinSDK
#elseif canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// One-shot synchronous OS thread latch for running startup and teardown async work off Thread 0
/// without entering `@MainActor` or `swift_task_asyncMainDrainQueue()`.
///
/// Built on heap-allocated POSIX `pthread_mutex_t`/`pthread_cond_t` and Windows
/// `SRWLOCK`/`CONDITION_VARIABLE` primitives behind a `@safe` interface. Reserved strictly for
/// synchronous CLI startup, headless runner bridging, and live-session startup/teardown handoffs.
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
  @safe
  private final class ResultBox<Value: Sendable>: @unchecked Sendable {
    #if os(Windows)
      private let lock: UnsafeMutablePointer<SRWLOCK>
      private let cond: UnsafeMutablePointer<CONDITION_VARIABLE>
    #else
      private let mutex: UnsafeMutablePointer<pthread_mutex_t>
      private let cond: UnsafeMutablePointer<pthread_cond_t>
    #endif
    private var completed = false
    private var value: Value?

    init() {
      #if os(Windows)
        unsafe self.lock = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)
        unsafe self.cond = UnsafeMutablePointer<CONDITION_VARIABLE>.allocate(capacity: 1)
        unsafe InitializeSRWLock(lock)
        unsafe InitializeConditionVariable(cond)
      #else
        unsafe self.mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
        unsafe self.cond = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
        let mutexStatus = unsafe pthread_mutex_init(mutex, nil)
        precondition(mutexStatus == 0, "pthread_mutex_init failed (errno: \(mutexStatus))")
        let condStatus = unsafe pthread_cond_init(cond, nil)
        precondition(condStatus == 0, "pthread_cond_init failed (errno: \(condStatus))")
      #endif
    }

    deinit {
      #if os(Windows)
        unsafe cond.deallocate()
        unsafe lock.deallocate()
      #else
        unsafe pthread_cond_destroy(cond)
        unsafe pthread_mutex_destroy(mutex)
        unsafe cond.deallocate()
        unsafe mutex.deallocate()
      #endif
    }

    func complete(with result: Value) {
      withExtendedLifetime(self) {
        #if os(Windows)
          unsafe AcquireSRWLockExclusive(lock)
          value = result
          completed = true
          unsafe WakeConditionVariable(cond)
          unsafe ReleaseSRWLockExclusive(lock)
        #else
          unsafe pthread_mutex_lock(mutex)
          value = result
          completed = true
          unsafe pthread_cond_signal(cond)
          unsafe pthread_mutex_unlock(mutex)
        #endif
      }
    }

    func waitForResult() -> Value {
      withExtendedLifetime(self) {
        #if os(Windows)
          unsafe AcquireSRWLockExclusive(lock)
          while !completed {
            _ = unsafe SleepConditionVariableSRW(cond, lock, WinSDK.INFINITE, 0)
          }
          guard let resolved = value else {
            unsafe ReleaseSRWLockExclusive(lock)
            preconditionFailure("MainThreadAwaiter completed without storing a result")
          }
          value = nil
          unsafe ReleaseSRWLockExclusive(lock)
          return resolved
        #else
          unsafe pthread_mutex_lock(mutex)
          while !completed {
            unsafe pthread_cond_wait(cond, mutex)
          }
          guard let resolved = value else {
            unsafe pthread_mutex_unlock(mutex)
            preconditionFailure("MainThreadAwaiter completed without storing a result")
          }
          value = nil
          unsafe pthread_mutex_unlock(mutex)
          return resolved
        #endif
      }
    }
  }

  /// Runs `operation` on a detached background task and blocks the calling OS thread until it
  /// completes, returning its result without scheduling work on `@MainActor`.
  package static func wait<T: Sendable>(
    _ operation: @escaping @Sendable () async -> T
  ) -> T {
    recordInvocation()
    let box = ResultBox<T>()
    Task.detached(priority: .userInitiated) {
      let result = await operation()
      box.complete(with: result)
    }
    return box.waitForResult()
  }

  /// Runs a throwing `operation` on a detached background task and blocks the calling OS thread
  /// until it completes, returning its value or rethrowing its error without touching `@MainActor`.
  package static func waitThrowing<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) throws -> T {
    recordInvocation()
    let box = ResultBox<Result<T, any Error>>()
    Task.detached(priority: .userInitiated) {
      do {
        let result = try await operation()
        box.complete(with: .success(result))
      } catch {
        box.complete(with: .failure(error))
      }
    }
    return try box.waitForResult().get()
  }
}
