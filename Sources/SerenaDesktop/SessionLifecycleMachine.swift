internal import SerenaCore

/// One outstanding lifecycle transaction at a time. App and render lanes for active siblings
/// continue to run during every dynamic transaction. A late reply cannot advance another slot.
internal enum SessionLifecycleMachine: StateMachine {
  enum Phase: Sendable { case startup, active }

  enum State: Sendable, Equatable {
    case idle
    case resolvingApp(Attempt)
    case available(Phase)
    case openingSlot(Phase, Attempt)
    case bootstrappingSlot(Phase, Attempt)
    case startingServices(Attempt)
    case drainingSlot(Phase, Attempt)
    case tearingDown(Attempt)
    case finished

    var isLive: Bool {
      switch self {
      case .available(.active), .openingSlot(.active, _), .bootstrappingSlot(.active, _),
        .drainingSlot(.active, _):
        true
      default: false
      }
    }
  }

  enum Event: Sendable {
    case launch
    case resolved(Attempt)
    case open
    case opened(Attempt)
    case bootstrapped(Attempt)
    case startServices
    case started(Attempt)
    case drain
    case drained(Attempt)
    case stop
    case stopped(Attempt)
  }

  enum Effect: Sendable, Equatable {
    case resolve(Attempt)
    case prepare
    case open(Attempt)
    case bootstrap(Attempt)
    case activate(Phase)
    case startServices(Attempt)
    case ready
    case drain(Attempt)
    case finalize
    case teardown(Attempt)
    case finish
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.idle, .launch):
      state = .resolvingApp(sequence.next())
      return .one(.resolve(sequence.current))
    case (.resolvingApp(let expected), .resolved(let reply)) where reply == expected:
      state = .available(.startup)
      return .one(.prepare)
    case (.available(let phase), .open):
      state = .openingSlot(phase, sequence.next())
      return .one(.open(sequence.current))
    case (.openingSlot(let phase, let expected), .opened(let reply)) where reply == expected:
      state = .bootstrappingSlot(phase, sequence.next())
      return .one(.bootstrap(sequence.current))
    case (.bootstrappingSlot(let phase, let expected), .bootstrapped(let reply))
    where reply == expected:
      state = .available(phase)
      return .one(.activate(phase))
    case (.available(.startup), .startServices):
      state = .startingServices(sequence.next())
      return .one(.startServices(sequence.current))
    case (.startingServices(let expected), .started(let reply)) where reply == expected:
      state = .available(.active)
      return .one(.ready)
    case (.available(let phase), .drain):
      state = .drainingSlot(phase, sequence.next())
      return .one(.drain(sequence.current))
    case (.drainingSlot(let phase, let expected), .drained(let reply)) where reply == expected:
      state = .available(phase)
      return .one(.finalize)
    case (.available, .stop):
      state = .tearingDown(sequence.next())
      return .one(.teardown(sequence.current))
    case (.tearingDown(let expected), .stopped(let reply)) where reply == expected:
      state = .finished
      return .one(.finish)
    default:
      return .none
    }
  }
}
