internal import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

// MARK: - Recognizer Input & Output

internal enum GestureInput {
  case pointer(PointerEvent, nodeRect: LayoutRect, hitNode: Bool)
  case tick(timestamp: Double, position: SIMD2<Float>, nodeRect: LayoutRect)
  case magnify(delta: Float, position: SIMD2<Float>, phase: GestureInputPhase, timestamp: Double)
  case rotate(delta: Angle, position: SIMD2<Float>, phase: GestureInputPhase, timestamp: Double)
}

internal enum GestureTransition {
  case none
  case changed(any Sendable)
  case ended(any Sendable)
  case failed
  case cancelled
}

@AppActor
internal protocol AnyGestureRecognizer: AnyObject {
  var isTerminal: Bool { get }
  var hasRecognized: Bool { get }
  func handle(_ input: GestureInput, spaceOrigin: (CoordinateSpace) -> SIMD2<Float>)
    -> GestureTransition
  func reset()
  func adoptInFlightState(from previous: any AnyGestureRecognizer)
}

extension AnyGestureRecognizer {
  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {}
}

// MARK: - TapGesture Recognizer

@AppActor
internal final class TapGestureRecognizer: AnyGestureRecognizer {
  private let requiredCount: Int
  private var startPosition: SIMD2<Float> = .zero
  private var consecutiveTaps: Int = 0
  private var lastTapTime: Double = -.infinity
  private var active = false
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(count: Int) {
    self.requiredCount = max(count, 1)
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    _ = spaceOrigin
    guard !isTerminal else { return .none }
    if case .tick(let timestamp, _, _) = input {
      if consecutiveTaps > 0 && !active && (timestamp - lastTapTime) > 0.45 {
        consecutiveTaps = 0
        isTerminal = true
        return .failed
      }
      return .none
    }
    guard case .pointer(let event, _, let hitNode) = input else { return .none }
    let button = event.button ?? .primary
    switch event.phase {
    case .down:
      guard button == .primary else {
        isTerminal = true
        return .failed
      }
      if event.timestamp - lastTapTime > 0.45 {
        consecutiveTaps = 0
      }
      startPosition = event.position
      active = true
      return .none
    case .moved:
      guard active else { return .none }
      let d = event.position - startPosition
      if (d.x * d.x + d.y * d.y) > 144.0 {
        active = false
        consecutiveTaps = 0
        isTerminal = true
        return .failed
      }
      return .none
    case .up:
      guard active && button == .primary else { return .none }
      active = false
      let d = event.position - startPosition
      guard hitNode && (d.x * d.x + d.y * d.y) <= 144.0 else {
        consecutiveTaps = 0
        isTerminal = true
        return .failed
      }
      consecutiveTaps += 1
      lastTapTime = event.timestamp
      if consecutiveTaps >= requiredCount {
        consecutiveTaps = 0
        hasRecognized = true
        isTerminal = true
        return .ended(())
      }
      return .none
    case .cancelled:
      active = false
      consecutiveTaps = 0
      isTerminal = true
      return .cancelled
    case .entered, .exited:
      return .none
    }
  }

  internal func reset() {
    active = false
    consecutiveTaps = 0
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? TapGestureRecognizer,
      prev.requiredCount == requiredCount,
      !prev.isTerminal
    else { return }
    consecutiveTaps = prev.consecutiveTaps
    lastTapTime = prev.lastTapTime
    if prev.active {
      active = true
      startPosition = prev.startPosition
    }
  }
}

// MARK: - LongPressGesture Recognizer

@AppActor
internal final class LongPressGestureRecognizer: AnyGestureRecognizer {
  private let minimumDuration: Double
  private let maximumDistanceSq: Float
  private var startPosition: SIMD2<Float> = .zero
  private var startTime: Double = 0
  private var tracking = false
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(minimumDuration: Double, maximumDistance: Float) {
    self.minimumDuration = minimumDuration
    self.maximumDistanceSq = maximumDistance * maximumDistance
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    _ = spaceOrigin
    guard !isTerminal else { return .none }
    switch input {
    case .pointer(let event, _, _):
      let button = event.button ?? .primary
      switch event.phase {
      case .down:
        guard button == .primary else {
          isTerminal = true
          return .failed
        }
        startPosition = event.position
        startTime = event.timestamp
        tracking = true
        if minimumDuration <= 0.0 {
          tracking = false
          hasRecognized = true
          isTerminal = true
          return .ended(true)
        }
        return .none
      case .moved:
        guard tracking else { return .none }
        return evaluateProgress(position: event.position, timestamp: event.timestamp)
      case .up:
        guard tracking else { return .none }
        tracking = false
        let progress = evaluateProgress(position: event.position, timestamp: event.timestamp)
        if case .ended = progress { return progress }
        isTerminal = true
        return .failed
      case .cancelled:
        tracking = false
        isTerminal = true
        return .cancelled
      case .entered, .exited:
        return .none
      }
    case .tick(let timestamp, let position, _):
      guard tracking else { return .none }
      return evaluateProgress(position: position, timestamp: timestamp)
    case .magnify, .rotate:
      return .none
    }
  }

