internal import SerenaCore

/// A mutation supersedes both an outstanding timer and any snapshot being written. Only the
/// matching writer may mark the store clean; failed snapshots remain available for a retry.
internal enum AppStorageFlushMachine: StateMachine {
  enum State: Sendable, Equatable {
    case clean
    case dirty
    case scheduled(Attempt)
    case writing(Attempt)
  }

  enum Event: Sendable {
    case changed(debounced: Bool)
    case flush(timer: Attempt?)
    case finished(Attempt, persisted: Bool)
  }

  enum Effect: Sendable, Equatable {
    case schedule(Attempt)
    case write(Attempt)
  }

  static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .changed(let debounced):
      guard debounced else {
        state = .dirty
        return .none
      }
      let attempt = sequence.next()
      state = .scheduled(attempt)
      return .one(.schedule(attempt))
    case .flush(let timer):
      switch state {
      case .scheduled(let current):
        guard timer == nil || timer == current else { return .none }
      case .dirty:
        guard timer == nil else { return .none }
      case .clean, .writing:
        return .none
      }
      let attempt = sequence.next()
      state = .writing(attempt)
      return .one(.write(attempt))
    case .finished(let attempt, let persisted):
      if state == .writing(attempt) { state = persisted ? .clean : .dirty }
      return .none
    }
  }
}
