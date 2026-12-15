internal import SerenaCore
internal import SerenaHostSPI

/// SDL timestamps are sampled only by incoming events; no timer or async callback owns contact.
/// A stale contact can end and a fresh one begin in the same transition, in that order.
internal enum SDL3ScrollMachine: PureStateMachine {
  struct State: Sendable {
    fileprivate(set) var fingers: [TouchFingerKey: UInt64] = [:]
    fileprivate(set) var lastPreciseNS: UInt64?
    var hasContact: Bool { fingers.count >= 2 }

    fileprivate mutating func prune(at time: UInt64) -> Effects<ScrollInputPhase> {
      guard time > 0, !fingers.isEmpty else { return .none }
      let wasActive = hasContact
      let timeout = SDL3EventTranslator.staleTouchFingerTimeoutNS
      for (key, seen) in fingers where seen > 0 && time >= seen && time - seen > timeout {
        fingers.removeValue(forKey: key)
      }
      return wasActive && !hasContact ? .one(.cancelled) : .none
    }

    fileprivate mutating func wheelPhase(delta: SIMD2<Float>, at time: UInt64) -> ScrollInputPhase {
      guard delta != .zero else { return .discrete }
      if hasContact || delta.x.rounded() != delta.x || delta.y.rounded() != delta.y {
        if time > 0 {
          lastPreciseNS = time
          if hasContact {
            // Mutate timestamps without retaining a snapshot of the dictionary's keys.
            var index = fingers.startIndex
            while index != fingers.endIndex {
              fingers.values[index] = time
              fingers.formIndex(after: &index)
            }
          }
        }
        return .changed
      }
      guard let lastPreciseNS, time >= lastPreciseNS,
        time - lastPreciseNS <= SDL3EventTranslator.preciseGestureWindowNS
      else { return .discrete }
      return .changed
    }
  }

  enum Event: Sendable {
    case wheel(SIMD2<Float>, timestampNS: UInt64)
    case finger(TouchFingerKey, SDL3FingerPhase, timestampNS: UInt64)
    case cancel
  }

  static func step(state: inout State, event: Event) -> Effects<ScrollInputPhase> {
    switch event {
    case .wheel(let delta, let time):
      var effects = state.prune(at: time)
      effects.append(state.wheelPhase(delta: delta, at: time))
      return effects
    case .finger(let key, let phase, let time):
      var effects = state.prune(at: time)
      let wasActive = state.hasContact
      switch phase {
      case .down:
        if state.fingers.count < SDL3EventTranslator.maxTrackedTouchFingers
          || state.fingers[key] != nil
        {
          state.fingers[key] = time
        }
        if !wasActive && state.hasContact { effects.append(.began) }
      case .up, .canceled:
        state.fingers.removeValue(forKey: key)
        if wasActive && !state.hasContact {
          effects.append(phase == .canceled ? .cancelled : .ended)
        }
      }
      return effects
    case .cancel:
      let wasActive = state.hasContact
      state.fingers.removeAll(keepingCapacity: true)
      state.lastPreciseNS = nil
      return wasActive ? .one(.cancelled) : .none
    }
  }
}
