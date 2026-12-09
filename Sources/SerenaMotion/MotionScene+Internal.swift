internal import SerenaCore
internal import SerenaLayout

extension MotionScene {
  internal mutating func mountNew(
    target: SceneTargetNode,
    at time: Double,
    animateInsertion: Bool,
    epoch: UInt64
  ) {
    let id = target.id
    let rect = target.rect
    let validRect =
      rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite
    let xIdx: Int32
    let yIdx: Int32
    let rightIdx: Int32
    let bottomIdx: Int32
    if validRect {
      xIdx = store.setReturningTrackIndex(node: id, property: .x, value: Double(rect.x), at: time)
      yIdx = store.setReturningTrackIndex(node: id, property: .y, value: Double(rect.y), at: time)
      rightIdx = store.setReturningTrackIndex(
        node: id, property: .right, value: Double(rect.x + rect.width), at: time)
      bottomIdx = store.setReturningTrackIndex(
        node: id, property: .bottom, value: Double(rect.y + rect.height), at: time)
    } else {
      xIdx = -1
      yIdx = -1
      rightIdx = -1
      bottomIdx = -1
    }
    let opacityIdx = store.setReturningTrackIndex(
      node: id, property: .opacity, value: target.opacity, at: time)
    let scaleIdx = store.setReturningTrackIndex(
      node: id, property: .scale, value: target.scale, at: time)
    let rotationIdx = store.setReturningTrackIndex(
      node: id, property: .rotation, value: target.rotation, at: time)
    let radiusIdx = store.setReturningTrackIndex(
      node: id, property: .cornerRadius, value: target.cornerRadius, at: time)
    let blurIdx = store.setReturningTrackIndex(
      node: id, property: .blur, value: target.blur, at: time)
    let lab = OKLab(target.fill)
    let fillRIdx = store.setReturningTrackIndex(node: id, property: .fillR, value: lab.l, at: time)
    let fillGIdx = store.setReturningTrackIndex(node: id, property: .fillG, value: lab.a, at: time)
    let fillBIdx = store.setReturningTrackIndex(node: id, property: .fillB, value: lab.b, at: time)
    let fillAIdx = store.setReturningTrackIndex(
      node: id, property: .fillA, value: lab.alpha, at: time)

    let enterCurve = effectivePresenceCurve(target.transition.enterCurve)
    let shouldAnimate =
      animateInsertion && !target.transition.isVisualIdentity && !enterCurve.isInstant
    let phase: PresencePhase = shouldAnimate ? .entering : .present
    let presenceIdx: Int32
    if shouldAnimate {
      presenceIdx = store.setReturningTrackIndex(
        node: id, property: .presence, value: 0.0, at: time)
      store.animate(node: id, property: .presence, to: 1.0, curve: enterCurve, at: time)
    } else {
      presenceIdx = store.setReturningTrackIndex(
        node: id, property: .presence, value: 1.0, at: time)
    }

    let tracks = SceneTrackSlots(
      x: xIdx, y: yIdx, right: rightIdx, bottom: bottomIdx,
      opacity: opacityIdx, scale: scaleIdx, rotation: rotationIdx,
      cornerRadius: radiusIdx, blur: blurIdx,
      fillR: fillRIdx, fillG: fillGIdx, fillB: fillBIdx, fillA: fillAIdx,
      presence: presenceIdx
    )
    let record = SceneNodeRecord(
      id: id, target: target, tracks: tracks, phase: phase, alive: 1, seenEpoch: epoch
    )
    let slot: Int
    if let reused = freeRecords.popLast() {
      slot = Int(reused)
      records[slot] = record
    } else {
      slot = records.count
      records.append(record)
    }
    slotByID[id] = Int32(slot)
    liveCount += 1
  }

