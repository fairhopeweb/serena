import SerenaCore
import Testing

private enum SampleTimerMachine: StateMachine {
  enum State: BitwiseCopyable, Sendable, Equatable {
    case idle
    case armed(Attempt)
    case fired(Attempt)
  }

  enum Event: Sendable, Equatable {
    case arm
    case timerFired(Attempt)
    case reset
  }

  enum Effect: Sendable, Equatable {
    case scheduleTimer(Attempt)
    case cancelTimer(Attempt)
    case notifyFired(Attempt)
  }

  static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .arm):
      let attempt = sequence.next()
      state = .armed(attempt)
      return .one(.scheduleTimer(attempt))
    case (.armed(let old), .arm):
      let next = sequence.next()
      state = .armed(next)
      return .two(.cancelTimer(old), .scheduleTimer(next))
    case (.armed(let active), .timerFired(let token)) where token == active:
      state = .fired(active)
      return .one(.notifyFired(active))
    case (.armed(let active), .reset):
      state = .idle
      return .one(.cancelTimer(active))
    case (.fired, .reset):
      state = .idle
      return .none
    default:
      return .none
    }
  }
}

private enum SampleTreeMachine: PureStateMachine {
  static func step(state: inout [Int], event: Int) -> Effects<Int> {
    state.append(event)
    switch event {
    case 0: return .four(1, 2, 3, 4)
    case 1: return .three(5, 6, 7)
    case 2: return .two(8, 9)
    case 5: return .one(10)
    default: return .none
    }
  }
}

@Suite("StateMachineRunner")
struct StateMachineRunnerTests {
  @Test("Pure steps work directly and through a runner without advancing attempts")
  func pureStep() {
    var state: [Int] = []
    let effects = SampleTreeMachine.step(state: &state, event: 0)
    #expect(state == [0])
    #expect(effects == .four(1, 2, 3, 4))

    var runner = StateMachineRunner<SampleTreeMachine>(initialState: [], startingAttempt: 42)
    let result = runner.send(0)
    #expect(runner.state == state)
    #expect(result == effects)
    #expect(runner.attempts.current == Attempt(rawValue: 42))
  }

  @Test("Drain handles follow-ups in FIFO order even when a batch spills")
  func followUps() {
    var runner = StateMachineRunner<SampleTreeMachine>(initialState: [])
    var seen: [Int] = []
    runner.drain(0) { effect in
      seen.append(effect)
      return effect == 10 ? nil : effect
    }
    #expect(seen == Array(1...10))
    #expect(runner.state == Array(0...9))
  }

  @Test("Throwing while draining preserves applied transitions and drops pending events")
  func interruptedDrain() {
    enum Stop: Error { case now }
    var runner = StateMachineRunner<SampleTreeMachine>(initialState: [])
    var seen: [Int] = []
    #expect(throws: Stop.now) {
      try runner.drain(0) { effect throws(Stop) in
        seen.append(effect)
        if effect == 6 { throw .now }
        return effect
      }
    }
    #expect(seen == Array(1...6))
    #expect(runner.state == [0, 1])
  }

  @Test("Append stores four effects inline before spilling and preserves emission order")
  func inlineCapacity() {
    let expected: [Effects<Int>] = [
      .none, .one(1), .two(1, 2), .three(1, 2, 3), .four(1, 2, 3, 4),
      .many([1, 2, 3, 4, 5]), .many([1, 2, 3, 4, 5, 6]),
    ]
    var effects: Effects<Int> = .none
    for (count, storage) in expected.enumerated() {
      if count > 0 { effects.append(count) }
      #expect(effects == storage)
      #expect(effects.count == count)
      #expect(effects.isEmpty == (count == 0))
      var seen: [Int] = []
      effects.forEachEffect { seen.append($0) }
      #expect(seen == Array(1..<(count + 1)))
    }
  }

  @Test("send advances state, increments attempts, and fences stale tokens")
  func sendAndAttemptFencing() {
    var runner = StateMachineRunner<SampleTimerMachine>(initialState: .idle)
    #expect(runner.state == .idle)
    #expect(runner.attempts.current == Attempt(rawValue: 0))

    let first = runner.send(.arm)
    #expect(runner.state == .armed(Attempt(rawValue: 1)))
    #expect(first == .one(.scheduleTimer(Attempt(rawValue: 1))))

    let rearm = runner.send(.arm)
    #expect(runner.state == .armed(Attempt(rawValue: 2)))
    #expect(rearm == .two(.cancelTimer(Attempt(rawValue: 1)), .scheduleTimer(Attempt(rawValue: 2))))

    // Stale token is ignored cleanly.
    let stale = runner.send(.timerFired(Attempt(rawValue: 1)))
    #expect(stale.isEmpty)
    #expect(runner.state == .armed(Attempt(rawValue: 2)))

    var drained: [SampleTimerMachine.Effect] = []
    runner.send(.timerFired(Attempt(rawValue: 2))) { effect in
      drained.append(effect)
    }
    #expect(drained == [.notifyFired(Attempt(rawValue: 2))])
    #expect(runner.state == .fired(Attempt(rawValue: 2)))

    let resetEffects = runner.send(.reset)
    #expect(resetEffects.isEmpty)
    #expect(runner.state == .idle)
  }

  @Test("nextAttempt advances sequence monotonically and supports startingAttempt + Equatable")
  func nextAttemptAndEquatable() {
    var runner = StateMachineRunner<SampleTimerMachine>(
      initialState: .idle,
      startingAttempt: 10
    )
    #expect(runner.attempts.current == Attempt(rawValue: 10))
    #expect(runner.nextAttempt() == Attempt(rawValue: 11))
    #expect(runner.attempts.current == Attempt(rawValue: 11))

    let copy = runner
    #expect(copy == runner)
    _ = runner.send(.arm)
    #expect(copy != runner)
    #expect(runner.state == .armed(Attempt(rawValue: 12)))
  }
}
