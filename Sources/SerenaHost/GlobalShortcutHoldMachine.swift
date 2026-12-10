public import SerenaCore

/// Chord hotkey specification (`key` + `modifiers`), optionally supporting 1:1 hold-to-talk.
@frozen
public struct GlobalShortcut: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var key: KeyCode
  public var modifiers: KeyModifiers
  public var allowsHold: Bool

  @inlinable
  public init(key: KeyCode, modifiers: KeyModifiers = [], allowsHold: Bool = false) {
    self.key = key
    self.modifiers = modifiers
    self.allowsHold = allowsHold
  }
}

/// Activation gesture mode for a side-specific modifier key trigger.
@frozen
public enum GlobalModifierTriggerMode:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case hold = 0
  case doubleTap = 1
  case doubleTapAndHold = 2
}

/// Side-specific modifier trigger (e.g. hold Right Option/Fn or double-tap Option within 300 ms).
@frozen
public struct GlobalModifierTrigger: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var side: ModifierKeySide
  public var mode: GlobalModifierTriggerMode
  public var doubleTapWindowSeconds: Double

  @inlinable
  public init(
    side: ModifierKeySide,
    mode: GlobalModifierTriggerMode = .hold,
    doubleTapWindowSeconds: Double = 0.30
  ) {
    self.side = side
    self.mode = mode
    self.doubleTapWindowSeconds =
      (doubleTapWindowSeconds.isFinite && doubleTapWindowSeconds > 0.0)
      ? min(max(doubleTapWindowSeconds, 0.05), 2.0) : 0.30
  }
}

/// High-level semantic event delivered by `GlobalShortcutCenter`.
public enum GlobalShortcutEvent: Sendable, Equatable, Hashable {
  case pressed(id: String, timestamp: Double)
  case released(id: String, timestamp: Double)
  case triggered(id: String, timestamp: Double)
}

/// Conflict diagnostic reported when a shortcut collides with an OS-reserved binding.
public struct GlobalShortcutConflict: Sendable, Equatable, Hashable {
  public let id: String
  public let shortcut: GlobalShortcut
  public let reason: String

  public init(id: String, shortcut: GlobalShortcut, reason: String) {
    self.id = id
    self.shortcut = shortcut
    self.reason = reason
  }
}

/// Low-level native hotkey or modifier-flag transition emitted by a `GlobalShortcutDriver`.
public enum GlobalShortcutNativeEvent: Sendable, Equatable, Hashable {
  case chordDown(nativeID: UInt32, timestamp: Double)
  case chordUp(nativeID: UInt32, timestamp: Double)
  case modifierChanged(side: ModifierKeySide, isPressed: Bool, timestamp: Double)
  case interveningKeyDown(timestamp: Double)
}

/// Pure, `Attempt`-fenced `SerenaCore.StateMachine` governing chord hold-to-talk (exact 1:1
/// `Pressed`/`Released` pairing with zero OS key auto-repeat duplicates) and modifier
/// hold / double-tap / double-tap-and-hold gestures.
public enum GlobalShortcutHoldMachine: StateMachine {
  public enum State: Sendable, Equatable {
    case idle
    case chordHeld(id: String)
    case modifierHeld(id: String, side: ModifierKeySide)
    case firstTapDown(
      id: String,
      side: ModifierKeySide,
      mode: GlobalModifierTriggerMode,
      attempt: Attempt,
      window: Double,
      startedAt: Double
    )
    case awaitingSecondTap(
      id: String,
      side: ModifierKeySide,
      mode: GlobalModifierTriggerMode,
      attempt: Attempt,
      expiresAt: Double
    )
    case doubleTapConsumed(id: String, side: ModifierKeySide)
    case doubleTapHeld(id: String, side: ModifierKeySide)
  }

  public enum Event: Sendable, Equatable {
    case chordDown(id: String, timestamp: Double)
    case chordUp(id: String, timestamp: Double)
    case modifierDown(
      id: String,
      side: ModifierKeySide,
      mode: GlobalModifierTriggerMode,
      window: Double,
      timestamp: Double
    )
    case modifierUp(id: String, side: ModifierKeySide, timestamp: Double)
    case interveningKeyDown(timestamp: Double)
    case windowExpired(attempt: Attempt, now: Double)
    case reset
  }

  public enum Effect: Sendable, Equatable {
    case emitPressed(id: String, timestamp: Double)
    case emitReleased(id: String, timestamp: Double)
    case emitTriggered(id: String, timestamp: Double)
    case scheduleWindowExpiry(attempt: Attempt, due: Double)
    case cancelWindowExpiry(attempt: Attempt)
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch event {
    case .reset:
      return handleReset(state: &state, sequence: &sequence)
    case .chordDown(let id, let ts):
      return stepChordDown(id: id, timestamp: ts, state: &state)
    case .chordUp(let id, let ts):
      return stepChordUp(id: id, timestamp: ts, state: &state)
    case .modifierDown(let id, let side, let mode, let window, let ts):
      return stepModifierDown(
        id: id, side: side, mode: mode, window: window, timestamp: ts,
        state: &state, sequence: &sequence
      )
    case .modifierUp(let id, let side, let ts):
      return stepModifierUp(
        id: id, side: side, timestamp: ts, state: &state, sequence: &sequence
      )
    case .interveningKeyDown:
      return stepInterveningKey(state: &state, sequence: &sequence)
    case .windowExpired(let attempt, let now):
      return stepWindowExpired(attempt: attempt, now: now, state: &state)
    }
  }

  private static func stepChordDown(
    id: String,
    timestamp: Double,
    state: inout State
  ) -> Effects<Effect> {
    guard case .idle = state else { return .none }
    state = .chordHeld(id: id)
    return .one(.emitPressed(id: id, timestamp: sanitize(timestamp)))
  }