  internal mutating func updateExisting(
    slot: Int,
    target: SceneTargetNode,
    at time: Double,
    epoch: UInt64
  ) {
    let previous = records[slot].target
    records[slot].seenEpoch = epoch
    if target == previous && records[slot].phase != .exiting {
      return
    }
    let id = target.id

    if records[slot].phase == .exiting {
      activeExitCount -= 1
      let enterCurve = effectivePresenceCurve(target.transition.enterCurve)
      if enterCurve.isInstant {
        records[slot].phase = .present
        store.set(node: id, property: .presence, value: 1.0, at: time)
      } else {
        records[slot].phase = .entering
        store.animate(node: id, property: .presence, to: 1.0, curve: enterCurve, at: time)
      }
    }
    records[slot].target = target

    let spatialCurve = effectiveSpatialCurve(target.layoutCurve)
    let fadeCurve = effectivePresenceCurve(target.layoutCurve)
    if target.rect != previous.rect {
      store.animateRect(node: id, to: target.rect, curve: spatialCurve, at: time)
      if records[slot].tracks.x < 0
        && target.rect.x.isFinite && target.rect.y.isFinite
        && target.rect.width.isFinite && target.rect.height.isFinite
      {
        records[slot].tracks.x = store.trackIndex[TrackKey(node: id, property: .x)] ?? -1
        records[slot].tracks.y = store.trackIndex[TrackKey(node: id, property: .y)] ?? -1
        records[slot].tracks.right = store.trackIndex[TrackKey(node: id, property: .right)] ?? -1
        records[slot].tracks.bottom = store.trackIndex[TrackKey(node: id, property: .bottom)] ?? -1
      }
    }
    if target.opacity != previous.opacity {
      store.animate(node: id, property: .opacity, to: target.opacity, curve: fadeCurve, at: time)
    }
    if target.scale != previous.scale {
      store.animate(node: id, property: .scale, to: target.scale, curve: spatialCurve, at: time)
    }
    if target.rotation != previous.rotation {
      store.animate(
        node: id, property: .rotation, to: target.rotation, curve: spatialCurve, at: time)
    }
    if target.cornerRadius != previous.cornerRadius {
      store.animate(
        node: id,
        property: .cornerRadius,
        to: target.cornerRadius,
        curve: spatialCurve,
        at: time
      )
    }
    if target.blur != previous.blur {
      store.animate(node: id, property: .blur, to: target.blur, curve: spatialCurve, at: time)
    }
    if target.fill != previous.fill {
      store.animateColor(node: id, to: target.fill, curve: fadeCurve, at: time)
    }
  }

  internal mutating func scheduleMissingExits(epoch: UInt64, at time: Double) {
    pendingUnmounts.removeAll()
    for i in 0..<records.count {
      if records[i].alive == 0 || records[i].seenEpoch == epoch || records[i].phase == .exiting {
        continue
      }
      let transition = records[i].target.transition
      let exitCurve = effectivePresenceCurve(transition.exitCurve)
      let currentPresence = store.value(node: records[i].id, property: .presence) ?? 1.0
      let unplayedEntrance = records[i].phase == .entering && currentPresence <= 0.001
      if transition.isVisualIdentity || exitCurve.isInstant || unplayedEntrance {
        pendingUnmounts.append(Int32(i))
      } else {
        records[i].phase = .exiting
        activeExitCount += 1
        store.animate(node: records[i].id, property: .presence, to: 0.0, curve: exitCurve, at: time)
      }
    }

    for i in 0..<pendingUnmounts.count {
      unmount(slot: Int(pendingUnmounts[i]))
    }
    pendingUnmounts.removeAll()
  }

  internal mutating func scheduleRemovedExits(
    removedIDs: [MotionNodeID],
    epoch: UInt64,
    at time: Double
  ) {
    guard !removedIDs.isEmpty else { return }
    pendingUnmounts.removeAll()
    for id in removedIDs {
      guard let rawSlot = slotByID[id] else { continue }
      let i = Int(rawSlot)
      if records[i].alive == 0 || records[i].seenEpoch == epoch || records[i].phase == .exiting {
        continue
      }
      let transition = records[i].target.transition
      let exitCurve = effectivePresenceCurve(transition.exitCurve)
      let currentPresence = readTrack(
        records[i].tracks.presence, property: .presence, fallback: 1.0, node: id
      )
      let unplayedEntrance = records[i].phase == .entering && currentPresence <= 0.001
      if transition.isVisualIdentity || exitCurve.isInstant || unplayedEntrance {
        pendingUnmounts.append(rawSlot)
      } else {
        records[i].phase = .exiting
        activeExitCount += 1
        store.animate(node: id, property: .presence, to: 0.0, curve: exitCurve, at: time)
      }
    }
    for i in 0..<pendingUnmounts.count {
      unmount(slot: Int(pendingUnmounts[i]))
    }
    pendingUnmounts.removeAll()
  }

  internal mutating func reconcileSettledPresence() {
    pendingUnmounts.removeAll()
    let eventCount = store.settledEventCount
    var i = 0
    while i < eventCount {
      let event = store.settledEvent(at: i)
      i &+= 1
      guard event.property == .presence, let rawSlot = slotByID[event.node] else {
        continue
      }
      let slot = Int(rawSlot)
      guard records[slot].alive != 0,
        !store.isActive(node: event.node, property: .presence)
      else {
        continue
      }
      let currentPresence = store.value(node: event.node, property: .presence) ?? 1.0
      switch records[slot].phase {
      case .entering where currentPresence >= 0.999:
        records[slot].phase = .present
      case .exiting where currentPresence <= 0.001:
        pendingUnmounts.append(Int32(slot))
      case .entering, .present, .exiting:
        break
      }
    }
    store.clearSettledEvents()

    var unmountIdx = 0
    while unmountIdx < pendingUnmounts.count {
      unmount(slot: Int(pendingUnmounts[unmountIdx]))
      unmountIdx &+= 1
    }
    pendingUnmounts.removeAll()
  }

