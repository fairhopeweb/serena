internal import SerenaCore
internal import SerenaLayout

private struct SampledExtendedVisuals {
  var borderColor: Color
  var borderWidth: Double
  var shadowColor: Color
  var shadowSigma: Double
  var shadowOffset: SIMD2<Double>
  var backdropBlur: Double
  var contentProgress: Double
  var foregroundColor: Color
}

extension MotionScene {
  internal static func squircleMask(for radii: SIMD4<Double>, previous: UInt8) -> UInt8 {
    var mask = previous
    if radii.x < 0.0 { mask |= 1 << 0 } else if radii.x > 0.0 { mask &= ~(1 << 0) }
    if radii.y < 0.0 { mask |= 1 << 1 } else if radii.y > 0.0 { mask &= ~(1 << 1) }
    if radii.z < 0.0 { mask |= 1 << 2 } else if radii.z > 0.0 { mask &= ~(1 << 2) }
    if radii.w < 0.0 { mask |= 1 << 3 } else if radii.w > 0.0 { mask &= ~(1 << 3) }
    return mask
  }

  internal func effectiveSpatialSpec(_ spec: MotionAnimationSpec) -> MotionAnimationSpec {
    if reducedMotion {
      return MotionAnimationSpec(
        curve: .instant,
        completionToken: spec.completionToken,
        completionCriteria: spec.completionCriteria
      )
    }
    return spec
  }

  internal func effectiveFadeSpec(_ spec: MotionAnimationSpec) -> MotionAnimationSpec {
    guard reducedMotion else { return spec }
    return MotionAnimationSpec(
      curve: effectivePresenceCurve(spec.curve),
      delay: 0.0,
      repeatCount: nil,
      repeatForever: false,
      autoreverses: false,
      initialVelocity: nil,
      blend: .merge,
      completionToken: spec.completionToken,
      completionCriteria: spec.completionCriteria
    )
  }

  internal func effectiveEnterSpec(target: SceneTargetNode) -> MotionAnimationSpec {
    let ep = target.transition.enter
    let baseCurve =
      ep.hasExplicitCurve
      ? ep.curve
      : (target.animation.curve.isInstant ? ep.curve : target.animation.curve)
    return MotionAnimationSpec(
      curve: effectivePresenceCurve(baseCurve),
      delay: reducedMotion ? 0.0 : target.animation.delay,
      completionToken: target.animation.completionToken,
      completionCriteria: target.animation.completionCriteria
    )
  }

  internal func effectiveExitSpec(
    endpoint: TransitionEndpoint,
    override: MotionAnimationSpec?
  ) -> MotionAnimationSpec {
    if let override {
      if override.curve.isInstant {
        return MotionAnimationSpec(
          curve: .instant,
          completionToken: override.completionToken,
          completionCriteria: override.completionCriteria
        )
      }
      let baseCurve = endpoint.hasExplicitCurve ? endpoint.curve : override.curve
      return MotionAnimationSpec(
        curve: effectivePresenceCurve(baseCurve),
        delay: reducedMotion ? 0.0 : override.delay,
        completionToken: override.completionToken,
        completionCriteria: override.completionCriteria
      )
    }
    return MotionAnimationSpec(curve: effectivePresenceCurve(endpoint.curve))
  }

  internal func effectivePresenceCurve(_ curve: MotionCurve) -> MotionCurve {
    let normalized: MotionCurve
    if case .decay = curve {
      normalized = .spring(.snappy)
    } else {
      normalized = curve
    }
    if !reducedMotion || normalized.isInstant {
      return normalized
    }
    if case .tween(let duration, _) = normalized, duration < reducedFadeDuration {
      return .easeInOut(duration: duration)
    }
    return .easeInOut(duration: reducedFadeDuration)
  }

  internal func resolvePresented(slot: Int) -> PresentedNode {
    let record = records[slot]
    let target = record.target
    if record.hasCoreTracks == 0 && record.hasExtendedTracks == 0 && record.hasLoops == 0
      && record.phase == .present
    {
      return PresentedNode(
        id: record.id,
        rect: target.rect,
        opacity: min(max(target.opacity, 0.0), 1.0),
        scale: target.scale,
        rotation: target.rotation,
        offset: target.offset,
        cornerRadii: target.cornerRadii,
        blur: max(0.0, target.blur),
        backdropBlur: max(0.0, target.backdropBlur),
        fill: target.fill,
        borderColor: target.borderColor,
        borderWidth: max(0.0, target.borderWidth),
        shadowColor: target.shadowColor,
        shadowSigma: max(0.0, target.shadowSigma),
        shadowOffset: target.shadowOffset,
        foregroundColor: target.foregroundColor,
        contentTransitionProgress: 1.0,
        phase: .present
      )
    }
    return resolveAnimatedPresented(record: record)
  }

