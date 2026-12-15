#if SerenaMetal && canImport(Metal) && canImport(QuartzCore) && canImport(Dispatch)
  private import Dispatch
  private import Synchronization
  import Testing

  @testable import SerenaMetal

  @Suite("Metal archive driver isolation")
  struct MetalArchiveDriverTests {
    @Test("A stalled archive operation times out once and retains the only permit until it exits")
    func stallAndRecovery() async throws {
      let driver = MetalArchiveDriver(label: "test.metal.archive", timeoutMs: 100)
      let release = DispatchSemaphore(value: 0)
      let calls = Atomic<Int>(0)
      let clock = ContinuousClock()
      let start = clock.now
      let late = driver.run {
        calls.wrappingAdd(1, ordering: .relaxed)
        _ = release.wait(timeout: .now() + .seconds(5))
        return 1
      }
      #expect(late == nil)
      #expect(start.duration(to: clock.now) < .seconds(2))
      while calls.load(ordering: .relaxed) == 0 && start.duration(to: clock.now) < .seconds(2) {
        await Task.yield()
      }
      try #require(calls.load(ordering: .relaxed) == 1)

      let bypass = clock.now
      for _ in 0..<64 {
        let value = driver.run {
          calls.wrappingAdd(1, ordering: .relaxed)
          return 2
        }
        #expect(value == nil)
      }
      #expect(bypass.duration(to: clock.now) < .seconds(2))
      release.signal()

      let deadline = clock.now + .seconds(2)
      var recovered: Int?
      repeat {
        recovered = driver.run { 3 }
        if recovered == nil { await Task.yield() }
      } while recovered == nil && clock.now < deadline
      #expect(recovered == 3)
      #expect(calls.load(ordering: .relaxed) == 1)
    }
  }
#endif
