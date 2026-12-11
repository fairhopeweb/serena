package import SerenaCore

/// Explicit state of an active Input Method Editor (IME) composition session.
package enum IMEState: Sendable, Equatable {
  case idle
  case composing(
    attempt: Attempt,
    markedRange: Range<Int>,
    markedText: String,
    selectedInMarked: Range<Int>
  )

  /// True while uncommitted IME preedit text is active.
  package var isComposing: Bool {
    if case .composing = self {
      return true
    }
    return false
  }

  /// Active fencing `Attempt` while composing, or `nil` when idle.
  package var activeAttempt: Attempt? {
    if case .composing(let attempt, _, _, _) = self {
      return attempt
    }
    return nil
  }

  /// Document UTF-8 byte range occupied by the active marked text, or `nil` when idle.
  package var markedRange: Range<Int>? {
    if case .composing(_, let markedRange, _, _) = self {
      return markedRange
    }
    return nil
  }

  /// Current uncommitted preedit string, or `nil` when idle.
  package var markedText: String? {
    if case .composing(_, _, let markedText, _) = self {
      return markedText
    }
    return nil
  }
}

/// Input events driving `IMEStateMachine`.
package enum IMEEvent: Sendable, Equatable {
  /// Updates or begins IME marked text with a selection range relative to the marked string.
  /// When `attempt` is non-nil, the event is accepted only while composing that exact `Attempt`.
  case setMarkedText(String, selectedRange: Range<Int>, attempt: Attempt? = nil)
  /// Commits final composed text, ending the active composition session.
  /// When `attempt` is non-nil, the event is accepted only while composing that exact `Attempt`.
  case commitText(String, attempt: Attempt? = nil)
  /// Cancels the active composition session and discards marked text.
  /// When `attempt` is non-nil, the event is accepted only while composing that exact `Attempt`.
  case cancel(attempt: Attempt? = nil)
  /// Signals an external document edit (e.g. undo, programmatic mutation, or blur) that
  /// interrupts and fences off the active composition session.
  case externalEdit

  /// Convenience shorthand for an unfenced `.cancel(attempt: nil)` event.
  package static var cancel: Self {
    .cancel(attempt: nil)
  }
}

/// Effects emitted by `IMEStateMachine` for the owning editor and platform host.
package enum IMEEffect: Sendable, Equatable {
  /// Replace `range` in the document buffer with uncommitted marked `text`.
  case replaceMarkedRange(Range<Int>, with: String, attempt: Attempt)
  /// Replace `range` in the document buffer with final committed `text`.
  case commitRange(Range<Int>, with: String, attempt: Attempt)
  /// Remove uncommitted marked text at `range` without recording an edit.
  case clearMarkedRange(Range<Int>, attempt: Attempt)
  /// Notify the platform IME host that the active composition was interrupted and must reset.
  case notifyPlatformCancel(attempt: Attempt)
}

/// Pure, deterministic `SerenaCore.StateMachine` managing IME composition lifecycle with
/// monotonic `Attempt` fencing tokens.
package enum IMEStateMachine: StateMachine {
  package typealias State = IMEState
  package typealias Event = IMEEvent
  package typealias Effect = IMEEffect

  package static func step(
    state: inout IMEState,
    sequence: inout AttemptSequence,
    event: IMEEvent
  ) -> Effects<IMEEffect> {
    step(state: &state, sequence: &sequence, event: event, insertionOffset: 0)
  }

  /// Steps `state` using UTF-8 `insertionOffset` when entering composition from `.idle`.
  package static func step(
    state: inout IMEState,
    sequence: inout AttemptSequence,
    event: IMEEvent,
    insertionOffset: Int
  ) -> Effects<IMEEffect> {
    switch (state, event) {
    case (.idle, .setMarkedText(let text, let selectedRange, let expectedAttempt)):
      guard expectedAttempt == nil, !text.isEmpty else { return .none }
      let attempt = sequence.next()
      let anchor = max(insertionOffset, 0)
      let markedRange = anchor..<(anchor + text.utf8.count)
      let clampedSel = clampSelectedRange(selectedRange, in: text)
      state = .composing(
        attempt: attempt,
        markedRange: markedRange,
        markedText: text,
        selectedInMarked: clampedSel
      )
      return .one(.replaceMarkedRange(anchor..<anchor, with: text, attempt: attempt))

    case (
      .composing(let activeAttempt, let prevRange, _, _),
      .setMarkedText(let text, let selectedRange, let expectedAttempt)
    ):
      if let expectedAttempt, expectedAttempt != activeAttempt {
        return .none
      }
      guard !text.isEmpty else {
        state = .idle
        return .one(.clearMarkedRange(prevRange, attempt: activeAttempt))
      }
      let anchor = prevRange.lowerBound
      let markedRange = anchor..<(anchor + text.utf8.count)
      let clampedSel = clampSelectedRange(selectedRange, in: text)
      state = .composing(
        attempt: activeAttempt,
        markedRange: markedRange,
        markedText: text,
        selectedInMarked: clampedSel
      )
      return .one(.replaceMarkedRange(prevRange, with: text, attempt: activeAttempt))

    case (
      .composing(let activeAttempt, let prevRange, _, _),
      .commitText(let text, let expectedAttempt)
    ):
      if let expectedAttempt, expectedAttempt != activeAttempt {
        return .none
      }
      state = .idle
      return .one(.commitRange(prevRange, with: text, attempt: activeAttempt))

    case (.idle, .commitText(let text, let expectedAttempt)):
      guard expectedAttempt == nil, !text.isEmpty else { return .none }
      let attempt = sequence.next()
      let anchor = max(insertionOffset, 0)
      return .one(.commitRange(anchor..<anchor, with: text, attempt: attempt))

    case (.composing(let activeAttempt, let prevRange, _, _), .cancel(let expectedAttempt)):
      if let expectedAttempt, expectedAttempt != activeAttempt {
        return .none
      }
      state = .idle
      return .one(.clearMarkedRange(prevRange, attempt: activeAttempt))

    case (.idle, .cancel):
      return .none

    case (.composing(let attempt, let prevRange, _, _), .externalEdit):
      _ = sequence.next()
      state = .idle
      return .two(
        .clearMarkedRange(prevRange, attempt: attempt),
        .notifyPlatformCancel(attempt: attempt)
      )

    case (.idle, .externalEdit):
      return .none
    }
  }

  private static func clampSelectedRange(_ range: Range<Int>, in text: String) -> Range<Int> {
    let lo = UTF8Boundary.snapToGrapheme(in: text, offset: range.lowerBound, roundUp: false)
    let hi = UTF8Boundary.snapToGrapheme(
      in: text,
      offset: max(range.upperBound, lo),
      roundUp: false
    )
    return lo..<hi
  }
}
