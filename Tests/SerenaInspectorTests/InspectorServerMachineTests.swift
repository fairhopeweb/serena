import SerenaCore
import Testing

@testable import SerenaInspector

@Suite("InspectorServerMachine Lifecycle & Attempt Fencing")
struct InspectorServerMachineTests {
  @Test("Start -> bindSucceeded -> shutdown -> restart increments Attempt monotonically")
  func startBindShutdownAndRestart() {
    var state: InspectorServerMachine.State = .idle
    var seq = AttemptSequence()

    #expect(
      InspectorServerMachine.step(state: &state, sequence: &seq, event: .start)
        == .one(.beginBind(Attempt(rawValue: 1)))
    )
    #expect(state == .starting(Attempt(rawValue: 1)))
    #expect(!state.isAcceptingConnections && !state.isListening)

    // Duplicate start while starting is ignored.
    #expect(InspectorServerMachine.step(state: &state, sequence: &seq, event: .start) == .none)

    // Stale bindSucceeded from a mismatched attempt closes the stale channel without transitioning.
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .bindSucceeded(attempt: Attempt(rawValue: 99))
      ) == .one(.closeStaleChannel(Attempt(rawValue: 99)))
    )
    #expect(state == .starting(Attempt(rawValue: 1)))

    // Matching bindSucceeded transitions to .listening(1).
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .bindSucceeded(attempt: Attempt(rawValue: 1))
      ) == .one(.publishAddress(Attempt(rawValue: 1)))
    )
    #expect(state == .listening(Attempt(rawValue: 1)))
    #expect(state.isListening && state.isAcceptingConnections)

    let active = Attempt(rawValue: 1)
    let stale = Attempt(rawValue: 99)
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .shutdownRequested(attempt: stale)
      ) == .none
    )
    #expect(state == .listening(active))
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .shutdownRequested(attempt: active)
      ) == .one(.beginShutdown(active))
    )
    #expect(state == .stopping(active) && !state.isAcceptingConnections)
    #expect(InspectorServerMachine.step(state: &state, sequence: &seq, event: .start) == .none)
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .shutdownCompleted(attempt: stale)
      ) == .none
    )
    #expect(state == .stopping(active))
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .shutdownCompleted(attempt: active)
      ) == .one(.completeShutdown(active))
    )
    #expect(state == .stopped && !state.isListening && !state.isAcceptingConnections)

    // Restart from .stopped yields Attempt(2).
    #expect(
      InspectorServerMachine.step(state: &state, sequence: &seq, event: .start)
        == .one(.beginBind(Attempt(rawValue: 2)))
    )
    #expect(state == .starting(Attempt(rawValue: 2)))
  }

  @Test("Bind failure fences stale attempts and transitions cleanly to .stopped")
  func bindFailureAndStaleFencing() {
    var state: InspectorServerMachine.State = .idle
    var seq = AttemptSequence()

    _ = InspectorServerMachine.step(state: &state, sequence: &seq, event: .start)
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .bindFailed(attempt: Attempt(rawValue: 42))
      ) == .none
    )
    #expect(state == .starting(Attempt(rawValue: 1)))

    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .bindFailed(attempt: Attempt(rawValue: 1))
      ) == .one(.publishBindFailure(Attempt(rawValue: 1)))
    )
    #expect(state == .stopped)

    // Late bindSucceeded after stop closes the stale channel.
    #expect(
      InspectorServerMachine.step(
        state: &state, sequence: &seq, event: .bindSucceeded(attempt: Attempt(rawValue: 1))
      ) == .one(.closeStaleChannel(Attempt(rawValue: 1)))
    )
    #expect(state == .stopped)
  }

  @Test("A late shutdown cannot claim an idle server")
  func shutdownFromIdle() {
    var machine = StateMachineRunner<InspectorServerMachine>(initialState: .idle)
    let stale = Attempt(rawValue: 1)
    #expect(machine.send(.shutdownRequested(attempt: stale)) == .none)
    #expect(machine.send(.shutdownCompleted(attempt: stale)) == .none)
    #expect(machine.state == .idle)
  }

  @Test("Client rejects out-of-order completions and refuses writes after shutdown")
  func clientTransitions() {
    var machine = StateMachineRunner<InspectorClientMachine>(initialState: .ready)
    let first = Attempt(rawValue: 1)
    let second = Attempt(rawValue: 2)
    #expect(machine.send(.reserve) == .one(.enqueue(first)))
    #expect(machine.send(.send(first)) == .one(.write(first)))
    #expect(machine.send(.reserve) == .one(.enqueue(second)))
    #expect(machine.send(.send(second)) == .none)
    #expect(machine.send(.reply(second)) == .none)
    #expect(machine.state == .awaitingReply(first))
    #expect(machine.send(.reply(first)) == .one(.resolve(first)))
    #expect(machine.send(.send(second)) == .one(.write(second)))
    #expect(machine.send(.close) == .one(.beginClose))
    #expect(machine.send(.reply(second)) == .none)
    #expect(machine.send(.close) == .none)
    #expect(machine.send(.reserve) == .none)
    #expect(machine.state == .closing)
    #expect(machine.send(.terminated) == .one(.finishClose))
    #expect(machine.send(.terminated) == .none)
    #expect(machine.send(.reserve) == .none)
    #expect(machine.state == .closed)
  }
}
