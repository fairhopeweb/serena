internal import SerenaCore
internal import SerenaLayout

@usableFromInline
internal enum CoreScalarLane: Int, CaseIterable, BitwiseCopyable, Sendable {
  case opacity = 0
  case scale = 1
  case rotation = 2
  case cornerRadius = 3
  case blur = 4

  @inline(__always)
  var property: MotionProperty {
    switch self {
    case .opacity: .opacity
    case .scale: .scale
    case .rotation: .rotation
    case .cornerRadius: .cornerRadius
    case .blur: .blur
    }
  }

  @inline(__always)
  var usesFadeSpec: Bool {
    self == .opacity
  }

  @inline(__always)
  func value(from target: SceneTargetNode) -> Double {
    switch self {
    case .opacity: target.opacity
    case .scale: target.scale.x
    case .rotation: target.rotation
    case .cornerRadius: abs(target.cornerRadii.x)
    case .blur: target.blur
    }
  }
}

@usableFromInline
internal enum ExtendedScalarLane: Int, CaseIterable, BitwiseCopyable, Sendable {
  case scaleY = 0
  case offsetX = 1
  case offsetY = 2
  case cornerRadiusTR = 3
  case cornerRadiusBR = 4
  case cornerRadiusBL = 5
  case borderWidth = 6
  case shadowSigma = 7
  case shadowOffsetX = 8
  case shadowOffsetY = 9
  case backdropBlur = 10

  @inline(__always)
  var property: MotionProperty {
    switch self {
    case .scaleY: .scaleY
    case .offsetX: .offsetX
    case .offsetY: .offsetY
    case .cornerRadiusTR: .cornerRadiusTR
    case .cornerRadiusBR: .cornerRadiusBR
    case .cornerRadiusBL: .cornerRadiusBL
    case .borderWidth: .borderWidth
    case .shadowSigma: .shadowSigma
    case .shadowOffsetX: .shadowOffsetX
    case .shadowOffsetY: .shadowOffsetY
    case .backdropBlur: .backdropBlur
    }
  }

  @inline(__always)
  func value(from target: SceneTargetNode) -> Double {
    switch self {
    case .scaleY: target.scale.y
    case .offsetX: target.offset.x
    case .offsetY: target.offset.y
    case .cornerRadiusTR: abs(target.cornerRadii.y)
    case .cornerRadiusBR: abs(target.cornerRadii.z)
    case .cornerRadiusBL: abs(target.cornerRadii.w)
    case .borderWidth: target.borderWidth
    case .shadowSigma: target.shadowSigma
    case .shadowOffsetX: target.shadowOffset.x
    case .shadowOffsetY: target.shadowOffset.y
    case .backdropBlur: target.backdropBlur
    }
  }
}

@usableFromInline
internal enum ExtendedColorLane: Int, CaseIterable, BitwiseCopyable, Sendable {
  case border = 0
  case shadow = 1
  case foreground = 2

  @inline(__always)
  var properties: (MotionProperty, MotionProperty, MotionProperty, MotionProperty) {
    switch self {
    case .border: (.borderR, .borderG, .borderB, .borderA)
    case .shadow: (.shadowR, .shadowG, .shadowB, .shadowA)
    case .foreground: (.foregroundR, .foregroundG, .foregroundB, .foregroundA)
    }
  }

  @inline(__always)
  func value(from target: SceneTargetNode) -> Color {
    switch self {
    case .border: target.borderColor
    case .shadow: target.shadowColor
    case .foreground: target.foregroundColor
    }
  }
}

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
    if spatialSpec.isInstantWithoutDelay && fadeSpec.isInstantWithoutDelay && !hasExt {
      return
    }
    let id = target.id
    var ext = hasExt ? (extendedTracks[id] ?? .unallocated) : .unallocated
    var mutated = false

    for lane in ExtendedScalarLane.allCases {
      let prevValue = lane.value(from: previous)
      let nextValue = lane.value(from: target)
      guard nextValue != prevValue else { continue }
      var trackIdx = ext[lane]
      if animateScalarSlot(
        id: id, slot: &trackIdx, property: lane.property,
        from: prevValue, to: nextValue, spec: spatialSpec, at: time
      ) {
        ext[lane] = trackIdx
        mutated = true
      }
    }

    for lane in ExtendedColorLane.allCases {
      let prevColor = lane.value(from: previous)
      let nextColor = lane.value(from: target)
      guard nextColor != prevColor else { continue }
      var colorSlots = ext[lane]
      if animateColorSlot(
        id: id, slots: &colorSlots, props: lane.properties,
        from: prevColor, to: nextColor, spec: fadeSpec, at: time
      ) {
        ext[lane] = colorSlots
        mutated = true
      }
    }

    if target.contentTransitionGeneration != previous.contentTransitionGeneration {
      if animateContentTransitionSlot(
        id: id, slot: &ext.contentTransition,
        spec: target.isShapeTransition ? spatialSpec : fadeSpec, at: time
      ) {
        mutated = true
      }
    }

    if mutated {
      extendedTracks[id] = ext
      records[slot].hasExtendedTracks = 1
    }
  }

  internal mutating func animateScalarSlot(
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

  internal mutating func animateColorSlot(
    id: MotionNodeID,
    slots: inout SIMD4<Int32>,
    props: (MotionProperty, MotionProperty, MotionProperty, MotionProperty),
    from prevColor: Color,
    to nextColor: Color,
    spec: MotionAnimationSpec,
    at time: Double
  ) -> Bool {
    guard !spec.isInstantWithoutDelay || slots.x >= 0 else { return false }
    if slots.x < 0 {
      let prevLab = OKLabColor(prevColor)
      slots = SIMD4(
        store.setReturningTrackIndex(node: id, property: props.0, value: prevLab.l, at: time),
        store.setReturningTrackIndex(node: id, property: props.1, value: prevLab.a, at: time),
        store.setReturningTrackIndex(node: id, property: props.2, value: prevLab.b, at: time),
        store.setReturningTrackIndex(node: id, property: props.3, value: prevLab.alpha, at: time)
      )
    }
    let nextLab = OKLabColor(nextColor)
    _ = store.animate(node: id, property: props.0, to: nextLab.l, spec: spec, at: time)
    _ = store.animate(node: id, property: props.1, to: nextLab.a, spec: spec, at: time)
    _ = store.animate(node: id, property: props.2, to: nextLab.b, spec: spec, at: time)
    _ = store.animate(node: id, property: props.3, to: nextLab.alpha, spec: spec, at: time)
    return true
  }

  private mutating func animateContentTransitionSlot(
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
}
