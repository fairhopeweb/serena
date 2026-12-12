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

    @Test("Stalled reads leave AppActor runnable; cancellation cannot oversubscribe workers")
    @AppActor
    func saturatedPool() async throws {
      let pool = BlockingFileIO(limit: 2)
      let stall = Stall()
      defer { stall.release() }
      let reads = (0..<2).map { _ in
        Task { try await pool.run { stall.block() } }
      }
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while stall.started.load(ordering: .relaxed) < 2 && ContinuousClock.now < deadline {
        await Task.yield()
      }
      try #require(stall.started.load(ordering: .relaxed) == 2)
      let waiting = (0..<16).map { _ in
        Task { try await pool.run { stall.block() } }
      }
      while pool.pendingCount < waiting.count && ContinuousClock.now < deadline {
        await Task.yield()
      }
      try #require(pool.pendingCount == waiting.count)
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
