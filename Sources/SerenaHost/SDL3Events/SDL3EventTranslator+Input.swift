private import SerenaCore
internal import SerenaHostSPI

/// Stable touch-device and finger identity tracked across SDL3 `FINGER_DOWN`/`UP`/`CANCELED`.
internal struct TouchFingerKey: BitwiseCopyable, Sendable, Equatable, Hashable {
  var touchID: UInt64
  var fingerID: UInt64
}

extension SDL3EventTranslator {
  // MARK: - Pointer & Scroll Translation

  internal func translateMouseCrossing(
    windowID: UInt32,
    phase: PointerPhase,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pointer = PointerEvent(
      position: lastPointerPosition,
      phase: phase,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseMotion(
    windowID: UInt32,
    x: Float,
    y: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pos = SIMD2(Self.sanitizeCoord(x), Self.sanitizeCoord(y))
    lastPointerPosition = pos
    let pointer = PointerEvent(
      position: pos,
      button: nil,
      phase: .moved,
      clickCount: 0,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseButton(
    windowID: UInt32,
    button: UInt8,
    down: Bool,
    clicks: UInt8,
    x: Float,
    y: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pos = SIMD2(Self.sanitizeCoord(x), Self.sanitizeCoord(y))
    lastPointerPosition = pos
    let pointer = PointerEvent(
      position: pos,
      button: Self.mapMouseButton(button),
      phase: down ? .down : .up,
      clickCount: Int(clicks),
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseWheel(
    windowID: UInt32,
    x: Float,
    y: Float,
    flipped: Bool,
    mouseX: Float,
    mouseY: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID), !hasNativeMacScrollMonitor else { return .empty }
    // SDL3 deltas already incorporate OS natural scrolling when direction == FLIPPED.
    let raw = SIMD2(Self.sanitizeCoord(x), Self.sanitizeCoord(y))
    let effects = SDL3ScrollMachine.step(
      state: &scrollState, event: .wheel(raw, timestampNS: timestampNS)
    )
    var events: [HostEvent] = []
    effects.forEachEffect { phase in
      if phase == .cancelled {
        // Cancellation belongs to the last contact, not the incoming wheel's position.
        events.append(.scroll(contactEvent(phase, at: timestampNS)))
        return
      }
      if mouseX.isFinite && mouseY.isFinite { lastPointerPosition = SIMD2(mouseX, mouseY) }
      let scale = phase == .changed ? preciseScrollPixels : scrollLinePixels
      let delta = SIMD2(raw.x == 0 ? 0 : raw.x * scale, raw.y == 0 ? 0 : -raw.y * scale)
      let scroll = ScrollEvent(
        position: lastPointerPosition,
        delta: delta,
        phase: phase,
        isPrecise: phase == .changed,
        isDirectionInvertedFromDevice: flipped,
        velocity: wheelVelocity.sample(delta, at: Self.nanosecondsToSeconds(timestampNS)),
        modifiers: pressedModifiers,
        timestamp: Self.nanosecondsToSeconds(timestampNS)
      )
      events.append(.scroll(scroll))
    }
    return SDL3TranslationResult(events: events, needsRedraw: false, wasWakeEvent: false)
  }

  internal mutating func translateFinger(
    windowID: UInt32,
    touchID: UInt64,
    fingerID: UInt64,
    phase: SDL3FingerPhase,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID), !hasNativeMacScrollMonitor else { return .empty }
    let key = TouchFingerKey(touchID: touchID, fingerID: fingerID)
    let effects = SDL3ScrollMachine.step(
      state: &scrollState, event: .finger(key, phase, timestampNS: timestampNS)
    )
    var result = SDL3TranslationResult.empty
    effects.forEachEffect { result.events.append(.scroll(contactEvent($0, at: timestampNS))) }
    return result
  }

  internal mutating func cancelScrollGesture(timestampNS: UInt64) -> ScrollEvent? {
    let effects = SDL3ScrollMachine.step(state: &scrollState, event: .cancel)
    guard case .one(let phase) = effects else { return nil }
    return contactEvent(phase, at: timestampNS)
  }

  private func contactEvent(_ phase: ScrollInputPhase, at timestampNS: UInt64) -> ScrollEvent {
    ScrollEvent(
      position: lastPointerPosition,
      delta: .zero,
      phase: phase,
      isPrecise: true,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
  }
}
