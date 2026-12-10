import SerenaCore
import Synchronization
import Testing

@Suite("SerenaCore")
struct SerenaCoreTests {
  @Test("Live<Float> coalesces equal values, rejects NaN, and normalizes -0.0")
  func liveFloatCoalescing() {
    let live = Live<Float>(0.0)
    #expect(live.value == 0.0)
    #expect(live.version == 1)

    #expect(live.set(-0.0) == false)
    #expect(live.version == 1)

    #expect(live.set(.nan) == false)
    #expect(live.value == 0.0)

    #expect(live.set(42.5) == true)
    #expect(live.value == 42.5)
    #expect(live.version == 2)

    #expect(live.set(42.5) == false)
    #expect(live.version == 2)
  }

  @Test("Live<Color> publishes coherent 128-bit RGBA values lock-free")
  func liveColorAtomic128() {
    let live = Live<Color>(.black)
    let target = Color(red: 0.25, green: 0.5, blue: 0.75, alpha: 1.0)
    #expect(live.set(target) == true)
    #expect(live.value == target)
    #expect(live.set(target) == false)
  }

  @Test("Explicit StateMachine enforces Attempt fencing and zero-heap Effects")
  func stateMachineAttemptFencing() {
    enum HoverState: Sendable, Equatable {
      case idle
      case waiting(attempt: Attempt, due: Double)
      case open
    }
    enum HoverEvent: Sendable {
      case enter(now: Double)
      case leave
      case due(attempt: Attempt, now: Double)
    }
    enum HoverEffect: Sendable, Equatable {
      case wakeAt(Double)
    }
    struct HoverMachine: StateMachine {
      static func step(
        state: inout HoverState,
        sequence: inout AttemptSequence,
        event: HoverEvent
      ) -> Effects<HoverEffect> {
        switch (state, event) {
        case (.idle, .enter(let now)):
          let attempt = sequence.next()
          let due = now + 0.4
          state = .waiting(attempt: attempt, due: due)
          return .one(.wakeAt(due))
        case (.waiting(let expected, let due), .due(let got, let now))
        where expected == got && now >= due:
          state = .open
          return .none
        case (_, .leave):
          state = .idle
          return .none
        default:
          return .none
        }
      }
    }

    var state = HoverState.idle
    var seq = AttemptSequence()

    let e1 = HoverMachine.step(state: &state, sequence: &seq, event: .enter(now: 1.0))
    let firstAttempt = seq.current
    #expect(e1 == .one(.wakeAt(1.4)))

    _ = HoverMachine.step(state: &state, sequence: &seq, event: .leave)
    let e2 = HoverMachine.step(state: &state, sequence: &seq, event: .enter(now: 1.1))
    #expect(e2 == .one(.wakeAt(1.5)))

    // Stale attempt from the first hover must be ignored cleanly.
    let stale = HoverMachine.step(
      state: &state,
      sequence: &seq,
      event: .due(attempt: firstAttempt, now: 1.6)
    )
    #expect(stale.isEmpty)
    #expect(state == .waiting(attempt: seq.current, due: 1.5))

    let valid = HoverMachine.step(
      state: &state,
      sequence: &seq,
      event: .due(attempt: seq.current, now: 1.5)
    )
    #expect(valid.isEmpty)
    #expect(state == .open)
  }

  @Test("VirtualClock wakes sleeping tasks deterministically in deadline order")
  func virtualClockDeterminism() async throws {
    let clock = VirtualClock()
    let start = clock.now
    let order = Mutex("")

    let t1 = Task {
      try await clock.sleep(until: start.advanced(by: .milliseconds(200)))
      order.withLock { $0.append("B") }
    }
    let t2 = Task {
      try await clock.sleep(until: start.advanced(by: .milliseconds(100)))
      order.withLock { $0.append("A") }
    }

    await clock.waitForWaiters(count: 2)
    #expect(clock.waiterCount == 2)

    clock.advance(by: .milliseconds(100))
    try await t2.value
    #expect(order.withLock { $0 } == "A")

    clock.advance(by: .milliseconds(100))
    try await t1.value
    #expect(order.withLock { $0 } == "AB")
    #expect(clock.now.seconds == 0.2)
  }

  @Test("Color stays 16-byte premultiplied RGBA with safe opacity(_:) and 13 named sRGB hues")
  func colorOpacityAndNamedPalette() {
    #expect(MemoryLayout<Color>.size == 16)
    #expect(MemoryLayout<Color>.stride == 16)

    let base = Color(red: 0.8, green: 0.4, blue: 0.2, alpha: 1.0)
    let half = base.opacity(0.5)
    #expect(half == base.scaledOpacity(by: 0.5))
    #expect(abs(half.red - 0.4) < 1e-6)
    #expect(abs(half.green - 0.2) < 1e-6)
    #expect(abs(half.blue - 0.1) < 1e-6)
    #expect(abs(half.alpha - 0.5) < 1e-6)

    let quarter = half.opacity(0.5)
    #expect(abs(quarter.red - 0.2) < 1e-6)
    #expect(abs(quarter.alpha - 0.25) < 1e-6)

    #expect(base.opacity(-1.5) == Color(red: 0, green: 0, blue: 0, alpha: 0))
    #expect(base.opacity(-0.0) == Color(red: 0, green: 0, blue: 0, alpha: 0))
    #expect(base.opacity(2.5) == base)
    #expect(base.opacity(.nan) == base)
    #expect(base.opacity(.infinity) == base)
    #expect(base.opacity(-.infinity) == base)

    let palette: [Color] = [
      .red, .orange, .yellow, .green, .mint, .teal, .cyan,
      .blue, .indigo, .purple, .pink, .brown, .gray,
    ]
    #expect(palette.count == 13)
    #expect(Set(palette).count == 13)
    for color in palette {
      #expect(color.red.isFinite && color.red >= 0 && color.red <= 1)
      #expect(color.green.isFinite && color.green >= 0 && color.green <= 1)
      #expect(color.blue.isFinite && color.blue >= 0 && color.blue <= 1)
      #expect(color.alpha == 1.0)
    }
  }
}
