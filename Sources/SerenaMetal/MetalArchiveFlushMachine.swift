internal import SerenaCore

/// The archive lane serializes writers. A miss during publication schedules another batch, so the
/// older writer's completion can neither clear the new batch nor claim it was persisted.
internal enum MetalArchiveFlushMachine: StateMachine {
  enum State: Sendable, Equatable {
    case clean
    case scheduled(Attempt)
    case publishing(Attempt)
    case dirty
  }

  enum Event: Sendable {
    case missedPipeline
    case deferred(Attempt)
    case flush(Attempt?)
    case finished(Attempt, persisted: Bool)
  }

  enum Effect: Sendable, Equatable {
    case schedule(Attempt)
    case publish(Attempt)
  }

  static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .missedPipeline:
      if case .scheduled = state { return .none }
      let attempt = sequence.next()
      state = .scheduled(attempt)
      return .one(.schedule(attempt))
    case .deferred(let timer):
      if state == .scheduled(timer) { state = .dirty }
      return .none
    case .flush(let timer):
      let attempt: Attempt
      switch state {
      case .scheduled(let current) where timer == nil || current == timer:
        attempt = current
      case .dirty where timer == nil:
        attempt = sequence.next()
      default:
        return .none
      }
      state = .publishing(attempt)
      return .one(.publish(attempt))
    case .finished(let attempt, let persisted):
      if state == .publishing(attempt) { state = persisted ? .clean : .dirty }
      return .none
    }
  }
}
