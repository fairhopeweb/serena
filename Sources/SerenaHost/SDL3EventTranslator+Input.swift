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
    mouseX: Float,
    mouseY: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let staleCancel = pruneStaleTouchFingers(relativeTo: timestampNS)
    let pos: SIMD2<Float>
    if mouseX.isFinite && mouseY.isFinite {
      pos = SIMD2(mouseX, mouseY)
      lastPointerPosition = pos
    } else {
      pos = lastPointerPosition
    }
    // SDL3 wheel deltas already incorporate OS natural scrolling when direction == FLIPPED.
    let rawX = Self.sanitizeCoord(x)
    let rawY = Self.sanitizeCoord(y)
    let hasDelta = rawX != 0.0 || rawY != 0.0
    let isFractional = hasDelta && ((rawX.rounded() != rawX) || (rawY.rounded() != rawY))
    let activeTrackpadScroll = hasDelta && isTwoFingerTrackpadContact
    if activeTrackpadScroll && timestampNS > 0 {
      refreshActiveTouchFingerTimestamps(to: timestampNS)
    }
    if (isFractional || activeTrackpadScroll) && timestampNS > 0 {
      lastPreciseWheelTimestampNS = timestampNS
    }
    let inRecentPreciseGesture =
      hasDelta
      && lastPreciseWheelTimestampNS > 0
      && timestampNS >= lastPreciseWheelTimestampNS
      && (timestampNS - lastPreciseWheelTimestampNS) <= Self.preciseGestureWindowNS
    let isPrecise = isFractional || activeTrackpadScroll || inRecentPreciseGesture
    let scale = isPrecise ? preciseScrollPixels : scrollLinePixels
    let deltaX: Float = rawX == 0.0 ? 0.0 : rawX * scale
    let deltaY: Float = rawY == 0.0 ? 0.0 : -rawY * scale
    let delta = SIMD2(deltaX, deltaY)
    let scroll = ScrollEvent(
      position: pos,
      delta: delta,
      phase: isPrecise ? .changed : .discrete,
      isPrecise: isPrecise,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    var events: [HostEvent] = []
    if let staleCancel {
      events.append(.scroll(staleCancel))
    }
    events.append(.scroll(scroll))
    return SDL3TranslationResult(
      events: events,
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  // MARK: - Trackpad Finger Contact Lifecycle

  internal mutating func translateFinger(
    windowID: UInt32,
    touchID: UInt64,
    fingerID: UInt64,
    phase: SDL3FingerPhase,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    if hasNativeMacScrollMonitor {
      activeTouchFingers.removeAll(keepingCapacity: false)
      isTwoFingerTrackpadContact = false
      return .empty
    }
    var events: [HostEvent] = []
    if let staleCancel = pruneStaleTouchFingers(relativeTo: timestampNS) {
      events.append(.scroll(staleCancel))
    }
    let key = TouchFingerKey(touchID: touchID, fingerID: fingerID)
    let previousCount = activeTouchFingers.count

    switch phase {
    case .down:
      if activeTouchFingers[key] != nil || activeTouchFingers.count < Self.maxTrackedTouchFingers {
        activeTouchFingers[key] = timestampNS
      }
      if !isTwoFingerTrackpadContact && previousCount < 2 && activeTouchFingers.count >= 2 {
        isTwoFingerTrackpadContact = true
        events.append(
          .scroll(
            ScrollEvent(
              position: lastPointerPosition,
              delta: .zero,
              phase: .began,
              isPrecise: true,
              modifiers: pressedModifiers,
              timestamp: Self.nanosecondsToSeconds(timestampNS)
            )
          )
        )
      }

    case .up, .canceled:
      activeTouchFingers.removeValue(forKey: key)
      if isTwoFingerTrackpadContact && activeTouchFingers.count < 2 {
        isTwoFingerTrackpadContact = false
        events.append(
          .scroll(
            ScrollEvent(
              position: lastPointerPosition,
              delta: .zero,
              phase: phase == .canceled ? .cancelled : .ended,
              isPrecise: true,
              modifiers: pressedModifiers,
              timestamp: Self.nanosecondsToSeconds(timestampNS)
            )
          )
        )
      }
    }

    guard !events.isEmpty else {
      return .empty
    }
    return SDL3TranslationResult(
      events: events,
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func pruneStaleTouchFingers(relativeTo timestampNS: UInt64) -> ScrollEvent? {
    guard timestampNS > 0, !activeTouchFingers.isEmpty else {
      return nil
    }
    var removedAny = false
    for (key, seenNS) in activeTouchFingers {
      if seenNS > 0 && timestampNS >= seenNS
        && (timestampNS - seenNS) > Self.staleTouchFingerTimeoutNS
      {
        activeTouchFingers.removeValue(forKey: key)
        removedAny = true
      }
    }
    guard removedAny && isTwoFingerTrackpadContact && activeTouchFingers.count < 2 else {
      return nil
    }
    isTwoFingerTrackpadContact = false
    return ScrollEvent(
      position: lastPointerPosition,
      delta: .zero,
      phase: .cancelled,
      isPrecise: true,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
  }

  internal mutating func refreshActiveTouchFingerTimestamps(to timestampNS: UInt64) {
    guard timestampNS > 0 else { return }
    for key in activeTouchFingers.keys {
      activeTouchFingers[key] = timestampNS
    }
  }

  internal mutating func clearTouchFingersIfActive(timestampNS: UInt64) -> ScrollEvent? {
    let wasTwoFinger = isTwoFingerTrackpadContact
    activeTouchFingers.removeAll(keepingCapacity: true)
    isTwoFingerTrackpadContact = false
    guard wasTwoFinger else {
      return nil
    }
    return ScrollEvent(
      position: lastPointerPosition,
      delta: .zero,
      phase: .cancelled,
      isPrecise: true,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
  }
}
