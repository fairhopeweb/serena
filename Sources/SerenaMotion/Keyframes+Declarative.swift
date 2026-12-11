/// Type-erased keyframe entry emitted by `@KeyframeTrackContentBuilder`.
public struct AnyKeyframe<Value: KeyframeAnimatable>: Sendable {
  fileprivate let target: Value
  fileprivate let duration: Double
  fileprivate let kind: KeyframeSegmentKind
  fileprivate let spring: Spring
  fileprivate let startVelocity: Value?

  public init(
    target: Value,
    duration: Double,
    kind: KeyframeSegmentKind,
    spring: Spring = .snappy,
    startVelocity: Value? = nil
  ) {
    self.target = target
    self.duration = duration.isFinite ? max(duration, 0.0) : 0.0
    self.kind = kind
    self.spring = spring
    self.startVelocity = startVelocity
  }
}

public protocol KeyframeTrackContent: Sendable {
  associatedtype Value: KeyframeAnimatable
  func collectKeyframes() -> [AnyKeyframe<Value>]
}

/// Linearly interpolated keyframe segment.
public struct LinearKeyframe<Value: KeyframeAnimatable>: KeyframeTrackContent {
  private let target: Value
  private let duration: Double

  public init(_ target: Value, duration: Double) {
    self.target = target
    self.duration = duration.isFinite ? max(duration, 0.0) : 0.0
  }

  public func collectKeyframes() -> [AnyKeyframe<Value>] {
    [AnyKeyframe(target: target, duration: duration, kind: .linear)]
  }
}

/// Spring-driven keyframe segment inheriting velocity across knots.
public struct SpringKeyframe<Value: KeyframeAnimatable>: KeyframeTrackContent {
  private let target: Value
  private let duration: Double
  private let spring: Spring
  private let startVelocity: Value?

  public init(
    _ target: Value,
    duration: Double? = nil,
    spring: Spring = .snappy,
    startVelocity: Value? = nil
  ) {
    self.target = target
    self.duration =
      (duration ?? spring.duration).isFinite
      ? max(duration ?? spring.duration, 0.0) : spring.duration
    self.spring = spring
    self.startVelocity = startVelocity
  }

  public func collectKeyframes() -> [AnyKeyframe<Value>] {
    [
      AnyKeyframe(
        target: target,
        duration: duration,
        kind: .spring,
        spring: spring,
        startVelocity: startVelocity
      )
    ]
  }
}

/// Catmull-Rom C¹ cubic spline keyframe segment.
public struct CubicKeyframe<Value: KeyframeAnimatable>: KeyframeTrackContent {
  private let target: Value
  private let duration: Double
  private let startVelocity: Value?

  public init(_ target: Value, duration: Double, startVelocity: Value? = nil) {
    self.target = target
    self.duration = duration.isFinite ? max(duration, 0.0) : 0.0
    self.startVelocity = startVelocity
  }

  public func collectKeyframes() -> [AnyKeyframe<Value>] {
    [
      AnyKeyframe(
        target: target,
        duration: duration,
        kind: .cubic,
        startVelocity: startVelocity
      )
    ]
  }
}

/// Instantaneous jump keyframe setting the value without interpolating.
public struct MoveKeyframe<Value: KeyframeAnimatable>: KeyframeTrackContent {
  private let target: Value

  public init(_ target: Value) {
    self.target = target
  }

  public func collectKeyframes() -> [AnyKeyframe<Value>] {
    [AnyKeyframe(target: target, duration: 0.0, kind: .move)]
  }
}

@resultBuilder
public enum KeyframeTrackContentBuilder<Value: KeyframeAnimatable> {
  public static func buildExpression<K: KeyframeTrackContent>(
    _ expression: K
  ) -> [AnyKeyframe<Value>] where K.Value == Value {
    expression.collectKeyframes()
  }

  public static func buildBlock(_ components: [AnyKeyframe<Value>]...) -> [AnyKeyframe<Value>] {
    components.flatMap { $0 }
  }

  public static func buildOptional(_ component: [AnyKeyframe<Value>]?) -> [AnyKeyframe<Value>] {
    component ?? []
  }

  public static func buildEither(first component: [AnyKeyframe<Value>]) -> [AnyKeyframe<Value>] {
    component
  }

  public static func buildEither(second component: [AnyKeyframe<Value>]) -> [AnyKeyframe<Value>] {
    component
  }

  public static func buildArray(_ components: [[AnyKeyframe<Value>]]) -> [AnyKeyframe<Value>] {
    components.flatMap { $0 }
  }
}

/// Type-erased compiled track applied to a `Root` value inside `KeyframeTimeline`.
public struct AnyKeyframeTrack<Root: Sendable>: Sendable {
  package let duration: Double
  private let applyAt: @Sendable (inout Root, Double) -> Void

  internal init(duration: Double, applyAt: @escaping @Sendable (inout Root, Double) -> Void) {
    self.duration = duration
    self.applyAt = applyAt
  }

  package func apply(to value: inout Root, at elapsed: Double) {
    applyAt(&value, elapsed)
  }
}

