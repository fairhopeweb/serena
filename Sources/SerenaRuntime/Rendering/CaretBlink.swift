internal import SerenaCore

/// A desktop session opts in explicitly. Headless rendering remains solid at every timestamp.
/// The clock runs only while the encoder encounters an insertion point in the mounted scene.
internal enum CaretBlinkMachine: StateMachine {
  enum State: Sendable, Equatable {
    case solid
    case armed
    case blinking(Attempt, visible: Bool)

    var isVisible: Bool {
      if case .blinking(_, let visible) = self { return visible }
      return true
    }
  }

  enum Event: Sendable {
    case configure(enabled: Bool)
    case frame(hasCaret: Bool)
    case tick(Attempt)
  }

  enum Effect: Sendable, Equatable {
    case start(Attempt)
    case stop, present
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (_, .configure(let enabled)):
      let previous = state
      state = enabled ? .armed : .solid
      if case .blinking = previous { return .one(.stop) }
    case (.armed, .frame(true)):
      let attempt = sequence.next()
      state = .blinking(attempt, visible: true)
      return .one(.start(attempt))
    case (.blinking, .frame(false)):
      state = .armed
      return .one(.stop)
    case (.blinking(let active, let visible), .tick(let token)) where active == token:
      state = .blinking(active, visible: !visible)
      return .one(.present)
    default:
      break
    }
    return .none
  }
}

/// One sleeping task per blinking window. A tick requests a single presentation and never
/// contributes to display-link demand. A late callback cannot restart a superseded timer.
@RenderActor
internal final class CaretBlink {
  private var machine = StateMachineRunner<CaretBlinkMachine>(initialState: .solid)
  private var timer: Task<Void, Never>?
  private var wake: (@Sendable () -> Void)?

  var isVisible: Bool { machine.state.isVisible }
  var isRunning: Bool { timer != nil }

  deinit { timer?.cancel() }

  func configure(wake: (@Sendable () -> Void)?) {
    self.wake = wake
    send(.configure(enabled: wake != nil))
  }

  func didEncode(hasCaret: Bool) {
    guard hasCaret || timer != nil else { return }
    send(.frame(hasCaret: hasCaret))
  }

  private func send(_ event: CaretBlinkMachine.Event) {
    let effects = machine.send(event)
    effects.forEachEffect { effect in
      switch effect {
      case .stop:
        timer?.cancel()
        timer = nil
      case .start(let attempt):
        timer = Task { @RenderActor [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.send(.tick(attempt))
          }
        }
      case .present:
        wake?()
      }
    }
  }
}
