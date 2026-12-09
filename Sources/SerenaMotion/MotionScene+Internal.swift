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
    let enterSpec = effectiveEnterSpec(target: target)
    let shouldAnimate =
      animateInsertion && !target.transition.enter.isVisualIdentity
      && !enterSpec.isInstantWithoutDelay
    let phase: PresencePhase = shouldAnimate ? .entering : .present
    var tracks = SceneTrackSlots.unallocated
    var hasCore: UInt8 = 0

    if shouldAnimate {
      tracks.presence = store.setReturningTrackIndex(
        node: id, property: .presence, value: 0.0, at: time
      )
      _ = store.animate(node: id, property: .presence, to: 1.0, spec: enterSpec, at: time)
      hasCore = 1
    }

    let record = SceneNodeRecord(
      id: id,
      target: target,
      tracks: tracks,
      phase: phase,
      alive: 1,
      hasCoreTracks: hasCore,
      hasExtendedTracks: 0,
      hasLoops: 0,
      useExitEndpoint: 0,
      cornerSquircleMask: Self.squircleMask(for: target.cornerRadii, previous: 0),
      seenEpoch: epoch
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
      let enterSpec = effectiveEnterSpec(target: target)
      if enterSpec.isInstantWithoutDelay {
        records[slot].phase = .present
        records[slot].useExitEndpoint = 0
        if records[slot].tracks.presence >= 0 {
          store.set(node: id, property: .presence, value: 1.0, at: time)
        }
      } else {
        records[slot].phase = .entering
        if records[slot].tracks.presence < 0 {
          records[slot].tracks.presence = store.setReturningTrackIndex(
            node: id, property: .presence, value: 0.0, at: time
          )
          records[slot].hasCoreTracks = 1
        }
        _ = store.animate(node: id, property: .presence, to: 1.0, spec: enterSpec, at: time)
      }
    }

    records[slot].target = target
    records[slot].cornerSquircleMask = Self.squircleMask(
      for: target.cornerRadii, previous: records[slot].cornerSquircleMask
    )

    let spatialSpec = effectiveSpatialSpec(target.animation)
    let fadeSpec = effectiveFadeSpec(target.animation)
    updateCoreTracks(
      slot: slot, previous: previous, target: target,
      spatialSpec: spatialSpec, fadeSpec: fadeSpec, at: time
    )
    updateExtendedTracks(
      slot: slot, previous: previous, target: target,
      spatialSpec: spatialSpec, fadeSpec: fadeSpec, at: time
    )
  }

  private mutating func updateCoreTracks(
    slot: Int,
    previous: SceneTargetNode,
    target: SceneTargetNode,
    spatialSpec: MotionAnimationSpec,
    fadeSpec: MotionAnimationSpec,
    at time: Double
  ) {
    let id = target.id
    if target.rect != previous.rect {
      let validNext =
        target.rect.x.isFinite && target.rect.y.isFinite
        && target.rect.width.isFinite && target.rect.height.isFinite
      if validNext && (!spatialSpec.isInstantWithoutDelay || records[slot].tracks.x >= 0) {
        if records[slot].tracks.x < 0 {
          let pRect = previous.rect
          records[slot].tracks.x = store.setReturningTrackIndex(
            node: id, property: .x, value: Double(pRect.x), at: time)
          records[slot].tracks.y = store.setReturningTrackIndex(
            node: id, property: .y, value: Double(pRect.y), at: time)
          records[slot].tracks.right = store.setReturningTrackIndex(
            node: id, property: .right, value: Double(pRect.x + pRect.width), at: time)
          records[slot].tracks.bottom = store.setReturningTrackIndex(
            node: id, property: .bottom, value: Double(pRect.y + pRect.height), at: time)
          records[slot].hasCoreTracks = 1
        }
        store.animateRect(node: id, to: target.rect, spec: spatialSpec, at: time)
      }
    }
    if target.opacity != previous.opacity {
      animateCoreScalar(
        slot: slot, keyPath: \.opacity, property: .opacity,
        from: previous.opacity, to: target.opacity, spec: fadeSpec, at: time
      )
    }
    if target.scale.x != previous.scale.x {
      animateCoreScalar(
        slot: slot, keyPath: \.scale, property: .scale,
        from: previous.scale.x, to: target.scale.x, spec: spatialSpec, at: time
      )
    }
    if target.rotation != previous.rotation {
      animateCoreScalar(
        slot: slot, keyPath: \.rotation, property: .rotation,
        from: previous.rotation, to: target.rotation, spec: spatialSpec, at: time
      )
    }
    if abs(target.cornerRadii.x) != abs(previous.cornerRadii.x) {
      animateCoreScalar(
        slot: slot, keyPath: \.cornerRadius, property: .cornerRadius,
        from: abs(previous.cornerRadii.x), to: abs(target.cornerRadii.x),
        spec: spatialSpec, at: time
      )
    }
    if target.blur != previous.blur {
      animateCoreScalar(
        slot: slot, keyPath: \.blur, property: .blur,
        from: previous.blur, to: target.blur, spec: spatialSpec, at: time
      )
    }
    if target.fill != previous.fill {
      if !fadeSpec.isInstantWithoutDelay || records[slot].tracks.fillR >= 0 {
        if records[slot].tracks.fillR < 0 {
          let prevLab = OKLab(previous.fill)
          records[slot].tracks.fillR = store.setReturningTrackIndex(
            node: id, property: .fillR, value: prevLab.l, at: time)
          records[slot].tracks.fillG = store.setReturningTrackIndex(
            node: id, property: .fillG, value: prevLab.a, at: time)
          records[slot].tracks.fillB = store.setReturningTrackIndex(
            node: id, property: .fillB, value: prevLab.b, at: time)
          records[slot].tracks.fillA = store.setReturningTrackIndex(
            node: id, property: .fillA, value: prevLab.alpha, at: time)
          records[slot].hasCoreTracks = 1
        }
        store.animateColor(node: id, to: target.fill, spec: fadeSpec, at: time)
      }
    }
  }

  private mutating func animateCoreScalar(
    slot: Int,
    keyPath: WritableKeyPath<SceneTrackSlots, Int32>,
    property: MotionProperty,
    from previousValue: Double,
    to nextValue: Double,
    spec: MotionAnimationSpec,
    at time: Double
  ) {
    let existing = records[slot].tracks[keyPath: keyPath]
    guard !spec.isInstantWithoutDelay || existing >= 0 else { return }
    let id = records[slot].id
    if existing < 0 {
      records[slot].tracks[keyPath: keyPath] = store.setReturningTrackIndex(
        node: id, property: property, value: previousValue, at: time
      )
      records[slot].hasCoreTracks = 1
    }
    _ = store.animate(node: id, property: property, to: nextValue, spec: spec, at: time)
  }

  internal mutating func scheduleMissingExits(
    epoch: UInt64,
    at time: Double,
    exitAnimation: MotionAnimationSpec?
  ) {
    pendingUnmounts.removeAll()
    for i in 0..<records.count {
      if records[i].alive == 0 || records[i].seenEpoch == epoch || records[i].phase == .exiting {
        continue
      }
      scheduleSingleExit(slot: i, at: time, exitAnimation: exitAnimation)
    }
    for i in 0..<pendingUnmounts.count {
      unmount(slot: Int(pendingUnmounts[i]))
    }
    pendingUnmounts.removeAll()
  }

  internal mutating func scheduleRemovedExits(
    removedIDs: [MotionNodeID],
    epoch: UInt64,
    at time: Double,
    exitAnimation: MotionAnimationSpec?
  ) {
    guard !removedIDs.isEmpty else { return }
    pendingUnmounts.removeAll()
    for id in removedIDs {
      guard let rawSlot = slotByID[id] else { continue }
      let i = Int(rawSlot)
      if records[i].alive == 0 || records[i].seenEpoch == epoch || records[i].phase == .exiting {
        continue
      }
      scheduleSingleExit(slot: i, at: time, exitAnimation: exitAnimation)
    }
    for i in 0..<pendingUnmounts.count {
      unmount(slot: Int(pendingUnmounts[i]))
    }
    pendingUnmounts.removeAll()
  }

  private mutating func scheduleSingleExit(
    slot i: Int,
    at time: Double,
    exitAnimation: MotionAnimationSpec?
  ) {
    let id = records[i].id
    let exitEndpoint = records[i].target.transition.exit
    let exitSpec = effectiveExitSpec(endpoint: exitEndpoint, override: exitAnimation)
    let presenceSlot = records[i].tracks.presence
    let currentPresence =
      presenceSlot >= 0 ? store.sampleCurrent(trackIndex: Int(presenceSlot), at: time).value : 1.0
    let unplayedEntrance = records[i].phase == .entering && currentPresence <= 0.001
    if exitEndpoint.isVisualIdentity || exitSpec.isInstantWithoutDelay || unplayedEntrance {
      pendingUnmounts.append(Int32(i))
      return
    }
    records[i].phase = .exiting
    records[i].useExitEndpoint = 1
    activeExitCount += 1
    if records[i].tracks.presence < 0 {
      records[i].tracks.presence = store.setReturningTrackIndex(
        node: id, property: .presence, value: 1.0, at: time
      )
      records[i].hasCoreTracks = 1
    }
    _ = store.animate(node: id, property: .presence, to: 0.0, spec: exitSpec, at: time)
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
        records[slot].useExitEndpoint = 0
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

  internal mutating func finalizeCommitCompletions(tokens: [UInt64], preCount: Int) {
    guard !tokens.isEmpty else { return }
    let postCount = store.completionEventCount
    for token in tokens where token != 0 {
      if store.hasActiveCompletion(token: token) { continue }
      var alreadyEmitted = false
      var idx = preCount
      while idx < postCount {
        if store.completionEvent(at: idx).token == token {
          alreadyEmitted = true
          break
        }
        idx &+= 1
      }
      if !alreadyEmitted {
        store.appendCompletionEvent(MotionCompletionEvent(token: token, finished: true))
      }
    }
  }

  internal mutating func unmount(slot: Int) {
    if records[slot].alive == 0 { return }
    let id = records[slot].id
    if records[slot].phase == .exiting {
      activeExitCount -= 1
    }
    records[slot].alive = 0
    if records[slot].hasExtendedTracks != 0 {
      extendedTracks.removeValue(forKey: id)
    }
    if records[slot].hasLoops != 0 {
      loopTracks.removeValue(forKey: id)
    }
    slotByID.removeValue(forKey: id)
    freeRecords.append(Int32(slot))
    liveCount -= 1
    store.remove(node: id)
    exitedBuffer.append(id)
  }
}
