internal import SerenaCore
internal import SerenaLayout

extension MotionScene {
  internal mutating func updateExtendedTracks(
    slot: Int,
    previous: SceneTargetNode,
    target: SceneTargetNode,
    spatialSpec: MotionAnimationSpec,
    fadeSpec: MotionAnimationSpec,
    at time: Double
  ) {
    let hasExt = records[slot].hasExtendedTracks != 0
    let flags = ExtendedDiffFlags(previous: previous, target: target)
    guard flags.any else { return }
    if spatialSpec.isInstantWithoutDelay && fadeSpec.isInstantWithoutDelay && !hasExt {
      return
    }
    let id = target.id
    var ext = hasExt ? (extendedTracks[id] ?? .unallocated) : .unallocated
    let mutated = applyExtendedDiffs(
      id: id, ext: &ext, flags: flags, previous: previous, target: target,
      spatialSpec: spatialSpec, fadeSpec: fadeSpec, at: time
    )
    if mutated {
      extendedTracks[id] = ext
      records[slot].hasExtendedTracks = 1
    }
  }

  private struct ExtendedDiffFlags {
    let scaleY: Bool
    let offset: Bool
    let radii: Bool
    let border: Bool
    let shadow: Bool
    let backdrop: Bool
    let content: Bool
    let foreground: Bool

    init(previous: SceneTargetNode, target: SceneTargetNode) {
      self.scaleY = target.scale.y != previous.scale.y
      self.offset = target.offset != previous.offset
      self.radii =
        abs(target.cornerRadii.y) != abs(previous.cornerRadii.y)
        || abs(target.cornerRadii.z) != abs(previous.cornerRadii.z)
        || abs(target.cornerRadii.w) != abs(previous.cornerRadii.w)
      self.border =
        target.borderColor != previous.borderColor || target.borderWidth != previous.borderWidth
      self.shadow =
        target.shadowColor != previous.shadowColor
        || target.shadowSigma != previous.shadowSigma
        || target.shadowOffset != previous.shadowOffset
      self.backdrop = target.backdropBlur != previous.backdropBlur
      self.content = target.contentTransitionGeneration != previous.contentTransitionGeneration
      self.foreground = target.foregroundColor != previous.foregroundColor
    }

    var any: Bool {
      scaleY || offset || radii || border || shadow || backdrop || content || foreground
    }
  }

