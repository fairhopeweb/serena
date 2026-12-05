import SerenaMotion
import Testing

@Suite("SerenaMotion")
struct SerenaMotionTests {
  @Test("Analytic springs converge across critically damped, underdamped, and overdamped regimes")
  func springRegimes() {
    let regimes: [Spring] = [
      Spring(duration: 0.3, bounce: 0.0),
      Spring(duration: 0.3, bounce: 0.35),
      Spring(duration: 0.3, bounce: -0.35),
    ]

    for spring in regimes {
      let start = spring.sample(from: 0, to: 100, elapsed: 0.0)
      #expect(start.value == 0.0)
      #expect(start.velocity == 0.0)

      let mid = spring.sample(from: 0, to: 100, elapsed: 0.15)
      #expect(mid.value > 20.0)

      let end = spring.sample(from: 0, to: 100, elapsed: 3.0)
      #expect(abs(end.value - 100.0) < 1e-3)
      #expect(abs(end.velocity) < 1e-2)
    }
  }

  @Test("Retargeting preserves exact instantaneous position and velocity without pops")
  func retargetContinuity() {
    var track = ScalarTrack(spring: .snappy, value: 0.0, at: 0.0)
    track.retarget(to: 100.0, at: 0.0)

    let before = track.sample(at: 0.08)
    #expect(before.value > 10.0)
    #expect(before.velocity > 100.0)

    track.retarget(to: 20.0, at: 0.08)
    let immediatelyAfter = track.sample(at: 0.08)
    #expect(abs(immediatelyAfter.value - before.value) < 1e-9)
    #expect(abs(immediatelyAfter.velocity - before.velocity) < 1e-9)

    // Positive initial velocity causes brief smooth carry-through before turning back to 20.
    let tinyStep = track.sample(at: 0.082)
    #expect(tinyStep.value > before.value)
    #expect(track.isSettled(at: 3.0))
  }
}