  internal mutating func unmount(slot: Int) {
    if records[slot].alive == 0 {
      return
    }
    let id = records[slot].id
    if records[slot].phase == .exiting {
      activeExitCount -= 1
    }
    records[slot].alive = 0
    slotByID.removeValue(forKey: id)
    freeRecords.append(Int32(slot))
    liveCount -= 1
    store.remove(node: id)
    exitedBuffer.append(id)
  }

  internal func effectiveSpatialCurve(_ curve: MotionCurve) -> MotionCurve {
    reducedMotion ? .instant : curve
  }

  internal func effectivePresenceCurve(_ curve: MotionCurve) -> MotionCurve {
    // Decay ignores targets (0 or 1) and would wedge presence; fall back to default spring.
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
}

extension MotionScene {
  internal func resolvePresented(slot: Int) -> PresentedNode {
    let record = records[slot]
    let id = record.id
    let tracks = record.tracks
    let transition = record.target.transition

    let p = min(
      max(readTrack(tracks.presence, property: .presence, fallback: 1.0, node: id), 0.0), 1.0
    )
    let baseRect = readTrackRect(tracks: tracks, fallback: record.target.rect, node: id)
    let baseOpacity = readTrack(
      tracks.opacity, property: .opacity, fallback: record.target.opacity, node: id)
    let baseScale = readTrack(
      tracks.scale, property: .scale, fallback: record.target.scale, node: id)
    let baseRotation = readTrack(
      tracks.rotation, property: .rotation, fallback: record.target.rotation, node: id)
    let baseRadius = readTrack(
      tracks.cornerRadius, property: .cornerRadius, fallback: record.target.cornerRadius, node: id)
    let baseBlur = readTrack(
      tracks.blur, property: .blur, fallback: record.target.blur, node: id)
    let baseFill = readTrackFill(tracks: tracks, fallback: record.target.fill, node: id)

    let invP = 1.0 - p
    let absentOpacity =
      (reducedMotion && !transition.isVisualIdentity && transition.opacity >= 1.0)
      ? 0.0
      : transition.opacity
    let tOpacity = absentOpacity * invP + p
    let tScale = reducedMotion ? 1.0 : (transition.scale * invP + p)
    let tOffsetX = reducedMotion ? 0.0 : (transition.offset.x * invP)
    let tOffsetY = reducedMotion ? 0.0 : (transition.offset.y * invP)
    let tBlur = reducedMotion ? 0.0 : (transition.blur * invP)

    return PresentedNode(
      id: id,
      rect: LayoutRect(
        x: baseRect.x + Float(tOffsetX),
        y: baseRect.y + Float(tOffsetY),
        width: baseRect.width,
        height: baseRect.height
      ),
      opacity: min(max(baseOpacity * tOpacity, 0.0), 1.0),
      scale: baseScale * tScale,
      rotation: baseRotation,
      cornerRadius: max(0.0, baseRadius),
      blur: max(0.0, baseBlur + tBlur),
      fill: baseFill,
      phase: record.phase
    )
  }

  @inline(__always)
  private func readTrack(
    _ rawIndex: Int32,
    property: MotionProperty,
    fallback: Double,
    node: MotionNodeID
  ) -> Double {
    let idx = Int(rawIndex)
    guard idx >= 0 && idx < store.values.count && store.nodes[idx] == node else {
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
    let yi = Int(tracks.y)
    let ri = Int(tracks.right)
    let bi = Int(tracks.bottom)
    let count = store.values.count
    guard
      xi >= 0 && xi < count && yi >= 0 && yi < count && ri >= 0 && ri < count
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
  private func readTrackFill(
    tracks: SceneTrackSlots,
    fallback: Color,
    node: MotionNodeID
  ) -> Color {
    let r = Int(tracks.fillR)
    let g = Int(tracks.fillG)
    let b = Int(tracks.fillB)
    let a = Int(tracks.fillA)
    let count = store.values.count
    guard
      r >= 0 && r < count && g >= 0 && g < count && b >= 0 && b < count
        && a >= 0 && a < count && store.nodes[r] == node
    else {
      return store.color(node: node) ?? fallback
    }
    if store.activeSlots[r] < 0 && store.activeSlots[g] < 0
      && store.activeSlots[b] < 0 && store.activeSlots[a] < 0
      && store.values[r] == store.targets[r] && store.values[g] == store.targets[g]
      && store.values[b] == store.targets[b] && store.values[a] == store.targets[a]
    {
      return fallback
    }
    return OKLab(
      l: store.values[r], a: store.values[g], b: store.values[b], alpha: store.values[a]
    ).toColor()
  }
}
