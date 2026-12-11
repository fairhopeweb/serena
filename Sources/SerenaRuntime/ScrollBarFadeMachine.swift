package import SerenaCore

/// Axis for an overlay scrollbar thumb computed by `RenderPipeline.computeScrollBarThumb`.
@frozen
package enum ScrollBarAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case vertical = 0
  case horizontal = 1
}

/// Lifecycle phase of a 120 Hz GPU overlay scrollbar indicator.
@frozen
package enum ScrollBarOverlayPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case hidden = 0
  case fadingIn = 1
  case visible = 2
  case holding = 3
  case fadingOut = 4
}

/// Per-container overlay scrollbar fade snapshot exposed by `RenderPipeline`.
@frozen
package struct ScrollBarOverlayState: BitwiseCopyable, Sendable, Equatable {
  package static let fadeInDuration: Double = 0.08
  package static let holdDuration: Double = 0.75
  package static let fadeOutDuration: Double = 0.30

  package var opacity: Float = 0.0
  package var lastActiveTimestamp: Double = 0.0
  package var phase: ScrollBarOverlayPhase = .hidden

  package init(
    opacity: Float = 0.0,
    lastActiveTimestamp: Double = 0.0,
    phase: ScrollBarOverlayPhase = .hidden
  ) {
    self.opacity = opacity
    self.lastActiveTimestamp = lastActiveTimestamp
    self.phase = phase
  }
}

