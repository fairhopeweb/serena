internal import SerenaCore
private import SerenaHostSPI
private import Synchronization

#if os(macOS)
  private import SerenaMacWindow
#endif

/// The same event pump samples primary and peer windows. A bounded wait during a fade
/// also works when the platform event loop is not advancing AppKit animation timers.
internal enum SDL3OverlayFade: StateMachine {
  enum State: Sendable {
    case idle
    case running(Attempt, start: ContinuousClock.Instant, from: Float, to: Float)

    var attempt: Attempt? {
      if case .running(let token, _, _, _) = self { return token }
      return nil
    }
  }

  enum Event: Sendable {
    case start(from: Float, to: Float, animated: Bool, at: ContinuousClock.Instant)
    case sample(Attempt, ContinuousClock.Instant)
    case cancel
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Float> {
    switch event {
    case .start(let from, let to, let animated, let now):
      guard animated, from != to else {
        state = .idle
        return .one(to)
      }
      state = .running(sequence.next(), start: now, from: from, to: to)
      return .none
    case .sample(let token, let now):
      guard case .running(let active, let start, let from, let to) = state, active == token
      else { return .none }
      let elapsed = start.duration(to: now)
      if elapsed >= .milliseconds(180) {
        state = .idle
        return .one(to)
      }
      let progress = Float(max(0, elapsed / .milliseconds(180)))
      let fraction = progress * progress * (3 - 2 * progress)
      return .one(from + (to - from) * fraction)
    case .cancel:
      state = .idle
      return .none
    }
  }
}

extension SDL3WindowHost {
  package var hasActiveOverlayFade: Bool {
    state.withLock { $0.fade.state.attempt != nil }
  }

  package func setOverlayAlpha(_ alpha: Float, animated: Bool) {
    guard let lease = beginEventPump() else { return }
    defer { endEventPump() }
    let target = alpha.isFinite ? min(max(alpha, 0), 1) : 1
    let effect = state.withLock { current -> Float? in
      guard let initial = current.windowState.overlaySpec?.alpha else { return nil }
      return current.advanceFade(.start(from: initial, to: target, animated: animated, at: .now))
    }
    if let effect { applyOpacity(effect, lease) }
    if animated { wakeShared.wake() }
  }

  internal func sampleOverlayFade(_ lease: ActiveLease) {
    let effect = state.withLock { current -> Float? in
      guard let token = current.fade.state.attempt else { return nil }
      return current.advanceFade(.sample(token, .now))
    }
    if let effect { applyOpacity(effect, lease) }
  }

  private func applyOpacity(_ opacity: Float, _ lease: ActiveLease) {
    #if os(macOS)
      if let panel = lease.nsWindow {
        MacOverlayPanel.setAlpha(opacity, on: panel)
        return
      }
    #endif
    lease.driver.setOpacity(opacity, for: lease.window)
  }
}

extension SDL3WindowHost.InternalState {
  fileprivate mutating func advanceFade(_ event: SDL3OverlayFade.Event) -> Float? {
    guard !closeRequested, case .one(let value) = fade.send(event) else { return nil }
    windowState.overlaySpec?.alpha = value
    return value
  }
}
