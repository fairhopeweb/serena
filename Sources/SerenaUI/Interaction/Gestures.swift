internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Gesture Protocol, Mask, Priority, & Phase

/// Composable declarative input gesture protocol.
public protocol Gesture: Sendable {
  associatedtype Value: Sendable
}

/// Internal builder interface lowering any `Gesture` into a stateful `@AppActor` recognizer.
internal protocol AnyGestureBuildable: Gesture {
  @AppActor
  func makeRecognizer() -> any AnyGestureRecognizer
}

/// Bitmask controlling how a gesture interacts with gestures on descendant subviews.
@frozen
public struct GestureMask: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let none = Self([])
  public static let gesture = Self(rawValue: 1 << 0)
  public static let subviews = Self(rawValue: 1 << 1)
  public static let all: Self = [.gesture, .subviews]
}

/// Lifecycle phase used when dispatching synthetic or continuous magnification/rotation gestures.
@frozen
public enum GestureInputPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case began = 0
  case changed = 1
  case ended = 2
  case cancelled = 3
}

internal enum GesturePriority: UInt8, Sendable, Equatable {
  case normal = 0
  case simultaneous = 1
  case high = 2
}

/// Type-erased gesture attachment stored on `StylePatch` and `ActionRecord`.
package final class GestureAttachment: Sendable {
  internal let priority: GesturePriority
  internal let mask: GestureMask
  internal let isScoped: Bool
  internal let buildRecognizer: @AppActor @Sendable () -> any AnyGestureRecognizer

  internal init(
    priority: GesturePriority,
    mask: GestureMask,
    isScoped: Bool = false,
    buildRecognizer: @escaping @AppActor @Sendable () -> any AnyGestureRecognizer
  ) {
    self.priority = priority
    self.mask = mask
    self.isScoped = isScoped
    self.buildRecognizer = buildRecognizer
  }

  @AppActor
  internal func scoped(with layer: EnvironmentScopeLayer) -> GestureAttachment {
    if isScoped { return self }
    let baseBuilder = buildRecognizer
    return GestureAttachment(priority: priority, mask: mask, isScoped: true) {
      EnvironmentScopedGestureRecognizer(base: baseBuilder(), layer: layer)
    }
  }
}

// MARK: - Concrete Gestures

/// Recognizes one or more sequential primary taps within 400 ms.
@frozen
public struct TapGesture: Gesture, BitwiseCopyable, Sendable, Equatable, Hashable {
  public typealias Value = Void
  public var count: Int

  @inlinable
  public init(count: Int = 1) {
    self.count = max(count, 1)
  }
}

/// Recognizes a sustained primary press lasting at least `minimumDuration` seconds without drifting
/// more than `maximumDistance` logical points.
@frozen
public struct LongPressGesture: Gesture, BitwiseCopyable, Sendable, Equatable, Hashable {
  public typealias Value = Bool
  public var minimumDuration: Double
  public var maximumDistance: Float

  @inlinable
  public init(minimumDuration: Double = 0.5, maximumDistance: Float = 10) {
    self.minimumDuration = minimumDuration.isFinite ? max(minimumDuration, 0.0) : 0.5
    self.maximumDistance = maximumDistance.isFinite ? max(maximumDistance, 0.0) : 10.0
  }
}

/// Recognizes a pointer drag moving at least `minimumDistance` points in `coordinateSpace`.
public struct DragGesture: Gesture, Sendable, Equatable, Hashable {
  public struct Value: Sendable, Equatable {
    public var time: Double
    public var location: SIMD2<Float>
    public var startLocation: SIMD2<Float>
    public var translation: SIMD2<Float>
    public var velocity: SIMD2<Float>
    public var predictedEndLocation: SIMD2<Float>
    public var predictedEndTranslation: SIMD2<Float>

    public init(
      time: Double,
      location: SIMD2<Float>,
      startLocation: SIMD2<Float>,
      velocity: SIMD2<Float> = .zero,
      predictedEndLocation: SIMD2<Float>? = nil
    ) {
      self.time = time.isFinite ? time : 0.0
      self.location = location
      self.startLocation = startLocation
      self.translation = location - startLocation
      self.velocity = SIMD2(
        velocity.x.isFinite ? velocity.x : 0.0,
        velocity.y.isFinite ? velocity.y : 0.0
      )
      let predicted = predictedEndLocation ?? location
      self.predictedEndLocation = predicted
      self.predictedEndTranslation = predicted - startLocation
    }
  }

  public var minimumDistance: Float
  public var coordinateSpace: CoordinateSpace

