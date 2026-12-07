import SerenaCore
import Synchronization
import Testing

@Suite("VirtualClock & Live Concurrency")
struct VirtualClockAndLiveTests {
  @Test("VirtualClock sleep cancellation-race stress never hangs or leaks waiters")
  func virtualClockCancellationRaceStress() async {
    let clock = VirtualClock()
    let farDeadline = clock.now.advanced(by: .seconds(60))

    // Hammer the exact race window between `Task.checkCancellation()` and waiter registration.
    let cancelledCount = Atomic<Int>(0)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<250 {
        group.addTask {
          let sleeper = Task {
            try await clock.sleep(until: farDeadline)
          }
          sleeper.cancel()
          do {
            try await sleeper.value
          } catch is CancellationError {
            cancelledCount.wrappingAdd(1, ordering: .relaxed)
          } catch {
            Issue.record("Unexpected error from cancelled VirtualClock.sleep: \(error)")
          }
        }
      }
    }

    #expect(cancelledCount.load(ordering: .acquiring) == 250)
    #expect(clock.waiterCount == 0)

    // Registered sleeper cancelled after suspension also wakes promptly and clears waiterCount.
    let suspended = Task {
      try await clock.sleep(until: farDeadline)
    }
    await clock.waitForWaiters(count: 1)
    #expect(clock.waiterCount == 1)
    suspended.cancel()
    do {
      try await suspended.value
      Issue.record("Expected CancellationError for cancelled suspended sleeper")
    } catch is CancellationError {
      // Expected
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
    #expect(clock.waiterCount == 0)

    // Race cancellation concurrently against clock advancement.
    let settled = Atomic<Int>(0)
    await withTaskGroup(of: Void.self) { group in
      for index in 0..<100 {
        let deadline = clock.now.advanced(by: .milliseconds(index + 1))
        group.addTask {
          let sleeper = Task {
            try await clock.sleep(until: deadline)
          }
          if index.isMultiple(of: 2) {
            sleeper.cancel()
          } else {
            clock.advance(by: .milliseconds(1))
          }
          do {
            try await sleeper.value
          } catch is CancellationError {
            // Expected when cancellation wins the race
          } catch {
            Issue.record("Unexpected error during advance/cancel race: \(error)")
          }
          settled.wrappingAdd(1, ordering: .relaxed)
        }
      }
      group.addTask {
        clock.advance(by: .seconds(1))
      }
    }
    #expect(settled.load(ordering: .acquiring) == 100)
    #expect(clock.waiterCount == 0)
  }

  @Test("VirtualClock concurrent advance(by:) is atomic and never loses increments or traps")
  func virtualClockConcurrentAdvanceBy() async throws {
    let clock = VirtualClock()
    let start = clock.now
    let finalWaiter = Task {
      try await clock.sleep(until: start.advanced(by: .milliseconds(400)))
    }
    await clock.waitForWaiters(count: 1)

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          for _ in 0..<50 {
            clock.advance(by: .milliseconds(1))
          }
        }
      }
    }

    try await finalWaiter.value
    #expect(clock.now == start.advanced(by: .milliseconds(400)))
    #expect(clock.waiterCount == 0)
  }

  @Test("VirtualClock waitForWaiters(count:) respects task cancellation without leaking")
  func virtualClockWaitForWaitersCancellation() async {
    let clock = VirtualClock()

    // Zero or negative count returns immediately.
    await clock.waitForWaiters(count: 0)

    // Suspended waitForWaiters returns promptly when cancelled.
    let waiter = Task {
      await clock.waitForWaiters(count: 5)
    }
    await Task.yield()
    waiter.cancel()
    await waiter.value

    // Stress concurrent spawn + immediate cancel on waitForWaiters.
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<150 {
        group.addTask {
          let observer = Task {
            await clock.waitForWaiters(count: 10)
          }
          observer.cancel()
          await observer.value
        }
      }
    }

    // Subsequent real waitForWaiters still wakes when sleepers register.
    let deadline = clock.now.advanced(by: .seconds(10))
    let sleeper = Task {
      try await clock.sleep(until: deadline)
    }
    await clock.waitForWaiters(count: 1)
    #expect(clock.waiterCount == 1)
    sleeper.cancel()
    _ = try? await sleeper.value
    #expect(clock.waiterCount == 0)
  }

  @Test("Live<T> wake observers fire outside locks on changes only and preserve 128-bit lanes")
  func liveWakeCallbackAndBitPatterns() async {
    let initWakes = Atomic<Int>(0)
    let live = Live<SIMD4<Float>>(SIMD4(0, 0, 0, 0)) {
      initWakes.wrappingAdd(1, ordering: .releasing)
    }
    #expect(initWakes.load(ordering: .acquiring) == 0)

    // Equal value, -0.0 normalization, and NaN do not trigger wakes.
    #expect(live.set(SIMD4(-0.0, 0.0, -0.0, 0.0)) == false)
    #expect(live.set(SIMD4(.nan, 1, 2, 3)) == false)
    #expect(initWakes.load(ordering: .acquiring) == 0)

    // Full 128-bit value with high 32-bit lanes populated in both low and high words.
    let sample = SIMD4<Float>(-1.5, 2.25, -3.75, 4.125)
    #expect(live.set(sample) == true)
    #expect(live.value == sample)
    #expect(initWakes.load(ordering: .acquiring) == 1)

    // Additional wake observer supports removal and re-entrant reads/writes without deadlocking.
    let extraWakes = Atomic<Int>(0)
    let reentrantObserved = Mutex<SIMD4<Float>>(.zero)
    let token = live.addWakeObserver {
      extraWakes.wrappingAdd(1, ordering: .releasing)
      let current = live.value
      reentrantObserved.withLock { $0 = current }
      // Re-entrant no-op set inside callback must not deadlock.
      _ = live.set(current)
    }

    let next = SIMD4<Float>(5.5, -6.25, 7.75, -8.5)
    #expect(live.set(next) == true)
    #expect(live.value == next)
    #expect(initWakes.load(ordering: .acquiring) == 2)
    #expect(extraWakes.load(ordering: .acquiring) == 1)
    #expect(reentrantObserved.withLock { $0 } == next)

    // Removing the observer stops further notifications.
    live.removeWakeObserver(token)
    #expect(live.set(SIMD4(1, 2, 3, 4)) == true)
    #expect(initWakes.load(ordering: .acquiring) == 3)
    #expect(extraWakes.load(ordering: .acquiring) == 1)

    // Concurrent writes and observer attach/detach stress.
    let colorLive = Live<Color>(.black)
    let colorWakes = Atomic<Int>(0)
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for step in 1...100 {
          let c = Float(step) / 100.0
          _ = colorLive.set(Color(red: c, green: 1 - c, blue: c * 0.5, alpha: 1))
        }
      }
      group.addTask {
        for _ in 0..<50 {
          let tok = colorLive.addWakeObserver {
            colorWakes.wrappingAdd(1, ordering: .relaxed)
          }
          await Task.yield()
          colorLive.removeWakeObserver(tok)
        }
      }
    }
    #expect(colorLive.version > 1)
  }
}
