internal import SerenaCore
internal import SerenaHostSPI

/// SDL can clear the preedit before delivering a commit. Preserve the origin across that
/// clear, but a fresh physical keystroke after a cancelled composition starts ordinary typing.
internal enum SDL3PreeditMachine: PureStateMachine {
  enum State: Sendable {
    case idle, marked, cleared
  }

  enum Event: Sendable {
    case mark, clear, keyDown, reset
    case input(String)
  }

  static func step(state: inout State, event: Event) -> Effects<IMEHostEvent> {
    switch event {
    case .mark:
      state = .marked
    case .clear:
      if state == .marked { state = .cleared }
    case .keyDown:
      if state == .cleared { state = .idle }
    case .reset:
      state = .idle
    case .input(let text):
      let composed = state != .idle
      state = .idle
      return .one(.commit(text, isIMECommit: composed))
    }
    return .none
  }
}
