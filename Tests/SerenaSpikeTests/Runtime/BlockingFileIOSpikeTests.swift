import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaCore

#if canImport(Dispatch)
  @Suite("Blocking file I/O admission and cancellation")
  struct BlockingFileIOSpikeTests {
    /// Models a stalled syscall. Only blocking I/O workers wait on this condition.
    private final class Stall: Sendable {
      private let condition = OSConditionLock()
      private let released = Atomic<Bool>(false)
      let started = Atomic<Int>(0)

      func block() -> Bool {
        condition.withLock {
          started.wrappingAdd(1, ordering: .relaxed)
          return condition.wait(timeoutMilliseconds: 10_000) {
            !released.load(ordering: .relaxed)
          }
        }
      }

      func release() {
        condition.withLock {
          released.store(true, ordering: .relaxed)
          condition.broadcast()
        }
      }
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while !predicate() && ContinuousClock.now < deadline { await Task.yield() }
      try #require(predicate())
    }

    @Test("Cancellation racing a permit handoff cannot strand the next read")
    func cancelledHandoff() async throws {
      let pool = BlockingFileIO(limit: 1)
      let stall = Stall()
      defer { stall.release() }
      let first = Task { try await pool.run { stall.block() } }
      try await waitUntil { stall.started.load(ordering: .relaxed) == 1 }
      let finished = Atomic<Int>(0)
      let racing = Task {
        defer { finished.wrappingAdd(1, ordering: .relaxed) }
        try await pool.run {}
      }
      try await waitUntil { pool.pendingCount == 1 }
      let next = Task {
        defer { finished.wrappingAdd(1, ordering: .relaxed) }
        return try await pool.run { 42 }
      }
      defer { next.cancel() }
      try await waitUntil { pool.pendingCount == 2 }

      stall.release()
      racing.cancel()
      try await waitUntil { finished.load(ordering: .relaxed) == 2 }
      #expect(try await first.value)
      // The racing read may finish before cancellation or lose the handoff.
      do { try await racing.value } catch is CancellationError {}
      #expect(try await next.value == 42)
      #expect(pool.pendingCount == 0)
    }

    @Test("Cancelling queued reads preserves FIFO admission for the remaining reads")
    func queuedCancellation() async throws {
      let pool = BlockingFileIO(limit: 1)
      let stall = Stall()
      defer { stall.release() }
      let first = Task { try await pool.run { stall.block() } }
      try await waitUntil { stall.started.load(ordering: .relaxed) == 1 }

      let order = Mutex<[Int]>([])
      var waiting: [Task<Void, any Error>] = []
      for index in 0..<32 {
        waiting.append(Task { try await pool.run { order.withLock { $0.append(index) } } })
        // Wait for registration so the test does not assume a task scheduling order.
        try await waitUntil { pool.pendingCount == waiting.count }
      }
      let cancelled = [15, 0, 31]
      for index in cancelled {
        waiting[index].cancel()
        await #expect(throws: CancellationError.self) { try await waiting[index].value }
      }
      #expect(pool.pendingCount == waiting.count - cancelled.count)
      stall.release()
      #expect(try await first.value)
      let remaining = waiting.indices.filter { !cancelled.contains($0) }
      for index in remaining { try await waiting[index].value }
      #expect(order.withLock { $0 } == remaining)
      #expect(pool.pendingCount == 0)
    }

    @Test("Stalled reads leave AppActor runnable; cancellation cannot oversubscribe workers")
    @AppActor
    func saturatedPool() async throws {
      let pool = BlockingFileIO(limit: 2)
      let stall = Stall()
      defer { stall.release() }
      let reads = (0..<2).map { _ in
        Task { try await pool.run { stall.block() } }
      }
      try await waitUntil { stall.started.load(ordering: .relaxed) == 2 }
      let waiting = (0..<16).map { _ in
        Task { try await pool.run { stall.block() } }
      }
      try await waitUntil { pool.pendingCount == waiting.count }
      reads[0].cancel()
      await #expect(throws: CancellationError.self) { _ = try await reads[0].value }
      #expect(pool.pendingCount == waiting.count)
      for call in waiting {
        call.cancel()
        await #expect(throws: CancellationError.self) { _ = try await call.value }
      }
      #expect(pool.pendingCount == 0)
      #expect(stall.started.load(ordering: .relaxed) == 2)
      stall.release()
      #expect(try await reads[1].value)
      let outsideTask = try await pool.run {
        unsafe withUnsafeCurrentTask { unsafe $0 == nil }
      }
      #expect(outsideTask)
    }
  }
#endif
