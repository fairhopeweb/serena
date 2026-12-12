internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Modifier & Combinator Recognizers

@AppActor
internal final class ChangedGestureRecognizer<Value: Sendable>: AnyGestureRecognizer {
  private let base: any AnyGestureRecognizer
  private let action: @AppActor @Sendable (Value) -> Void

  internal var isTerminal: Bool { base.isTerminal }
  internal var hasRecognized: Bool { base.hasRecognized }

  internal init(
    base: any AnyGestureRecognizer,
    action: @escaping @AppActor @Sendable (Value) -> Void
  ) {
    self.base = base
    self.action = action
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    let transition = base.handle(input, spaceOrigin: spaceOrigin)
    if case .changed(let raw) = transition, let typed = raw as? Value {
      action(typed)
    }
    return transition
  }

  internal func reset() {
    base.reset()
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    if let prev = previous as? ChangedGestureRecognizer<Value> {
      base.adoptInFlightState(from: prev.base)
    } else {
      base.adoptInFlightState(from: previous)
    }
  }
}

@AppActor
internal final class EndedGestureRecognizer<Value: Sendable>: AnyGestureRecognizer {
  private let base: any AnyGestureRecognizer
  private let action: @AppActor @Sendable (Value) -> Void

  internal var isTerminal: Bool { base.isTerminal }
  internal var hasRecognized: Bool { base.hasRecognized }

  internal init(
    base: any AnyGestureRecognizer,
    action: @escaping @AppActor @Sendable (Value) -> Void
  ) {
    self.base = base
    self.action = action
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    let transition = base.handle(input, spaceOrigin: spaceOrigin)
    if case .ended(let raw) = transition, let typed = raw as? Value {
      action(typed)
    }
    return transition
  }

  internal func reset() {
    base.reset()
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    if let prev = previous as? EndedGestureRecognizer<Value> {
      base.adoptInFlightState(from: prev.base)
    } else {
      base.adoptInFlightState(from: previous)
    }
  }
}

@AppActor
internal final class SimultaneousGestureRecognizer<
  First: Gesture,
  Second: Gesture
>: AnyGestureRecognizer {
  private let first: any AnyGestureRecognizer
  private let second: any AnyGestureRecognizer
  private var lastFirst: First.Value?
  private var lastSecond: Second.Value?
  private var firstEnded = false
  private var secondEnded = false
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(first: any AnyGestureRecognizer, second: any AnyGestureRecognizer) {
    self.first = first
    self.second = second
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    guard !isTerminal else { return .none }
    var updated = false
    if !first.isTerminal {
      switch first.handle(input, spaceOrigin: spaceOrigin) {
      case .changed(let raw):
        if let v = raw as? First.Value {
          lastFirst = v
          hasRecognized = true
          updated = true
        }
      case .ended(let raw):
        if let v = raw as? First.Value {
          lastFirst = v
          hasRecognized = true
          updated = true
        }
        firstEnded = true
      case .failed, .cancelled:
        firstEnded = true
      case .none:
        break
      }
    } else {
      firstEnded = true
    }

    if !second.isTerminal {
      switch second.handle(input, spaceOrigin: spaceOrigin) {
      case .changed(let raw):
        if let v = raw as? Second.Value {
          lastSecond = v
          hasRecognized = true
          updated = true
        }
      case .ended(let raw):
        if let v = raw as? Second.Value {
          lastSecond = v
          hasRecognized = true
          updated = true
        }
        secondEnded = true
      case .failed, .cancelled:
        secondEnded = true
      case .none:
        break
      }
    } else {
      secondEnded = true
    }

    let combined = SimultaneousGesture<First, Second>.Value(first: lastFirst, second: lastSecond)
    if firstEnded && secondEnded {
      isTerminal = true
      return hasRecognized ? .ended(combined) : .failed
    }
    return updated ? .changed(combined) : .none
  }

  internal func reset() {
    first.reset()
    second.reset()
    lastFirst = nil
    lastSecond = nil
    firstEnded = false
    secondEnded = false
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? SimultaneousGestureRecognizer<First, Second>,
      !prev.isTerminal
    else { return }
    first.adoptInFlightState(from: prev.first)
    second.adoptInFlightState(from: prev.second)
    lastFirst = prev.lastFirst
    lastSecond = prev.lastSecond
    firstEnded = prev.firstEnded
    secondEnded = prev.secondEnded
    hasRecognized = prev.hasRecognized
  }
}