/// Keyframe track animating one `KeyframeAnimatable` property of `Root`.
public struct KeyframeTrack<Root: Sendable, Value: KeyframeAnimatable>: Sendable {
  private let getValue: @Sendable (Root) -> Value
  private let setValue: @Sendable (inout Root, Value) -> Void
  private let keyframes: [AnyKeyframe<Value>]

  public init(
    _ keyPath: any WritableKeyPath<Root, Value> & Sendable,
    @KeyframeTrackContentBuilder<Value> content: () -> [AnyKeyframe<Value>]
  ) {
    self.getValue = { $0[keyPath: keyPath] }
    self.setValue = { $0[keyPath: keyPath] = $1 }
    self.keyframes = content()
  }

  public init(
    @KeyframeTrackContentBuilder<Value> content: () -> [AnyKeyframe<Value>]
  ) where Root == Value {
    self.getValue = { $0 }
    self.setValue = { $0 = $1 }
    self.keyframes = content()
  }

  /// Compiles this track against `initialRoot` into per-lane `ScalarKeyframeTrack`s.
  package func compile(initialRoot: Root) -> AnyKeyframeTrack<Root> {
    let initialLanes = getValue(initialRoot).encodeKeyframeLanes()
    let laneCount = max(Value.keyframeLaneCount, initialLanes.count)
    var laneKeyframes = Array(repeating: [ScalarKeyframe](), count: laneCount)
    for kf in keyframes {
      let targetLanes = kf.target.encodeKeyframeLanes()
      let velLanes = kf.startVelocity?.encodeKeyframeLanes()
      for lane in 0..<laneCount {
        let t = lane < targetLanes.count ? targetLanes[lane] : 0.0
        let v = velLanes.flatMap { lane < $0.count ? $0[lane] : nil }
        laneKeyframes[lane].append(
          ScalarKeyframe(
            target: t,
            duration: kf.duration,
            kind: kf.kind,
            spring: kf.spring,
            startVelocity: v
          )
        )
      }
    }
    var compiledTracks: [ScalarKeyframeTrack] = []
    compiledTracks.reserveCapacity(laneCount)
    var maxDuration = 0.0
    for lane in 0..<laneCount {
      let initVal = lane < initialLanes.count ? initialLanes[lane] : 0.0
      let track = ScalarKeyframeTrack(initialValue: initVal, keyframes: laneKeyframes[lane])
      maxDuration = max(maxDuration, track.totalDuration)
      compiledTracks.append(track)
    }
    let immutableTracks = compiledTracks
    let setter = setValue
    return AnyKeyframeTrack(duration: maxDuration) { root, elapsed in
      var outLanes: [Double] = []
      outLanes.reserveCapacity(immutableTracks.count)
      for track in immutableTracks {
        outLanes.append(track.sample(at: elapsed).value)
      }
      setter(&root, Value.decodeKeyframeLanes(outLanes))
    }
  }
}

/// Multi-track keyframe timeline evaluating all compiled `KeyframeTrack`s on a `Value`.
package struct KeyframeTimeline<Value: Sendable>: Sendable {
  package let initialValue: Value
  package let tracks: [AnyKeyframeTrack<Value>]
  package let duration: Double

  package init(initialValue: Value, tracks: [AnyKeyframeTrack<Value>]) {
    self.initialValue = initialValue
    self.tracks = tracks
    var maxDur = 0.0
    for track in tracks {
      maxDur = max(maxDur, track.duration)
    }
    self.duration = maxDur
  }

  /// Evaluates the interpolated `Value` at elapsed `time` (seconds).
  package func value(time: Double) -> Value {
    var result = initialValue
    for track in tracks {
      track.apply(to: &result, at: time)
    }
    return result
  }
}

@resultBuilder
public enum KeyframeTracksBuilder<Root: Sendable> {
  public static func buildExpression<V: KeyframeAnimatable>(
    _ track: KeyframeTrack<Root, V>
  ) -> [@Sendable (Root) -> AnyKeyframeTrack<Root>] {
    [{ initial in track.compile(initialRoot: initial) }]
  }

  public static func buildBlock(
    _ components: [@Sendable (Root) -> AnyKeyframeTrack<Root>]...
  ) -> [@Sendable (Root) -> AnyKeyframeTrack<Root>] {
    components.flatMap { $0 }
  }

  public static func buildOptional(
    _ component: [@Sendable (Root) -> AnyKeyframeTrack<Root>]?
  ) -> [@Sendable (Root) -> AnyKeyframeTrack<Root>] {
    component ?? []
  }

  public static func buildEither(
    first component: [@Sendable (Root) -> AnyKeyframeTrack<Root>]
  ) -> [@Sendable (Root) -> AnyKeyframeTrack<Root>] {
    component
  }

  public static func buildEither(
    second component: [@Sendable (Root) -> AnyKeyframeTrack<Root>]
  ) -> [@Sendable (Root) -> AnyKeyframeTrack<Root>] {
    component
  }
}