  private func resolveAnimatedPresented(record: SceneNodeRecord) -> PresentedNode {
    let id = record.id
    let target = record.target
    let tracks = record.tracks
    let ext = record.hasExtendedTracks != 0 ? extendedTracks[id] : nil
    let p = min(
      max(readTrack(tracks.presence, property: .presence, fallback: 1.0, node: id), 0.0), 1.0
    )
    let baseRect = readTrackRect(tracks: tracks, fallback: target.rect, node: id)
    var opacity = readCoreScalar(.opacity, tracks: tracks, target: target, node: id)
    var scaleX = readCoreScalar(.scale, tracks: tracks, target: target, node: id)
    var scaleY = readExtendedScalar(.scaleY, ext: ext, target: target, node: id)
    var rotation = readCoreScalar(.rotation, tracks: tracks, target: target, node: id)
    var offsetX = readExtendedScalar(.offsetX, ext: ext, target: target, node: id)
    var offsetY = readExtendedScalar(.offsetY, ext: ext, target: target, node: id)
    var blur = readCoreScalar(.blur, tracks: tracks, target: target, node: id)

    var dashPhase = 0.0
    applyLoopsIfNeeded(
      record: record, opacity: &opacity, scaleX: &scaleX, scaleY: &scaleY,
      rotation: &rotation, offsetX: &offsetX, offsetY: &offsetY, blur: &blur,
      dashPhase: &dashPhase
    )

    let extVis = sampleExtendedVisuals(id: id, ext: ext, target: target)
    let fill = readTrackOKLab(tracks.fill, fallback: target.fill)
    let radii = resolveRadii(
      tracks: tracks, ext: ext, target: target, mask: record.cornerSquircleMask, id: id
    )
    var presentation = composePresentedTransition(
      record: record, ext: ext, baseRect: baseRect, presence: p, opacity: opacity,
      scale: SIMD2(scaleX, scaleY), rotation: rotation, offset: SIMD2(offsetX, offsetY),
      radii: radii, blur: blur, fill: fill, extVis: extVis
    )
    presentation.lineDashPhase = dashPhase.isFinite ? dashPhase : 0
    return presentation
  }

  private func composePresentedTransition(
    record: SceneNodeRecord,
    ext: ExtendedTrackSlots?,
    baseRect: LayoutRect,
    presence p: Double,
    opacity: Double,
    scale: SIMD2<Double>,
    rotation: Double,
    offset: SIMD2<Double>,
    radii: SIMD4<Double>,
    blur: Double,
    fill: Color,
    extVis: SampledExtendedVisuals
  ) -> PresentedNode {
    let target = record.target
    let tracks = record.tracks
    let ep = record.useExitEndpoint != 0 ? target.transition.exit : target.transition.enter
    let invP = 1.0 - p
    let absentOpacity =
      (reducedMotion && !ep.isVisualIdentity && ep.opacity >= 1.0) ? 0.0 : ep.opacity
    let tOpacity = absentOpacity * invP + p
    let tScaleX = reducedMotion ? 1.0 : (ep.scale.x * invP + p)
    let tScaleY = reducedMotion ? 1.0 : (ep.scale.y * invP + p)
    let tOffX =
      reducedMotion ? 0.0 : ((ep.offset.x + ep.offsetFraction.x * Double(baseRect.width)) * invP)
    let tOffY =
      reducedMotion ? 0.0 : ((ep.offset.y + ep.offsetFraction.y * Double(baseRect.height)) * invP)
    let tBlur = reducedMotion ? 0.0 : (ep.blur * invP)
    let activeReveal = (!reducedMotion && ep.revealEdge != .none && p < 0.999)
    let hasTransAnchor = (!reducedMotion && ep.hasNonIdentityScale && p < 0.999)
    let isScreenTravel =
      target.travelMode == .screen
      && (isTrackActive(tracks.rect.x) || isTrackActive(tracks.rect.y)
        || isTrackActive(tracks.rect.z) || isTrackActive(tracks.rect.w)
        || (ext.map { isTrackActive($0[.offsetX]) || isTrackActive($0[.offsetY]) } ?? false))

    return PresentedNode(
      id: record.id,
      rect: LayoutRect(
        x: baseRect.x + Float(tOffX), y: baseRect.y + Float(tOffY),
        width: baseRect.width, height: baseRect.height
      ),
      opacity: min(max(opacity * tOpacity, 0.0), 1.0),
      scale: SIMD2(scale.x * tScaleX, scale.y * tScaleY),
      rotation: rotation,
      offset: offset,
      cornerRadii: radii,
      blur: max(0.0, blur + tBlur),
      backdropBlur: max(0.0, extVis.backdropBlur),
      fill: fill,
      borderColor: extVis.borderColor,
      borderWidth: max(0.0, extVis.borderWidth),
      shadowColor: extVis.shadowColor,
      shadowSigma: max(0.0, extVis.shadowSigma),
      shadowOffset: extVis.shadowOffset,
      foregroundColor: extVis.foregroundColor,
      contentTransitionProgress: extVis.contentProgress,
      transitionOffset: SIMD2(tOffX, tOffY),
      transitionScaleAnchor: ep.scaleAnchor,
      hasTransitionScaleAnchor: hasTransAnchor,
      revealEdge: activeReveal ? ep.revealEdge : .none,
      revealProgress: p,
      revealFeather: activeReveal ? ep.revealFeather : 0.0,
      isScreenSpaceTraveling: isScreenTravel,
      phase: record.phase
    )
  }
}