@AppActor
internal final class SequenceGestureRecognizer<
  First: Gesture,
  Second: Gesture
>: AnyGestureRecognizer {
  private let first: any AnyGestureRecognizer
  private let second: any AnyGestureRecognizer
  private var firstValue: First.Value?
  private var lastSecond: Second.Value?
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(first: any AnyGestureRecognizer, second: any AnyGestureRecognizer) {
    self.first = first
    self.second = second
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    guard !isTerminal else { return .none }
    if let v1 = firstValue {
      return handleSecond(input, firstValue: v1, spaceOrigin: spaceOrigin)
    }
    switch first.handle(input, spaceOrigin: spaceOrigin) {
    case .none:
      return .none
    case .changed(let raw):
      guard let v1 = raw as? First.Value else { return .none }
      hasRecognized = true
      return .changed(SequenceGesture<First, Second>.Value.first(v1))
    case .ended(let raw):
      guard let v1 = raw as? First.Value else {
        isTerminal = true
        return .failed
      }
      firstValue = v1
      hasRecognized = true
      if case .pointer(let event, _, _) = input, event.phase == .up {
        isTerminal = true
        return .ended(SequenceGesture<First, Second>.Value.second(v1, nil))
      }
      primeSecond(from: input, spaceOrigin: spaceOrigin)
      return .changed(SequenceGesture<First, Second>.Value.second(v1, lastSecond))
    case .failed:
      isTerminal = true
      return .failed
    case .cancelled:
      isTerminal = true
      return .cancelled
    }
  }

  private func primeSecond(
    from input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) {
    switch input {
    case .pointer(let event, let rect, let hitNode)
    where event.phase == .moved || event.phase == .down:
      let synthetic = PointerEvent(
        position: event.position,
        button: event.button ?? .primary,
        phase: .down,
        clickCount: event.clickCount,
        modifiers: event.modifiers,
        timestamp: event.timestamp
      )
      _ = second.handle(
        .pointer(synthetic, nodeRect: rect, hitNode: hitNode),
        spaceOrigin: spaceOrigin
      )
    case .tick(let timestamp, let pos, let rect):
      let synthetic = PointerEvent(
        position: pos,
        button: .primary,
        phase: .down,
        timestamp: timestamp
      )
      _ = second.handle(
        .pointer(synthetic, nodeRect: rect, hitNode: true),
        spaceOrigin: spaceOrigin
      )
    default:
      break
    }
  }

  private func handleSecond(
    _ input: GestureInput,
    firstValue v1: First.Value,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    switch second.handle(input, spaceOrigin: spaceOrigin) {
    case .none:
      return .none
    case .changed(let raw):
      if let v2 = raw as? Second.Value { lastSecond = v2 }
      return .changed(SequenceGesture<First, Second>.Value.second(v1, lastSecond))
    case .ended(let raw):
      if let v2 = raw as? Second.Value { lastSecond = v2 }
      isTerminal = true
      return .ended(SequenceGesture<First, Second>.Value.second(v1, lastSecond))
    case .failed, .cancelled:
      isTerminal = true
      return .ended(SequenceGesture<First, Second>.Value.second(v1, lastSecond))
    }
  }

  internal func reset() {
    first.reset()
    second.reset()
    firstValue = nil
    lastSecond = nil
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? SequenceGestureRecognizer<First, Second>,
      !prev.isTerminal
    else { return }
    first.adoptInFlightState(from: prev.first)
    second.adoptInFlightState(from: prev.second)
    firstValue = prev.firstValue
    lastSecond = prev.lastSecond
    hasRecognized = prev.hasRecognized
  }
}

