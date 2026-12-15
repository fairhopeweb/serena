package import SerenaCore

/// The hit and native edge state are sampled once. A zero-delta mayBegin can establish a
/// candidate before AppKit knows the axis. Momentum can start after a separate contact end.
package enum NativeScrollLatch: PureStateMachine {
  package struct Edges: OptionSet, Sendable {
    package let rawValue: UInt8
    package init(rawValue: UInt8) { self.rawValue = rawValue }
    package static let left = Edges(rawValue: 1)
    package static let right = Edges(rawValue: 2)
    package static let top = Edges(rawValue: 4)
    package static let bottom = Edges(rawValue: 8)
  }

  package enum Owner: Sendable, Equatable {
    case child, parent
    case undecided(Edges)
  }

  package struct State: Sendable {
    fileprivate var owner: Owner?
    fileprivate var mayBegin = false
    package init() {}

    package func needsHit(_ event: MacScrollSample) -> Bool {
      if event.momentumPhase != 0 { return owner == nil }
      switch MacScrollPhase(rawValue: event.phase) {
      case .some(.none), .mayBegin: return true
      case .began: return !mayBegin
      default: return owner == nil
      }
    }
  }

  package struct Event: Sendable {
    let sample: MacScrollSample
    let hit: Owner
    package init(sample: MacScrollSample, hit: Owner) {
      self.sample = sample
      self.hit = hit
    }
  }

  package static func step(state: inout State, event: Event) -> Effects<Owner> {
    let sample = event.sample
    let phase = MacScrollPhase(rawValue: sample.phase) ?? .none
    let momentum = MacScrollMomentumPhase(rawValue: sample.momentumPhase) ?? .none
    let discrete = phase == .none && momentum == .none
    var owner = state.needsHit(sample) ? event.hit : (state.owner ?? event.hit)
    if case .undecided(let edges) = owner {
      let dx = sample.deltaX
      let dy = sample.deltaY
      if edges.isEmpty {
        owner = .child
      } else if dx != 0 || dy != 0 {
        let direction: Edges =
          abs(dx) > abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .top : .bottom)
        owner = edges.contains(direction) ? .parent : .child
      }
    }
    if discrete || phase == .cancelled || momentum == .ended || momentum == .cancelled {
      state = State()
    } else {
      state.owner = owner
      state.mayBegin = phase == .mayBegin
    }
    return .one(owner)
  }
}