extension MotionScene {
  private func applyLoopsIfNeeded(
    record: SceneNodeRecord,
    opacity: inout Double,
    scaleX: inout Double,
    scaleY: inout Double,
    rotation: inout Double,
    offsetX: inout Double,
    offsetY: inout Double,
    blur: inout Double,
    dashPhase: inout Double
  ) {
    guard record.hasLoops != 0, let loops = loopTracks[record.id] else { return }
    let now = store.time
    for loop in loops {
      let val = loop.sample(at: now, reducedMotion: reducedMotion)
      switch loop.spec.property {
      case .opacity: opacity *= val
      case .scale:
        scaleX *= val
        scaleY *= val
      case .scaleX: scaleX *= val
      case .scaleY: scaleY *= val
      case .rotation: rotation += val
      case .offsetX: offsetX += val
      case .offsetY: offsetY += val
      case .blur: blur += val
      case .lineDashPhase: dashPhase += val
      }
    }
  }

  private func sampleExtendedVisuals(
    id: MotionNodeID,
    ext: ExtendedTrackSlots?,
    target: SceneTargetNode
  ) -> SampledExtendedVisuals {
    guard let ext else {
      return SampledExtendedVisuals(
        borderColor: target.borderColor,
        borderWidth: target.borderWidth,
        shadowColor: target.shadowColor,
        shadowSigma: target.shadowSigma,
        shadowOffset: target.shadowOffset,
        backdropBlur: target.backdropBlur,
        contentProgress: 1.0,
        foregroundColor: target.foregroundColor
      )
    }
    let progress = readTrack(
      ext.contentTransition, property: .contentTransition, fallback: 1.0, node: id
    )
    return SampledExtendedVisuals(
      borderColor: readTrackOKLab(ext[.border], fallback: target.borderColor),
      borderWidth: readExtendedScalar(.borderWidth, ext: ext, target: target, node: id),
      shadowColor: readTrackOKLab(ext[.shadow], fallback: target.shadowColor),
      shadowSigma: readExtendedScalar(.shadowSigma, ext: ext, target: target, node: id),
      shadowOffset: SIMD2(
        readExtendedScalar(.shadowOffsetX, ext: ext, target: target, node: id),
        readExtendedScalar(.shadowOffsetY, ext: ext, target: target, node: id)
      ),
      backdropBlur: readExtendedScalar(.backdropBlur, ext: ext, target: target, node: id),
      contentProgress: target.isShapeTransition ? progress : min(max(progress, 0), 1),
      foregroundColor: readTrackOKLab(ext[.foreground], fallback: target.foregroundColor)
    )
  }