  private static func stepChordUp(
    id: String,
    timestamp: Double,
    state: inout State
  ) -> Effects<Effect> {
    guard case .chordHeld(let current) = state, current == id else { return .none }
    state = .idle
    return .one(.emitReleased(id: id, timestamp: sanitize(timestamp)))
  }

  private static func stepModifierDown(
    id: String,
    side: ModifierKeySide,
    mode: GlobalModifierTriggerMode,
    window: Double,
    timestamp: Double,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch state {
    case .idle:
      return startModifierPress(
        id: id, side: side, mode: mode, window: window, timestamp: timestamp,
        state: &state, sequence: &sequence
      )
    case .awaitingSecondTap(let curID, let curSide, let curMode, let attempt, let expiresAt):
      guard curID == id && curSide == side else { return .none }
      let ts = sanitize(timestamp)
      if ts <= expiresAt {
        return completeSecondTap(
          id: id, side: side, mode: curMode, attempt: attempt, timestamp: ts,
          state: &state, sequence: &sequence
        )
      }
      _ = sequence.next()
      var effects: Effects<Effect> = .one(.cancelWindowExpiry(attempt: attempt))
      let restarted = startModifierPress(
        id: id, side: side, mode: mode, window: window, timestamp: ts,
        state: &state, sequence: &sequence
      )
      restarted.forEachEffect { effects.append($0) }
      return effects
    default:
      return .none
    }
  }

  private static func stepModifierUp(
    id: String,
    side: ModifierKeySide,
    timestamp: Double,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch state {
    case .modifierHeld(let curID, let curSide) where curID == id && curSide == side:
      state = .idle
      return .one(.emitReleased(id: id, timestamp: sanitize(timestamp)))
    case .firstTapDown(let curID, let curSide, let mode, _, let window, let startedAt)
    where curID == id && curSide == side:
      let ts = sanitize(timestamp)
      guard ts >= startedAt && (ts - startedAt) <= window else {
        _ = sequence.next()
        state = .idle
        return .none
      }
      let nextAttempt = sequence.next()
      let expiresAt = ts + window
      state = .awaitingSecondTap(
        id: id, side: side, mode: mode, attempt: nextAttempt, expiresAt: expiresAt
      )
      return .one(.scheduleWindowExpiry(attempt: nextAttempt, due: expiresAt))
    case .doubleTapConsumed(let curID, let curSide) where curID == id && curSide == side:
      state = .idle
      return .none
    case .doubleTapHeld(let curID, let curSide) where curID == id && curSide == side:
      state = .idle
      return .one(.emitReleased(id: id, timestamp: sanitize(timestamp)))
    default:
      return .none
    }
  }

  private static func stepInterveningKey(
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch state {
    case .firstTapDown:
      _ = sequence.next()
      state = .idle
      return .none
    case .awaitingSecondTap(_, _, _, let attempt, _):
      _ = sequence.next()
      state = .idle
      return .one(.cancelWindowExpiry(attempt: attempt))
    default:
      return .none
    }
  }

  private static func stepWindowExpired(
    attempt got: Attempt,
    now rawNow: Double,
    state: inout State
  ) -> Effects<Effect> {
    guard case .awaitingSecondTap(_, _, _, let expected, let expiresAt) = state,
      got == expected && sanitize(rawNow) >= expiresAt
    else {
      return .none
    }
    state = .idle
    return .none
  }

  private static func startModifierPress(
    id: String,
    side: ModifierKeySide,
    mode: GlobalModifierTriggerMode,
    window: Double,
    timestamp: Double,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    let ts = sanitize(timestamp)
    let safeWindow = (window.isFinite && window > 0.0) ? min(max(window, 0.05), 2.0) : 0.30
    switch mode {
    case .hold:
      state = .modifierHeld(id: id, side: side)
      return .one(.emitPressed(id: id, timestamp: ts))
    case .doubleTap, .doubleTapAndHold:
      let attempt = sequence.next()
      state = .firstTapDown(
        id: id, side: side, mode: mode, attempt: attempt, window: safeWindow, startedAt: ts
      )
      return .none
    }
  }

  private static func completeSecondTap(
    id: String,
    side: ModifierKeySide,
    mode: GlobalModifierTriggerMode,
    attempt: Attempt,
    timestamp: Double,
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    _ = sequence.next()
    switch mode {
    case .doubleTap:
      state = .doubleTapConsumed(id: id, side: side)
      return .two(
        .cancelWindowExpiry(attempt: attempt), .emitTriggered(id: id, timestamp: timestamp)
      )
    case .doubleTapAndHold:
      state = .doubleTapHeld(id: id, side: side)
      return .two(.cancelWindowExpiry(attempt: attempt), .emitPressed(id: id, timestamp: timestamp))
    case .hold:
      state = .modifierHeld(id: id, side: side)
      return .two(.cancelWindowExpiry(attempt: attempt), .emitPressed(id: id, timestamp: timestamp))
    }
  }

  private static func handleReset(
    state: inout State,
    sequence: inout AttemptSequence
  ) -> Effects<Effect> {
    switch state {
    case .awaitingSecondTap(_, _, _, let attempt, _):
      _ = sequence.next()
      state = .idle
      return .one(.cancelWindowExpiry(attempt: attempt))
    case .chordHeld, .modifierHeld, .firstTapDown, .doubleTapConsumed, .doubleTapHeld, .idle:
      _ = sequence.next()
      state = .idle
      return .none
    }
  }

  private static func sanitize(_ value: Double) -> Double {
    value.isFinite ? value : 0.0
  }
}