  public init(minimumDistance: Float = 10, coordinateSpace: CoordinateSpace = .local) {
    self.minimumDistance = minimumDistance.isFinite ? max(minimumDistance, 0.0) : 10.0
    self.coordinateSpace = coordinateSpace
  }
}

/// Recognizes pinch-to-zoom magnification gestures (`HostEvent.magnify`).
@frozen
public struct MagnifyGesture: Gesture, BitwiseCopyable, Sendable, Equatable, Hashable {
  @frozen
  public struct Value: BitwiseCopyable, Sendable, Equatable {
    public var time: Double
    public var magnification: Float
    public var velocity: Float
    public var startLocation: SIMD2<Float>

    public init(
      time: Double,
      magnification: Float,
      velocity: Float = 0.0,
      startLocation: SIMD2<Float> = .zero
    ) {
      self.time = time.isFinite ? time : 0.0
      self.magnification = magnification.isFinite ? max(magnification, 0.01) : 1.0
      self.velocity = velocity.isFinite ? velocity : 0.0
      self.startLocation = startLocation
    }
  }

  public var minimumScaleDelta: Float

  @inlinable
  public init(minimumScaleDelta: Float = 0.01) {
    self.minimumScaleDelta = minimumScaleDelta.isFinite ? max(minimumScaleDelta, 0.0) : 0.01
  }
}

/// Recognizes two-dimensional rotation gestures around a pointer location.
@frozen
public struct RotateGesture: Gesture, BitwiseCopyable, Sendable, Equatable, Hashable {
  @frozen
  public struct Value: BitwiseCopyable, Sendable, Equatable {
    public var time: Double
    public var rotation: Angle
    public var velocity: Angle
    public var startLocation: SIMD2<Float>

    public init(
      time: Double,
      rotation: Angle,
      velocity: Angle = .zero,
      startLocation: SIMD2<Float> = .zero
    ) {
      self.time = time.isFinite ? time : 0.0
      self.rotation = rotation
      self.velocity = velocity
      self.startLocation = startLocation
    }
  }

  public var minimumAngleDelta: Angle

  @inlinable
  public init(minimumAngleDelta: Angle = .degrees(1)) {
    self.minimumAngleDelta = Angle(radians: abs(minimumAngleDelta.radians))
  }
}

// MARK: - Gesture Modifiers & Combinators

/// Gesture wrapper invoking an `.onChanged` callback whenever the base gesture's value updates.
public struct ChangedGesture<Base: Gesture>: Gesture {
  public typealias Value = Base.Value
  public let base: Base
  public let action: @AppActor @Sendable (Value) -> Void

  public init(base: Base, action: @escaping @AppActor @Sendable (Value) -> Void) {
    self.base = base
    self.action = action
  }
}

/// Gesture wrapper invoking an `.onEnded` callback when the base gesture finishes recognizing.
public struct EndedGesture<Base: Gesture>: Gesture {
  public typealias Value = Base.Value
  public let base: Base
  public let action: @AppActor @Sendable (Value) -> Void

  public init(base: Base, action: @escaping @AppActor @Sendable (Value) -> Void) {
    self.base = base
    self.action = action
  }
}

/// Gesture combinator running `first` and `second` concurrently on the same input stream.
public struct SimultaneousGesture<First: Gesture, Second: Gesture>: Gesture {
  public struct Value: Sendable {
    public var first: First.Value?
    public var second: Second.Value?

    public init(first: First.Value? = nil, second: Second.Value? = nil) {
      self.first = first
      self.second = second
    }
  }

  public let first: First
  public let second: Second

  public init(_ first: First, _ second: Second) {
    self.first = first
    self.second = second
  }
}

extension SimultaneousGesture.Value: Equatable
where First.Value: Equatable, Second.Value: Equatable {}

/// Gesture combinator requiring `first` to complete before activating `second`.
public struct SequenceGesture<First: Gesture, Second: Gesture>: Gesture {
  public enum Value: Sendable {
    case first(First.Value)
    case second(First.Value, Second.Value?)
  }

  public let first: First
  public let second: Second

  public init(_ first: First, _ second: Second) {
    self.first = first
    self.second = second
  }
}

extension SequenceGesture.Value: Equatable
where First.Value: Equatable, Second.Value: Equatable {}

/// Gesture combinator giving `first` precedence over `second`; `second` succeeds only if `first`
/// fails to recognize.
public struct ExclusiveGesture<First: Gesture, Second: Gesture>: Gesture {
  public enum Value: Sendable {
    case first(First.Value)
    case second(Second.Value)
  }