  private func resolveRadii(
    tracks: SceneTrackSlots,
    ext: ExtendedTrackSlots?,
    target: SceneTargetNode,
    mask: UInt8,
    id: MotionNodeID
  ) -> SIMD4<Double> {
    let m0 = max(0.0, readCoreScalar(.cornerRadius, tracks: tracks, target: target, node: id))
    let m1 = max(0.0, readExtendedScalar(.cornerRadiusTR, ext: ext, target: target, node: id))
    let m2 = max(0.0, readExtendedScalar(.cornerRadiusBR, ext: ext, target: target, node: id))
    let m3 = max(0.0, readExtendedScalar(.cornerRadiusBL, ext: ext, target: target, node: id))
    return SIMD4(
      (mask & (1 << 0)) != 0 && m0 > 0.0 ? -m0 : m0,
      (mask & (1 << 1)) != 0 && m1 > 0.0 ? -m1 : m1,
      (mask & (1 << 2)) != 0 && m2 > 0.0 ? -m2 : m2,
      (mask & (1 << 3)) != 0 && m3 > 0.0 ? -m3 : m3
    )
  }

  @inline(__always)
  private func readCoreScalar(
    _ lane: CoreScalarLane,
    tracks: SceneTrackSlots,
    target: SceneTargetNode,
    node: MotionNodeID
  ) -> Double {
    readTrack(tracks[lane], property: lane.property, fallback: lane.value(from: target), node: node)
  }

  @inline(__always)
  private func readExtendedScalar(
    _ lane: ExtendedScalarLane,
    ext: ExtendedTrackSlots?,
    target: SceneTargetNode,
    node: MotionNodeID
  ) -> Double {
    let fallback = lane.value(from: target)
    guard let ext else { return fallback }
    return readTrack(ext[lane], property: lane.property, fallback: fallback, node: node)
  }

  @inline(__always)
  private func isTrackActive(_ rawIndex: Int32) -> Bool {
    let idx = Int(rawIndex)
    return idx >= 0 && idx < store.activeSlots.count && store.activeSlots[idx] >= 0
  }

  @inline(__always)
  internal func readTrack(
    _ rawIndex: Int32,
    property: MotionProperty,
    fallback: Double,
    node: MotionNodeID
  ) -> Double {
    let idx = Int(rawIndex)
    if idx < 0 { return fallback }
    guard idx < store.values.count && store.nodes[idx] == node else {
      return store.value(node: node, property: property) ?? fallback
    }
    return store.values[idx]
  }

  @inline(__always)
  private func readTrackRect(
    tracks: SceneTrackSlots,
    fallback: LayoutRect,
    node: MotionNodeID
  ) -> LayoutRect {
    let xi = Int(tracks.rect.x)
    if xi < 0 { return fallback }
    let yi = Int(tracks.rect.y)
    let ri = Int(tracks.rect.z)
    let bi = Int(tracks.rect.w)
    let count = store.values.count
    guard
      xi < count && yi >= 0 && yi < count && ri >= 0 && ri < count
        && bi >= 0 && bi < count && store.nodes[xi] == node
    else {
      return store.rect(node: node) ?? fallback
    }
    let left = store.values[xi]
    let top = store.values[yi]
    let width = max(0.0, store.values[ri] - left)
    let height = max(0.0, store.values[bi] - top)
    return LayoutRect(x: Float(left), y: Float(top), width: Float(width), height: Float(height))
  }

  @inline(__always)
  private func readTrackOKLab(
    _ slots: SIMD4<Int32>,
    fallback: Color
  ) -> Color {
    let ri = Int(slots.x)
    if ri < 0 { return fallback }
    let gi = Int(slots.y)
    let bi = Int(slots.z)
    let ai = Int(slots.w)
    let count = store.values.count
    guard ri < count && gi >= 0 && gi < count && bi >= 0 && bi < count && ai >= 0 && ai < count
    else {
      return fallback
    }
    if store.activeSlots[ri] < 0 && store.activeSlots[gi] < 0
      && store.activeSlots[bi] < 0 && store.activeSlots[ai] < 0
      && store.values[ri] == store.targets[ri] && store.values[gi] == store.targets[gi]
      && store.values[bi] == store.targets[bi] && store.values[ai] == store.targets[ai]
    {
      return fallback
    }
    return OKLabColor(
      l: store.values[ri], a: store.values[gi], b: store.values[bi], alpha: store.values[ai]
    ).toColor()
  }
}