@AppActor
internal final class ExclusiveGestureRecognizer<
  First: Gesture,
  Second: Gesture
>: AnyGestureRecognizer {
  private enum Winner { case first, second }

  private let first: any AnyGestureRecognizer
  private let second: any AnyGestureRecognizer
  private var winner: Winner?
  private var bufferedInputs: [GestureInput] = []
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(first: any AnyGestureRecognizer, second: any AnyGestureRecognizer) {
    self.first = first
    self.second = second
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    guard !isTerminal else { return .none }
    if let winner {
      switch winner {
      case .first:
        return mapFirst(first.handle(input, spaceOrigin: spaceOrigin))
      case .second:
        return mapSecond(second.handle(input, spaceOrigin: spaceOrigin))
      }
    }

    if bufferedInputs.count < 256 {
      bufferedInputs.append(input)
    }
    switch first.handle(input, spaceOrigin: spaceOrigin) {
    case .changed(let raw):
      winner = .first
      bufferedInputs.removeAll(keepingCapacity: true)
      second.reset()
      hasRecognized = true
      if let v1 = raw as? First.Value {
        return .changed(ExclusiveGesture<First, Second>.Value.first(v1))
      }
      return .none
    case .ended(let raw):
      winner = .first
      bufferedInputs.removeAll(keepingCapacity: true)
      second.reset()
      hasRecognized = true
      isTerminal = true
      if let v1 = raw as? First.Value {
        return .ended(ExclusiveGesture<First, Second>.Value.first(v1))
      }
      return .failed
    case .failed, .cancelled:
      winner = .second
      return replayBufferedIntoSecond(spaceOrigin: spaceOrigin)
    case .none:
      return .none
    }
  }

  private func replayBufferedIntoSecond(
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    let inputs = bufferedInputs
    bufferedInputs.removeAll(keepingCapacity: true)
    var latest: GestureTransition = .none
    for buffered in inputs {
      let transition = second.handle(buffered, spaceOrigin: spaceOrigin)
      switch transition {
      case .none:
        continue
      case .changed:
        latest = transition
      case .ended, .failed, .cancelled:
        return mapSecond(transition)
      }
    }
    return mapSecond(latest)
  }

  private func mapFirst(_ transition: GestureTransition) -> GestureTransition {
    switch transition {
    case .none: return .none
    case .changed(let raw):
      hasRecognized = true
      return (raw as? First.Value).map {
        .changed(ExclusiveGesture<First, Second>.Value.first($0))
      } ?? .none
    case .ended(let raw):
      hasRecognized = true
      isTerminal = true
      return (raw as? First.Value).map {
        .ended(ExclusiveGesture<First, Second>.Value.first($0))
      } ?? .failed
    case .failed:
      isTerminal = true
      return .failed
    case .cancelled:
      isTerminal = true
      return .cancelled
    }
  }

  private func mapSecond(_ transition: GestureTransition) -> GestureTransition {
    switch transition {
    case .none: return .none
    case .changed(let raw):
      hasRecognized = true
      return (raw as? Second.Value).map {
        .changed(ExclusiveGesture<First, Second>.Value.second($0))
      } ?? .none
    case .ended(let raw):
      hasRecognized = true
      isTerminal = true
      return (raw as? Second.Value).map {
        .ended(ExclusiveGesture<First, Second>.Value.second($0))
      } ?? .failed
    case .failed:
      isTerminal = true
      return .failed
    case .cancelled:
      isTerminal = true
      return .cancelled
    }
  }

  internal func reset() {
    first.reset()
    second.reset()
    winner = nil
    bufferedInputs.removeAll(keepingCapacity: true)
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? ExclusiveGestureRecognizer<First, Second>,
      !prev.isTerminal
    else { return }
    first.adoptInFlightState(from: prev.first)
    second.adoptInFlightState(from: prev.second)
    winner = prev.winner
    bufferedInputs = prev.bufferedInputs
    hasRecognized = prev.hasRecognized
  }
}