  public let first: First
  public let second: Second

  public init(_ first: First, _ second: Second) {
    self.first = first
    self.second = second
  }
}

extension ExclusiveGesture.Value: Equatable
where First.Value: Equatable, Second.Value: Equatable {}

extension Gesture {
  /// Adds an action to perform when this gesture's value updates.
  public func onChanged(
    _ action: @escaping @AppActor @Sendable (Value) -> Void
  ) -> ChangedGesture<Self> {
    ChangedGesture(base: self, action: action)
  }

  /// Adds an action to perform when this gesture finishes recognizing.
  public func onEnded(
    _ action: @escaping @AppActor @Sendable (Value) -> Void
  ) -> EndedGesture<Self> {
    EndedGesture(base: self, action: action)
  }

  /// Combines this gesture with `other` so both recognize simultaneously.
  public func simultaneously<Other: Gesture>(
    with other: Other
  ) -> SimultaneousGesture<Self, Other> {
    SimultaneousGesture(self, other)
  }

  /// Sequences this gesture before `other` so `other` activates only after `self` ends.
  public func sequenced<Other: Gesture>(
    before other: Other
  ) -> SequenceGesture<Self, Other> {
    SequenceGesture(self, other)
  }

  /// Combines this gesture exclusively before `other` so only one recognizes.
  public func exclusively<Other: Gesture>(
    before other: Other
  ) -> ExclusiveGesture<Self, Other> {
    ExclusiveGesture(self, other)
  }
}

// MARK: - View Gesture Modifiers

extension View {
  /// Attaches `gesture` to this view with normal priority (child gestures take precedence).
  public func gesture<T: Gesture>(
    _ gesture: T,
    including mask: GestureMask = .all
  ) -> StyledView {
    attachGesture(gesture, priority: .normal, mask: mask)
  }

  /// Attaches `gesture` to run simultaneously alongside gestures on this view or its children.
  public func simultaneousGesture<T: Gesture>(
    _ gesture: T,
    including mask: GestureMask = .all
  ) -> StyledView {
    attachGesture(gesture, priority: .simultaneous, mask: mask)
  }

  /// Attaches `gesture` with higher priority than gestures on descendant views.
  public func highPriorityGesture<T: Gesture>(
    _ gesture: T,
    including mask: GestureMask = .all
  ) -> StyledView {
    attachGesture(gesture, priority: .high, mask: mask)
  }

  private func attachGesture<T: Gesture>(
    _ gesture: T,
    priority: GesturePriority,
    mask: GestureMask
  ) -> StyledView {
    let attachment = GestureAttachment(priority: priority, mask: mask) {
      if let buildable = gesture as? any AnyGestureBuildable {
        return buildable.makeRecognizer()
      }
      return NoOpGestureRecognizer()
    }
    return updatingStyle { patch in
      patch.gestures.append(attachment)
      patch.assigned.insert(.gestures)
    }
  }
}

// MARK: - AnyGestureBuildable Conformances

extension TapGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    TapGestureRecognizer(count: count)
  }
}

extension LongPressGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    LongPressGestureRecognizer(minimumDuration: minimumDuration, maximumDistance: maximumDistance)
  }
}

extension DragGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    DragGestureRecognizer(minimumDistance: minimumDistance, coordinateSpace: coordinateSpace)
  }
}

extension MagnifyGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    MagnifyGestureRecognizer(minimumScaleDelta: minimumScaleDelta)
  }
}

extension RotateGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    RotateGestureRecognizer(minimumAngleDelta: minimumAngleDelta)
  }
}

extension ChangedGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    let baseRec = (base as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    return ChangedGestureRecognizer<Base.Value>(base: baseRec, action: action)
  }
}

extension EndedGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    let baseRec = (base as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    return EndedGestureRecognizer<Base.Value>(base: baseRec, action: action)
  }
}

extension SimultaneousGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    let f = (first as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    let s = (second as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    return SimultaneousGestureRecognizer<First, Second>(first: f, second: s)
  }
}

extension SequenceGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    let f = (first as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    let s = (second as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    return SequenceGestureRecognizer<First, Second>(first: f, second: s)
  }
}

extension ExclusiveGesture: AnyGestureBuildable {
  @AppActor
  internal func makeRecognizer() -> any AnyGestureRecognizer {
    let f = (first as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    let s = (second as? any AnyGestureBuildable)?.makeRecognizer() ?? NoOpGestureRecognizer()
    return ExclusiveGestureRecognizer<First, Second>(first: f, second: s)
  }
}
