public import SerenaMotion
internal import SerenaRuntime

/// Opt a value-type shape into render-thread interpolation. The shape is copied for each
/// sample, with only `animatableData` changing. Geometry must depend on the value snapshot.
public protocol Animatable: Sendable {
  associatedtype AnimatableData: KeyframeAnimatable
  var animatableData: AnimatableData { get set }
}

extension Animatable where Self: Shape {
  internal func animation(_ paint: ShapePaint) -> CanvasAnimation? {
    let lanes = animatableData.encodeKeyframeLanes()
    guard !lanes.isEmpty, lanes.count == AnimatableData.keyframeLaneCount,
      lanes.allSatisfy(\.isFinite)
    else { return nil }
    return CanvasAnimation(type: ObjectIdentifier(Self.self), target: lanes) { sample in
      var shape = self
      shape.animatableData = AnimatableData.decodeKeyframeLanes(sample)
      var visual = NodeVisual()
      paint.apply(shape, to: &visual)
      let clip = visual.gradient != nil || visual.backdropBlurSigma > 0
      return (visual.canvasPrimitives, clip ? visual.clipShapePrimitives : nil)
    }
  }
}
