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
    var opacity = readTrack(tracks.opacity, property: .opacity, fallback: target.opacity, node: id)
    var scaleX = readTrack(tracks.scale, property: .scale, fallback: target.scale.x, node: id)
    var scaleY =
      ext.map { readTrack($0.scaleY, property: .scaleY, fallback: target.scale.y, node: id) }
      ?? target.scale.y
    var rotation = readTrack(
      tracks.rotation, property: .rotation, fallback: target.rotation, node: id
    )
    var offsetX =
      ext.map { readTrack($0.offsetX, property: .offsetX, fallback: target.offset.x, node: id) }
      ?? target.offset.x
    var offsetY =
      ext.map { readTrack($0.offsetY, property: .offsetY, fallback: target.offset.y, node: id) }
      ?? target.offset.y
    var blur = readTrack(tracks.blur, property: .blur, fallback: target.blur, node: id)

    applyLoopsIfNeeded(
      record: record, opacity: &opacity, scaleX: &scaleX, scaleY: &scaleY,
      rotation: &rotation, offsetX: &offsetX, offsetY: &offsetY, blur: &blur
    )

    let extVis = sampleExtendedVisuals(id: id, ext: ext, target: target)
    let fill = readTrackOKLab(
      r: tracks.fillR, g: tracks.fillG, b: tracks.fillB, a: tracks.fillA, fallback: target.fill
    )
    let radii = resolveRadii(
      tracks: tracks, ext: ext, target: target.cornerRadii, mask: record.cornerSquircleMask, id: id
    )
    return composePresentedTransition(
      record: record, ext: ext, baseRect: baseRect, presence: p, opacity: opacity,
      scale: SIMD2(scaleX, scaleY), rotation: rotation, offset: SIMD2(offsetX, offsetY),
      radii: radii, blur: blur, fill: fill, extVis: extVis
    )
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
      && (isTrackActive(tracks.x) || isTrackActive(tracks.y)
        || isTrackActive(tracks.right) || isTrackActive(tracks.bottom)
        || (ext.map { isTrackActive($0.offsetX) || isTrackActive($0.offsetY) } ?? false))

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
    blur: inout Double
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
    return SampledExtendedVisuals(
      borderColor: readTrackOKLab(
        r: ext.borderR, g: ext.borderG, b: ext.borderB, a: ext.borderA, fallback: target.borderColor
      ),
      borderWidth: readTrack(
        ext.borderWidth, property: .borderWidth, fallback: target.borderWidth, node: id
      ),
      shadowColor: readTrackOKLab(
        r: ext.shadowR, g: ext.shadowG, b: ext.shadowB, a: ext.shadowA, fallback: target.shadowColor
      ),
      shadowSigma: readTrack(
        ext.shadowSigma, property: .shadowSigma, fallback: target.shadowSigma, node: id
      ),
      shadowOffset: SIMD2(
        readTrack(
          ext.shadowOffsetX, property: .shadowOffsetX, fallback: target.shadowOffset.x, node: id
        ),
        readTrack(
          ext.shadowOffsetY, property: .shadowOffsetY, fallback: target.shadowOffset.y, node: id
        )
      ),
      backdropBlur: readTrack(
        ext.backdropBlur, property: .backdropBlur, fallback: target.backdropBlur, node: id
      ),
      contentProgress: min(
        max(
          readTrack(
            ext.contentTransition, property: .contentTransition, fallback: 1.0, node: id
          ), 0.0
        ), 1.0
      ),
      foregroundColor: readTrackOKLab(
        r: ext.foregroundR, g: ext.foregroundG, b: ext.foregroundB, a: ext.foregroundA,
        fallback: target.foregroundColor
      )
    )
  }

  private func resolveRadii(
    tracks: SceneTrackSlots,
    ext: ExtendedTrackSlots?,
    target: SIMD4<Double>,
    mask: UInt8,
    id: MotionNodeID
  ) -> SIMD4<Double> {
    let m0 = max(
      0.0,
      readTrack(tracks.cornerRadius, property: .cornerRadius, fallback: abs(target.x), node: id)
    )
    let m1 = max(
      0.0,
      ext.map {
        readTrack($0.cornerRadiusTR, property: .cornerRadiusTR, fallback: abs(target.y), node: id)
      } ?? abs(target.y)
    )
    let m2 = max(
      0.0,
      ext.map {
        readTrack($0.cornerRadiusBR, property: .cornerRadiusBR, fallback: abs(target.z), node: id)
      } ?? abs(target.z)
    )
    let m3 = max(
      0.0,
      ext.map {
        readTrack($0.cornerRadiusBL, property: .cornerRadiusBL, fallback: abs(target.w), node: id)
      } ?? abs(target.w)
    )
    return SIMD4(
      (mask & (1 << 0)) != 0 && m0 > 0.0 ? -m0 : m0,
      (mask & (1 << 1)) != 0 && m1 > 0.0 ? -m1 : m1,
      (mask & (1 << 2)) != 0 && m2 > 0.0 ? -m2 : m2,
      (mask & (1 << 3)) != 0 && m3 > 0.0 ? -m3 : m3
    )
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
    let xi = Int(tracks.x)
    if xi < 0 { return fallback }
    let yi = Int(tracks.y)
    let ri = Int(tracks.right)
    let bi = Int(tracks.bottom)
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
    r: Int32,
    g: Int32,
    b: Int32,
    a: Int32,
    fallback: Color
  ) -> Color {
    let ri = Int(r)
    if ri < 0 { return fallback }
    let gi = Int(g)
    let bi = Int(b)
    let ai = Int(a)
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
    return OKLab(
      l: store.values[ri], a: store.values[gi], b: store.values[bi], alpha: store.values[ai]
    ).toColor()
  }
}
