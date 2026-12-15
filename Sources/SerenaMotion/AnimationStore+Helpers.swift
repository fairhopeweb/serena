package import SerenaCore
package import SerenaLayout

extension AnimationStore {
  /// Sets `node`'s layout frame immediately using independent per-edge tracks
  /// (`left = .x`, `top = .y`, `right = .right`, `bottom = .bottom`).
  package mutating func setRect(node: MotionNodeID, rect: LayoutRect, at timestamp: Double? = nil) {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite else {
      return
    }
    set(node: node, property: .x, value: Double(rect.x), at: timestamp)
    set(node: node, property: .y, value: Double(rect.y), at: timestamp)
    set(node: node, property: .right, value: Double(rect.x + rect.width), at: timestamp)
    set(node: node, property: .bottom, value: Double(rect.y + rect.height), at: timestamp)
  }

  /// Animates `node`'s layout frame as four independent edge springs so stationary edges never
  /// jiggle while opposite edges move.
  package mutating func animateRect(
    node: MotionNodeID,
    to rect: LayoutRect,
    curve: MotionCurve = .spring(.snappy),
    delay: Double = 0.0,
    at timestamp: Double? = nil
  ) {
    animateRect(
      node: node,
      to: rect,
      horizontalCurve: curve,
      verticalCurve: curve,
      delay: delay,
      at: timestamp
    )
  }

  /// Animates `node`'s layout frame using a full `MotionAnimationSpec`.
  package mutating func animateRect(
    node: MotionNodeID,
    to rect: LayoutRect,
    spec: MotionAnimationSpec,
    at timestamp: Double? = nil
  ) {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite else {
      return
    }
    let left = Double(rect.x)
    let top = Double(rect.y)
    let right = Double(rect.x + rect.width)
    let bottom = Double(rect.y + rect.height)
    _ = animate(node: node, property: .x, to: left, spec: spec, at: timestamp)
    _ = animate(node: node, property: .y, to: top, spec: spec, at: timestamp)
    _ = animate(node: node, property: .right, to: right, spec: spec, at: timestamp)
    _ = animate(node: node, property: .bottom, to: bottom, spec: spec, at: timestamp)
  }

  /// Animates `node`'s layout frame with separate horizontal and vertical edge curves.
  package mutating func animateRect(
    node: MotionNodeID,
    to rect: LayoutRect,
    horizontalCurve: MotionCurve,
    verticalCurve: MotionCurve,
    delay: Double = 0.0,
    at timestamp: Double? = nil
  ) {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite else {
      return
    }
    let left = Double(rect.x)
    let top = Double(rect.y)
    let right = Double(rect.x + rect.width)
    let bottom = Double(rect.y + rect.height)
    animate(node: node, property: .x, to: left, curve: horizontalCurve, delay: delay, at: timestamp)
    animate(node: node, property: .y, to: top, curve: verticalCurve, delay: delay, at: timestamp)
    animate(
      node: node,
      property: .right,
      to: right,
      curve: horizontalCurve,
      delay: delay,
      at: timestamp
    )
    animate(
      node: node,
      property: .bottom,
      to: bottom,
      curve: verticalCurve,
      delay: delay,
      at: timestamp
    )
  }

  /// Reads `node`'s current `LayoutRect` from per-edge tracks (falling back to `.width`/`.height`).
  package func rect(node: MotionNodeID) -> LayoutRect? {
    guard let left = value(node: node, property: .x),
      let top = value(node: node, property: .y)
    else {
      return nil
    }
    let width: Double
    if let right = value(node: node, property: .right) {
      width = max(0.0, right - left)
    } else if let directWidth = value(node: node, property: .width) {
      width = max(0.0, directWidth)
    } else {
      return nil
    }
    let height: Double
    if let bottom = value(node: node, property: .bottom) {
      height = max(0.0, bottom - top)
    } else if let directHeight = value(node: node, property: .height) {
      height = max(0.0, directHeight)
    } else {
      return nil
    }
    return LayoutRect(x: Float(left), y: Float(top), width: Float(width), height: Float(height))
  }

  /// Sets `node`'s fill color immediately, storing premultiplied `OKLab` lanes across
  /// `.fillR` (`L·α`), `.fillG` (`a·α`), `.fillB` (`b·α`), and `.fillA` (`α`).
  package mutating func setColor(node: MotionNodeID, color: Color, at timestamp: Double? = nil) {
    let lab = OKLabColor(color)
    set(node: node, property: .fillR, value: lab.l, at: timestamp)
    set(node: node, property: .fillG, value: lab.a, at: timestamp)
    set(node: node, property: .fillB, value: lab.b, at: timestamp)
    set(node: node, property: .fillA, value: lab.alpha, at: timestamp)
  }

  /// Animates `node`'s fill color in premultiplied `OKLab` space for smooth perceptual transitions.
  package mutating func animateColor(
    node: MotionNodeID,
    to color: Color,
    curve: MotionCurve = .spring(.snappy),
    delay: Double = 0.0,
    at timestamp: Double? = nil
  ) {
    let spec = MotionAnimationSpec(curve: curve, delay: delay)
    animateColor(node: node, to: color, spec: spec, at: timestamp)
  }

  /// Animates `node`'s fill color in premultiplied `OKLab` space using a full
  /// `MotionAnimationSpec`.
  package mutating func animateColor(
    node: MotionNodeID,
    to color: Color,
    spec: MotionAnimationSpec,
    at timestamp: Double? = nil
  ) {
    let lab = OKLabColor(color)
    _ = animate(node: node, property: .fillR, to: lab.l, spec: spec, at: timestamp)
    _ = animate(node: node, property: .fillG, to: lab.a, spec: spec, at: timestamp)
    _ = animate(node: node, property: .fillB, to: lab.b, spec: spec, at: timestamp)
    _ = animate(node: node, property: .fillA, to: lab.alpha, spec: spec, at: timestamp)
  }

  /// Reads `node`'s current premultiplied linear `Color` decoded from its premultiplied `OKLab`
  /// lanes.
  package func color(node: MotionNodeID) -> Color? {
    guard let l = value(node: node, property: .fillR),
      let a = value(node: node, property: .fillG),
      let b = value(node: node, property: .fillB),
      let alpha = value(node: node, property: .fillA)
    else {
      return nil
    }
    return OKLabColor(l: l, a: a, b: b, alpha: alpha).toColor()
  }
}