  private func evaluateProgress(position: SIMD2<Float>, timestamp: Double) -> GestureTransition {
    let d = position - startPosition
    if (d.x * d.x + d.y * d.y) > maximumDistanceSq {
      tracking = false
      isTerminal = true
      return .failed
    }
    if (timestamp - startTime) >= minimumDuration {
      tracking = false
      hasRecognized = true
      isTerminal = true
      return .ended(true)
    }
    return .none
  }

  internal func reset() {
    tracking = false
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? LongPressGestureRecognizer,
      prev.tracking,
      !prev.isTerminal
    else { return }
    tracking = true
    startPosition = prev.startPosition
    startTime = prev.startTime
    hasRecognized = prev.hasRecognized
  }
}

// MARK: - DragGesture Recognizer

@AppActor
internal final class DragGestureRecognizer: AnyGestureRecognizer {
  private let minimumDistanceSq: Float
  private let coordinateSpace: CoordinateSpace
  private var tracking = false
  private var startGlobal: SIMD2<Float> = .zero
  private var lastGlobal: SIMD2<Float> = .zero
  private var lastTime: Double = 0
  private var velocity: SIMD2<Float> = .zero
  private var velocityTracker = VelocityTracker()
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(minimumDistance: Float, coordinateSpace: CoordinateSpace) {
    self.minimumDistanceSq = minimumDistance * minimumDistance
    self.coordinateSpace = coordinateSpace
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    guard !isTerminal else { return .none }
    guard case .pointer(let event, let rect, _) = input else { return .none }
    let button = event.button ?? .primary
    switch event.phase {
    case .down:
      guard button == .primary else {
        isTerminal = true
        return .failed
      }
      tracking = true
      startGlobal = event.position
      lastGlobal = event.position
      lastTime = event.timestamp
      velocity = .zero
      velocityTracker.reset()
      velocityTracker.addSample(
        position: SIMD2(Double(event.position.x), Double(event.position.y)),
        at: event.timestamp
      )
      if minimumDistanceSq <= 0 {
        hasRecognized = true
        return .changed(makeValue(event: event, rect: rect, spaceOrigin: spaceOrigin))
      }
      return .none
    case .moved:
      guard tracking else { return .none }
      velocityTracker.addSample(
        position: SIMD2(Double(event.position.x), Double(event.position.y)),
        at: event.timestamp
      )
      let trackedVel = velocityTracker.velocity(at: event.timestamp)
      velocity = SIMD2(Float(trackedVel.x), Float(trackedVel.y))
      lastGlobal = event.position
      lastTime = event.timestamp
      if !hasRecognized {
        let travel = event.position - startGlobal
        guard (travel.x * travel.x + travel.y * travel.y) >= minimumDistanceSq else {
          return .none
        }
        hasRecognized = true
      }
      return .changed(makeValue(event: event, rect: rect, spaceOrigin: spaceOrigin))
    case .up:
      guard tracking else { return .none }
      tracking = false
      isTerminal = true
      velocityTracker.addSample(
        position: SIMD2(Double(event.position.x), Double(event.position.y)),
        at: event.timestamp
      )
      let trackedVel = velocityTracker.velocity(at: event.timestamp)
      velocity = SIMD2(Float(trackedVel.x), Float(trackedVel.y))
      let travel = event.position - startGlobal
      if hasRecognized || (travel.x * travel.x + travel.y * travel.y) >= minimumDistanceSq {
        hasRecognized = true
        return .ended(makeValue(event: event, rect: rect, spaceOrigin: spaceOrigin))
      }
      return .failed
    case .cancelled:
      tracking = false
      isTerminal = true
      velocityTracker.reset()
      return .cancelled
    case .entered, .exited:
      return .none
    }
  }

