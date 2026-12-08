internal import SerenaLayout

extension MotionScene {
  internal mutating func mountNew(
    target: SceneTargetNode,
    at time: Double,
    animateInsertion: Bool,
    epoch: UInt64
  ) {
    let id = target.id
    store.setRect(node: id, rect: target.rect, at: time)
    store.set(node: id, property: .opacity, value: target.opacity, at: time)
    store.set(node: id, property: .scale, value: target.scale, at: time)
    store.set(node: id, property: .rotation, value: target.rotation, at: time)
    store.set(node: id, property: .cornerRadius, value: target.cornerRadius, at: time)
    store.set(node: id, property: .blur, value: target.blur, at: time)
    store.setColor(node: id, color: target.fill, at: time)

    let enterCurve = effectivePresenceCurve(target.transition.enterCurve)
    let shouldAnimate =
      animateInsertion && !target.transition.isVisualIdentity && !enterCurve.isInstant
    let phase: PresencePhase = shouldAnimate ? .entering : .present
    if shouldAnimate {
      store.set(node: id, property: .presence, value: 0.0, at: time)
      store.animate(node: id, property: .presence, to: 1.0, curve: enterCurve, at: time)
    } else {
      store.set(node: id, property: .presence, value: 1.0, at: time)
    }

    let record = SceneNodeRecord(id: id, target: target, phase: phase, alive: 1, seenEpoch: epoch)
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
    let id = target.id
    let previous = records[slot].target
    records[slot].seenEpoch = epoch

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

  internal func resolvePresented(slot: Int) -> PresentedNode {
    let record = records[slot]
    let id = record.id
    let transition = record.target.transition
    let p = min(max(store.value(node: id, property: .presence) ?? 1.0, 0.0), 1.0)
    let baseRect = store.rect(node: id) ?? record.target.rect
    let baseOpacity = store.value(node: id, property: .opacity) ?? record.target.opacity
    let baseScale = store.value(node: id, property: .scale) ?? record.target.scale
    let baseRotation = store.value(node: id, property: .rotation) ?? record.target.rotation
    let baseRadius = store.value(node: id, property: .cornerRadius) ?? record.target.cornerRadius
    let baseBlur = store.value(node: id, property: .blur) ?? record.target.blur
    let baseFill = store.color(node: id) ?? record.target.fill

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
}