  private mutating func applyExtendedDiffs(
    id: MotionNodeID,
    ext: inout ExtendedTrackSlots,
    flags: ExtendedDiffFlags,
    previous: SceneTargetNode,
    target: SceneTargetNode,
    spatialSpec: MotionAnimationSpec,
    fadeSpec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    var mutated = false
    if flags.scaleY {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.scaleY, property: .scaleY,
          from: previous.scale.y, to: target.scale.y, spec: spatialSpec, at: time
        ) || mutated
    }
    if flags.offset {
      mutated =
        animateExtOffset(
          id: id, ext: &ext, prev: previous.offset, next: target.offset,
          spec: spatialSpec, at: time
        ) || mutated
    }
    if flags.radii {
      mutated =
        animateExtRadii(
          id: id, ext: &ext, prev: previous.cornerRadii, next: target.cornerRadii,
          spec: spatialSpec, at: time
        ) || mutated
    }
    if flags.border {
      mutated =
        animateExtBorder(
          id: id, ext: &ext, prev: previous, next: target,
          spatialSpec: spatialSpec, fadeSpec: fadeSpec, at: time
        ) || mutated
    }
    if flags.shadow {
      mutated =
        animateExtShadow(
          id: id, ext: &ext, prev: previous, next: target,
          spatialSpec: spatialSpec, fadeSpec: fadeSpec, at: time
        ) || mutated
    }
    if flags.backdrop {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.backdropBlur, property: .backdropBlur,
          from: previous.backdropBlur, to: target.backdropBlur, spec: spatialSpec, at: time
        ) || mutated
    }
    if flags.content {
      mutated =
        animateExtContentTransition(
          id: id, slot: &ext.contentTransition, spec: fadeSpec, at: time
        ) || mutated
    }
    if flags.foreground {
      mutated =
        animateExtColor(
          id: id,
          r: &ext.foregroundR, g: &ext.foregroundG, b: &ext.foregroundB, a: &ext.foregroundA,
          props: (.foregroundR, .foregroundG, .foregroundB, .foregroundA),
          from: previous.foregroundColor, to: target.foregroundColor, spec: fadeSpec, at: time
        ) || mutated
    }
    return mutated
  }

  private mutating func animateExtOffset(
    id: MotionNodeID,
    ext: inout ExtendedTrackSlots,
    prev: SIMD2<Double>,
    next: SIMD2<Double>,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    var mutated = false
    if next.x != prev.x {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.offsetX, property: .offsetX,
          from: prev.x, to: next.x, spec: spec, at: time
        ) || mutated
    }
    if next.y != prev.y {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.offsetY, property: .offsetY,
          from: prev.y, to: next.y, spec: spec, at: time
        ) || mutated
    }
    return mutated
  }

  private mutating func animateExtContentTransition(
    id: MotionNodeID,
    slot: inout Int32,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    if !spec.isInstantWithoutDelay {
      slot = store.setReturningTrackIndex(
        node: id, property: .contentTransition, value: 0.0, at: time
      )
      _ = store.animate(node: id, property: .contentTransition, to: 1.0, spec: spec, at: time)
      return true
    }
    if slot >= 0 {
      store.set(node: id, property: .contentTransition, value: 1.0, at: time)
      return true
    }
    return false
  }

  private mutating func animateExtScalar(
    id: MotionNodeID,
    slot: inout Int32,
    property: MotionProperty,
    from previousValue: Double,
    to nextValue: Double,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    guard !spec.isInstantWithoutDelay || slot >= 0 else { return false }
    if slot < 0 {
      slot = store.setReturningTrackIndex(
        node: id, property: property, value: previousValue, at: time
      )
    }
    _ = store.animate(node: id, property: property, to: nextValue, spec: spec, at: time)
    return true
  }

  private mutating func animateExtRadii(
    id: MotionNodeID,
    ext: inout ExtendedTrackSlots,
    prev: SIMD4<Double>,
    next: SIMD4<Double>,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    var mutated = false
    if abs(next.y) != abs(prev.y) {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.cornerRadiusTR, property: .cornerRadiusTR,
          from: abs(prev.y), to: abs(next.y), spec: spec, at: time
        ) || mutated
    }
    if abs(next.z) != abs(prev.z) {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.cornerRadiusBR, property: .cornerRadiusBR,
          from: abs(prev.z), to: abs(next.z), spec: spec, at: time
        ) || mutated
    }
    if abs(next.w) != abs(prev.w) {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.cornerRadiusBL, property: .cornerRadiusBL,
          from: abs(prev.w), to: abs(next.w), spec: spec, at: time
        ) || mutated
    }
    return mutated
  }

  private mutating func animateExtBorder(
    id: MotionNodeID,
    ext: inout ExtendedTrackSlots,
    prev: SceneTargetNode,
    next: SceneTargetNode,
    spatialSpec: MotionAnimationSpec,
    fadeSpec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    var mutated = false
    if next.borderColor != prev.borderColor {
      mutated =
        animateExtColor(
          id: id,
          r: &ext.borderR, g: &ext.borderG, b: &ext.borderB, a: &ext.borderA,
          props: (.borderR, .borderG, .borderB, .borderA),
          from: prev.borderColor, to: next.borderColor, spec: fadeSpec, at: time
        ) || mutated
    }
    if next.borderWidth != prev.borderWidth {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.borderWidth, property: .borderWidth,
          from: prev.borderWidth, to: next.borderWidth, spec: spatialSpec, at: time
        ) || mutated
    }
    return mutated
  }

  private mutating func animateExtShadow(
    id: MotionNodeID,
    ext: inout ExtendedTrackSlots,
    prev: SceneTargetNode,
    next: SceneTargetNode,
    spatialSpec: MotionAnimationSpec,
    fadeSpec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    var mutated = false
    if next.shadowColor != prev.shadowColor {
      mutated =
        animateExtColor(
          id: id,
          r: &ext.shadowR, g: &ext.shadowG, b: &ext.shadowB, a: &ext.shadowA,
          props: (.shadowR, .shadowG, .shadowB, .shadowA),
          from: prev.shadowColor, to: next.shadowColor, spec: fadeSpec, at: time
        ) || mutated
    }
    if next.shadowSigma != prev.shadowSigma {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.shadowSigma, property: .shadowSigma,
          from: prev.shadowSigma, to: next.shadowSigma, spec: spatialSpec, at: time
        ) || mutated
    }
    if next.shadowOffset.x != prev.shadowOffset.x {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.shadowOffsetX, property: .shadowOffsetX,
          from: prev.shadowOffset.x, to: next.shadowOffset.x, spec: spatialSpec, at: time
        ) || mutated
    }
    if next.shadowOffset.y != prev.shadowOffset.y {
      mutated =
        animateExtScalar(
          id: id, slot: &ext.shadowOffsetY, property: .shadowOffsetY,
          from: prev.shadowOffset.y, to: next.shadowOffset.y, spec: spatialSpec, at: time
        ) || mutated
    }
    return mutated
  }

  private mutating func animateExtColor(
    id: MotionNodeID,
    r: inout Int32,
    g: inout Int32,
    b: inout Int32,
    a: inout Int32,
    props: (MotionProperty, MotionProperty, MotionProperty, MotionProperty),
    from prevColor: Color,
    to nextColor: Color,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    guard !spec.isInstantWithoutDelay || r >= 0 else { return false }
    if r < 0 {
      let prevLab = OKLab(prevColor)
      r = store.setReturningTrackIndex(node: id, property: props.0, value: prevLab.l, at: time)
      g = store.setReturningTrackIndex(node: id, property: props.1, value: prevLab.a, at: time)
      b = store.setReturningTrackIndex(node: id, property: props.2, value: prevLab.b, at: time)
      a = store.setReturningTrackIndex(node: id, property: props.3, value: prevLab.alpha, at: time)
    }
    let nextLab = OKLab(nextColor)
    _ = store.animate(node: id, property: props.0, to: nextLab.l, spec: spec, at: time)
    _ = store.animate(node: id, property: props.1, to: nextLab.a, spec: spec, at: time)
    _ = store.animate(node: id, property: props.2, to: nextLab.b, spec: spec, at: time)
    _ = store.animate(node: id, property: props.3, to: nextLab.alpha, spec: spec, at: time)
    return true
  }
}