  private func makeValue(
    event: PointerEvent,
    rect: LayoutRect,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> DragGesture.Value {
    let origin: SIMD2<Float>
    switch coordinateSpace.backing {
    case .global:
      origin = .zero
    case .local:
      origin = SIMD2(rect.x, rect.y)
    case .named:
      origin = spaceOrigin(coordinateSpace)
    }
    let startLoc = startGlobal - origin
    let loc = event.position - origin
    let predicted = SIMD2<Float>(
      Float(DecayCurve.fast.project(from: Double(loc.x), velocity: Double(velocity.x))),
      Float(DecayCurve.fast.project(from: Double(loc.y), velocity: Double(velocity.y)))
    )
    return DragGesture.Value(
      time: event.timestamp,
      location: loc,
      startLocation: startLoc,
      velocity: velocity,
      predictedEndLocation: predicted
    )
  }

  internal func reset() {
    tracking = false
    velocity = .zero
    velocityTracker.reset()
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? DragGestureRecognizer,
      prev.tracking,
      !prev.isTerminal
    else { return }
    tracking = true
    startGlobal = prev.startGlobal
    lastGlobal = prev.lastGlobal
    lastTime = prev.lastTime
    velocity = prev.velocity
    velocityTracker = prev.velocityTracker
    hasRecognized = prev.hasRecognized
  }
}

// MARK: - Magnify & Rotate Recognizers

@AppActor
internal final class MagnifyGestureRecognizer: AnyGestureRecognizer {
  private let minimumScaleDelta: Float
  private var scale: Float = 1.0
  private var startLocation: SIMD2<Float> = .zero
  private var active = false
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(minimumScaleDelta: Float) {
    self.minimumScaleDelta = minimumScaleDelta
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    _ = spaceOrigin
    guard case .magnify(let delta, let position, let phase, let timestamp) = input else {
      return .none
    }
    if phase == .cancelled {
      reset()
      return .cancelled
    }
    if !active {
      active = true
      scale = 1.0
      startLocation = position
    }
    scale = max(scale + delta, 0.01)
    let value = MagnifyGesture.Value(
      time: timestamp,
      magnification: scale,
      velocity: delta,
      startLocation: startLocation
    )
    if phase == .ended {
      let didRecognize = hasRecognized || abs(scale - 1.0) >= minimumScaleDelta
      reset()
      return didRecognize ? .ended(value) : .failed
    }
    if abs(scale - 1.0) >= minimumScaleDelta {
      hasRecognized = true
      return .changed(value)
    }
    return .none
  }

  internal func reset() {
    scale = 1.0
    active = false
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? MagnifyGestureRecognizer, prev.active, !prev.isTerminal else {
      return
    }
    scale = prev.scale
    startLocation = prev.startLocation
    active = true
    hasRecognized = prev.hasRecognized
  }
}

@AppActor
internal final class RotateGestureRecognizer: AnyGestureRecognizer {
  private let minimumAngleRadians: Double
  private var rotation: Angle = .zero
  private var startLocation: SIMD2<Float> = .zero
  private var active = false
  internal private(set) var isTerminal = false
  internal private(set) var hasRecognized = false

  internal init(minimumAngleDelta: Angle) {
    self.minimumAngleRadians = abs(minimumAngleDelta.radians)
  }

  internal func handle(
    _ input: GestureInput,
    spaceOrigin: (CoordinateSpace) -> SIMD2<Float>
  ) -> GestureTransition {
    _ = spaceOrigin
    guard case .rotate(let delta, let position, let phase, let timestamp) = input else {
      return .none
    }
    if phase == .cancelled {
      reset()
      return .cancelled
    }
    if !active {
      active = true
      rotation = .zero
      startLocation = position
    }
    rotation += delta
    let value = RotateGesture.Value(
      time: timestamp,
      rotation: rotation,
      velocity: delta,
      startLocation: startLocation
    )
    if phase == .ended {
      let didRecognize = hasRecognized || abs(rotation.radians) >= minimumAngleRadians
      reset()
      return didRecognize ? .ended(value) : .failed
    }
    if abs(rotation.radians) >= minimumAngleRadians {
      hasRecognized = true
      return .changed(value)
    }
    return .none
  }

  internal func reset() {
    rotation = .zero
    active = false
    isTerminal = false
    hasRecognized = false
  }

  internal func adoptInFlightState(from previous: any AnyGestureRecognizer) {
    guard let prev = previous as? RotateGestureRecognizer, prev.active, !prev.isTerminal else {
      return
    }
    rotation = prev.rotation
    startLocation = prev.startLocation
    active = true
    hasRecognized = prev.hasRecognized
  }
}