/// Synchronous overlay scrollbar fade-in, active visibility, post-scroll hold, and cubic fade-out.
package enum ScrollBarFadeMachine: PureStateMachine {
  package enum Mode: BitwiseCopyable, Sendable, Equatable {
    case hidden
    case fadingIn(
      startTime: Double,
      startOpacity: Float,
      opacity: Float,
      needsSync: Bool
    )
    case visible
    case holding(startTime: Double)
    case fadingOut(startTime: Double, startOpacity: Float, opacity: Float)
  }

  package struct State: BitwiseCopyable, Sendable, Equatable {
    package var mode: Mode = .hidden
    package var lastActiveTimestamp: Double = 0.0

    package init(mode: Mode = .hidden, lastActiveTimestamp: Double = 0.0) {
      self.mode = mode
      self.lastActiveTimestamp = lastActiveTimestamp
    }

    package var phase: ScrollBarOverlayPhase {
      switch mode {
      case .hidden: .hidden
      case .fadingIn: .fadingIn
      case .visible: .visible
      case .holding: .holding
      case .fadingOut: .fadingOut
      }
    }

    package var opacity: Float {
      switch mode {
      case .hidden: 0.0
      case .fadingIn(_, _, let opacity, _): opacity
      case .visible, .holding: 1.0
      case .fadingOut(_, _, let opacity): opacity
      }
    }

    package var isHidden: Bool {
      if case .hidden = mode { return true }
      return false
    }

    package var needsAnimationTick: Bool {
      switch mode {
      case .fadingIn, .holding, .fadingOut: true
      case .hidden, .visible: false
      }
    }

    package var overlayState: ScrollBarOverlayState? {
      guard !isHidden else { return nil }
      return ScrollBarOverlayState(
        opacity: opacity,
        lastActiveTimestamp: lastActiveTimestamp,
        phase: phase
      )
    }
  }

  package enum Event: Sendable, Equatable {
    case activity(timestamp: Double?, fallbackTimestamp: Double)
    case settled(timestamp: Double, isScrollActive: Bool)
    case tick(now: Double, isScrollActive: Bool)
    case reset
  }

  package enum Effect: Sendable, Equatable {
    case scheduleFrame
    case becameVisible
    case becameHidden
  }

  package static func step(
    state: inout State,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .activity(let timestamp, let fallback):
      return stepActivity(
        state: &state, timestamp: timestamp, fallback: fallback
      )
    case .settled(let timestamp, let isScrollActive):
      return stepSettled(
        state: &state, timestamp: timestamp, isScrollActive: isScrollActive
      )
    case .tick(let now, let isScrollActive):
      return stepTick(
        state: &state, now: now, isScrollActive: isScrollActive
      )
    case .reset:
      let wasVisible = !state.isHidden
      state = State()
      return wasVisible ? .one(.becameHidden) : .none
    }
  }

  private static func stepActivity(
    state: inout State,
    timestamp: Double?,
    fallback: Double
  ) -> Effects<Effect> {
    let resolved = timestamp ?? fallback
    state.lastActiveTimestamp = resolved
    switch state.mode {
    case .hidden:
      state.mode = .fadingIn(
        startTime: resolved, startOpacity: 0.0, opacity: 0.0,
        needsSync: timestamp == nil
      )
      return .one(.scheduleFrame)
    case .fadingOut(_, _, let currentOpacity):
      state.mode = .fadingIn(
        startTime: resolved, startOpacity: currentOpacity, opacity: currentOpacity,
        needsSync: timestamp == nil
      )
      return .one(.scheduleFrame)
    case .holding:
      state.mode = .visible
      return .one(.becameVisible)
    case .fadingIn(_, let startOp, let op, let needsSync):
      if let timestamp, needsSync {
        state.mode = .fadingIn(
          startTime: timestamp, startOpacity: startOp, opacity: op,
          needsSync: false
        )
      }
      return .none
    case .visible:
      return .none
    }
  }

  private static func stepSettled(
    state: inout State,
    timestamp: Double,
    isScrollActive: Bool
  ) -> Effects<Effect> {
    guard !isScrollActive else { return .none }
    if case .visible = state.mode {
      state.mode = .holding(startTime: timestamp)
      return .one(.scheduleFrame)
    }
    return .none
  }

  private static func stepTick(
    state: inout State,
    now: Double,
    isScrollActive: Bool
  ) -> Effects<Effect> {
    syncPendingStartIfNeeded(&state, now: now)
    if case .fadingIn(let start, let startOp, _, _) = state.mode {
      let duration = ScrollBarOverlayState.fadeInDuration * Double(max(1.0 - startOp, 0.0))
      let elapsed = max(0.0, now - start)
      if duration <= 1e-6 || elapsed >= duration {
        let finishTime = start + duration
        if isScrollActive {
          state.mode = .visible
          return .one(.becameVisible)
        }
        state.mode = .holding(startTime: finishTime)
      } else {
        let t = min(max(elapsed / duration, 0.0), 1.0)
        let opacity = startOp + (1.0 - startOp) * Float(t)
        state.mode = .fadingIn(
          startTime: start, startOpacity: startOp, opacity: opacity,
          needsSync: false
        )
        return .one(.scheduleFrame)
      }
    }
    if case .visible = state.mode {
      if isScrollActive { return .none }
      state.mode = .holding(startTime: now)
      return .one(.scheduleFrame)
    }
    if case .holding(let start) = state.mode {
      if isScrollActive {
        state.mode = .visible
        return .one(.becameVisible)
      }
      if max(0.0, now - start) >= ScrollBarOverlayState.holdDuration {
        let fadeStart = start + ScrollBarOverlayState.holdDuration
        state.mode = .fadingOut(
          startTime: fadeStart, startOpacity: 1.0, opacity: 1.0
        )
      } else {
        return .one(.scheduleFrame)
      }
    }
    if case .fadingOut(let start, let startOp, let currentOp) = state.mode {
      if isScrollActive {
        state.mode = .fadingIn(
          startTime: now, startOpacity: currentOp, opacity: currentOp,
          needsSync: false
        )
        return .one(.scheduleFrame)
      }
      let elapsed = max(0.0, now - start)
      if elapsed >= ScrollBarOverlayState.fadeOutDuration {
        state.mode = .hidden
        return .one(.becameHidden)
      }
      let inv = 1.0 - min(max(elapsed / ScrollBarOverlayState.fadeOutDuration, 0.0), 1.0)
      let opacity = startOp * Float(inv * inv * inv)
      state.mode = .fadingOut(
        startTime: start, startOpacity: startOp, opacity: opacity
      )
      return .one(.scheduleFrame)
    }
    return .none
  }

  private static func syncPendingStartIfNeeded(_ state: inout State, now: Double) {
    guard case .fadingIn(_, let startOp, let op, true) = state.mode else { return }
    state.lastActiveTimestamp = now
    state.mode = .fadingIn(
      startTime: now, startOpacity: startOp, opacity: op, needsSync: false
    )
  }
}
