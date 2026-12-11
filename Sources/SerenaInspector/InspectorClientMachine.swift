internal import SerenaCore

/// A single connection serializes writes with their replies. Cancelling an in-flight caller
/// releases its continuation but the driver still consumes its reply before writing another line.
internal enum InspectorClientState: Equatable, Sendable {
  case ready
  case awaitingReply(Attempt)
  case closing
  case closed

  var acceptsRequests: Bool {
    switch self {
    case .ready, .awaitingReply: true
    case .closing, .closed: false
    }
  }
}

internal enum InspectorClientMachine: StateMachine {
  enum Event: Sendable {
    case reserve
    case send(Attempt)
    case reply(Attempt)
    case close
    case terminated
  }

  enum Effect: Equatable, Sendable {
    case enqueue(Attempt)
    case write(Attempt)
    case resolve(Attempt)
    case beginClose
    case finishClose
  }

  static func step(
    state: inout InspectorClientState, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .reserve where state.acceptsRequests:
      return .one(.enqueue(sequence.next()))
    case .send(let attempt) where state == .ready:
      state = .awaitingReply(attempt)
      return .one(.write(attempt))
    case .reply(let attempt) where state == .awaitingReply(attempt):
      state = .ready
      return .one(.resolve(attempt))
    case .close where state.acceptsRequests:
      state = .closing
      return .one(.beginClose)
    case .terminated where state != .closed:
      state = .closed
      return .one(.finishClose)
    default:
      return .none
    }
  }
}
