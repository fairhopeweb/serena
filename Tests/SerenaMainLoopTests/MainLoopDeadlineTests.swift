import SerenaHostSPI
import SerenaMainLoop
import Testing

@Suite("MainLoopDeadline")
struct MainLoopDeadlineTests {
  @Test("Negative Int32 and Int64 timeouts map to indefinite and never expire")
  func indefiniteDeadlines() {
    let base = ContinuousClock.now
    for raw in [Int32(-1), Int32(-100), Int32.min] {
      let deadline = MainLoopDeadline(timeoutMilliseconds: raw, now: base)
      #expect(deadline == .indefinite)
      #expect(deadline.remainingMilliseconds(now: base) == -1)
      #expect(deadline.remainingSeconds(now: base) == nil)
      #expect(!deadline.isExpired(now: base))
      #expect(!deadline.isExpired(now: base.advanced(by: .seconds(1_000_000))))
    }

    for raw64 in [Int64(-1), Int64.min] {
      let deadline = MainLoopDeadline(timeoutMilliseconds: raw64, now: base)
      #expect(deadline == .indefinite)
      #expect(deadline.remainingSeconds(now: base) == nil)
    }
  }

  @Test("Zero Int32, Int64, and non-positive durations map to immediate")
  func immediateDeadline() {
    let base = ContinuousClock.now
    let d32 = MainLoopDeadline(timeoutMilliseconds: Int32(0), now: base)
    let d64 = MainLoopDeadline(timeoutMilliseconds: Int64(0), now: base)
    #expect(d32 == .immediate)
    #expect(d64 == .immediate)
    #expect(d32.remainingMilliseconds(now: base) == 0)
    #expect(d32.remainingSeconds(now: base) == 0.0)
    #expect(d32.isExpired(now: base))

    let zeroDuration = MainLoopDeadline(duration: .zero, now: base)
    #expect(zeroDuration == .immediate)
    let negativeDuration = MainLoopDeadline(duration: .milliseconds(-5), now: base)
    #expect(negativeDuration == .immediate)
  }

  @Test("Positive timeouts round sub-millisecond remainders up and report remainingSeconds")
  func positiveDeadlineRoundingAndRemainingSeconds() {
    let base = ContinuousClock.now
    let deadline = MainLoopDeadline(timeoutMilliseconds: Int32(10), now: base)

    #expect(!deadline.isExpired(now: base))
    #expect(deadline.remainingMilliseconds(now: base) == 10)
    #expect(deadline.remainingSeconds(now: base) == 0.01)

    // 1 ns remaining still rounds up to 1 ms and keeps positive remainingSeconds.
    let oneNanoBefore = base.advanced(by: .milliseconds(10) - .nanoseconds(1))
    #expect(!deadline.isExpired(now: oneNanoBefore))
    #expect(deadline.remainingMilliseconds(now: oneNanoBefore) == 1)
    let tinySeconds = deadline.remainingSeconds(now: oneNanoBefore)
    #expect(tinySeconds != nil && (tinySeconds ?? 0) > 0.0)

    // 1 ms + 1 ns remaining rounds up to 2 ms.
    let oneMsAndOneNanoBefore = base.advanced(by: .milliseconds(9) - .nanoseconds(1))
    #expect(deadline.remainingMilliseconds(now: oneMsAndOneNanoBefore) == 2)

    // Exact 1 ms remaining stays 1 ms.
    let exactOneMsBefore = base.advanced(by: .milliseconds(9))
    #expect(deadline.remainingMilliseconds(now: exactOneMsBefore) == 1)
    #expect(deadline.remainingSeconds(now: exactOneMsBefore) == 0.001)

    // Exact expiry returns 0 and marks expired.
    let atTarget = base.advanced(by: .milliseconds(10))
    #expect(deadline.isExpired(now: atTarget))
    #expect(deadline.remainingMilliseconds(now: atTarget) == 0)
    #expect(deadline.remainingSeconds(now: atTarget) == 0.0)

    // Past expiry stays 0.
    let pastTarget = base.advanced(by: .milliseconds(25))
    #expect(deadline.isExpired(now: pastTarget))
    #expect(deadline.remainingMilliseconds(now: pastTarget) == 0)
    #expect(deadline.remainingSeconds(now: pastTarget) == 0.0)
  }

