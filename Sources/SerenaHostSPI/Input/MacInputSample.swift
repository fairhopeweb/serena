/// Ordered samples sharing one native monitor and one wake-up channel per window.
package enum MacInputSample: BitwiseCopyable, Sendable {
  case scroll(MacScrollSample)
  case modifiersChanged(KeyModifiers)
  case magnify(MagnifyEvent)
  case pointer(PointerEvent)
  case panelFocus(Bool)
  case childFocused
  case childResigned
  case shortcut(KeyCode, UInt32, KeyModifiers, Bool, Double)
}

/// Event-time finite difference. Neither a first sample nor an idle gap has a useful velocity.
package struct ScrollVelocitySampler: Sendable {
  private var previousTime: Double?

  package init() {}

  package mutating func sample(
    _ delta: SIMD2<Float>, at time: Double, reset: Bool = false
  ) -> SIMD2<Float> {
    defer { previousTime = time }
    guard !reset, let previousTime, time > previousTime, time - previousTime <= 0.25 else {
      return .zero
    }
    let velocity = delta / Float(time - previousTime)
    return velocity.x.isFinite && velocity.y.isFinite ? velocity : .zero
  }
}