  @Test("Positive timeouts, Int32.max + 1 ns boundary, and far-future instants clamp to Int32.max")
  func clampingToInt32Max() {
    let base = ContinuousClock.now
    let expectedMaxSeconds = Double(Int32.max) / 1_000.0

    let maxInt32Deadline = MainLoopDeadline(timeoutMilliseconds: Int32.max, now: base)
    #expect(maxInt32Deadline.remainingMilliseconds(now: base) == Int32.max)
    #expect(maxInt32Deadline.remainingSeconds(now: base) == expectedMaxSeconds)

    // Int32.max ms + 1 ns boundary must clamp cleanly to Int32.max without overflow.
    let maxPlusOneNano = MainLoopDeadline.until(
      base.advanced(by: .milliseconds(Int64(Int32.max)) + .nanoseconds(1))
    )
    #expect(maxPlusOneNano.remainingMilliseconds(now: base) == Int32.max)
    #expect(maxPlusOneNano.remainingSeconds(now: base) == expectedMaxSeconds)

    let overMaxInt64 = MainLoopDeadline(
      timeoutMilliseconds: Int64(Int32.max) + 500_000,
      now: base
    )
    #expect(overMaxInt64 == maxInt32Deadline)
    #expect(overMaxInt64.remainingMilliseconds(now: base) == Int32.max)

    let overMaxDuration = MainLoopDeadline(duration: .seconds(10_000_000), now: base)
    #expect(overMaxDuration == maxInt32Deadline)
    #expect(overMaxDuration.remainingMilliseconds(now: base) == Int32.max)

    let farFuture = MainLoopDeadline.until(base.advanced(by: .seconds(100_000_000)))
    #expect(farFuture.remainingMilliseconds(now: base) == Int32.max)
    #expect(farFuture.remainingSeconds(now: base) == expectedMaxSeconds)
  }

  @Test("earliest picks the shortest monotonic deadline")
  func earliestSelection() {
    let base = ContinuousClock.now
    let d5 = MainLoopDeadline(timeoutMilliseconds: Int32(5), now: base)
    let d20 = MainLoopDeadline(timeoutMilliseconds: Int32(20), now: base)

    #expect(MainLoopDeadline.earliest(.indefinite, d20) == d20)
    #expect(MainLoopDeadline.earliest(d20, .indefinite) == d20)
    #expect(MainLoopDeadline.earliest(.indefinite, .indefinite) == .indefinite)
    #expect(MainLoopDeadline.earliest(d5, d20) == d5)
    #expect(MainLoopDeadline.earliest(d20, d5) == d5)
    #expect(MainLoopDeadline.earliest(d5, .immediate) == .immediate)
    #expect(MainLoopDeadline.earliest(.immediate, .indefinite) == .immediate)
  }

  @Test("classifyWaitOutcome prioritizes wake reasons and classifies immediate, expired, and early")
  func waitOutcomeClassification() {
    let base = ContinuousClock.now
    let deadline = MainLoopDeadline(timeoutMilliseconds: Int32(50), now: base)
    let beforeExpiry = base.advanced(by: .milliseconds(10))
    let afterExpiry = base.advanced(by: .milliseconds(60))

    #expect(
      deadline.classifyWaitOutcome(reasons: [.display], now: afterExpiry) == .signaled([.display])
    )
    #expect(
      deadline.classifyWaitOutcome(reasons: [.command, .retirement], now: beforeExpiry)
        == .signaled([.command, .retirement])
    )
    #expect(deadline.classifyWaitOutcome(reasons: [], now: afterExpiry) == .timedOut)
    #expect(deadline.classifyWaitOutcome(reasons: [], now: beforeExpiry) == .mainQueueServiced)
    #expect(
      MainLoopDeadline.indefinite.classifyWaitOutcome(reasons: [], now: afterExpiry)
        == .mainQueueServiced
    )
    #expect(MainLoopDeadline.immediate.classifyWaitOutcome(reasons: [], now: base) == .timedOut)
    #expect(
      MainLoopDeadline.immediate.classifyWaitOutcome(reasons: [.command], now: base)
        == .signaled([.command])
    )
  }
}
