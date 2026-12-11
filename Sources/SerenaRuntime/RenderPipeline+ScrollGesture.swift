public import SerenaCore
import SerenaMotion
import SerenaRender

extension RenderPipeline {
  private static let discreteWheelSpring = Spring(duration: 0.14, bounce: 0.0)
  private static let scrollableAxisThreshold = 0.5

  /// Drives a scrollable container through native OS gesture phases, fallback trackpad inertia,
  /// rubber-band dragging, boundary bounce, and discrete wheel steps on `@RenderActor`.
  ///
  /// Returns `true` when scroll state or overlay scrollbar visibility changed.
  @discardableResult
  public func handleScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase = .none,
    isPrecise: Bool,
    hasNativePhases: Bool = false,
    timestamp: Double
  ) -> Bool {
    guard var physics = scrollStates[nodeID] else { return false }
    let ts = SceneCommit.sanitizeTimestamp(timestamp, fallback: 0.0)
    let safeDelta = SIMD2(delta.x.isFinite ? delta.x : 0.0, delta.y.isFinite ? delta.y : 0.0)
    var gesture = scrollGestures[nodeID] ?? ScrollGestureState()
    let isDiscrete = phase == .discrete || (!isPrecise && (phase == .changed || phase == .momentum))
    let changed: Bool
    if isDiscrete {
      changed = applyDiscreteScroll(
        nodeID: nodeID, delta: safeDelta, timestamp: ts, physics: &physics, gesture: &gesture
      )
    } else if hasNativePhases
      || (gesture.hasNativePhases && (phase == .cancelled || phase == .ended))
    {
      changed = handleNativeScrollGesture(
        nodeID: nodeID, delta: safeDelta, phase: phase, momentumPhase: momentumPhase,
        timestamp: ts, physics: &physics, gesture: &gesture
      )
    } else {
      changed = handleFallbackScrollGesture(
        nodeID: nodeID, delta: safeDelta, phase: phase, timestamp: ts,
        physics: &physics, gesture: &gesture
      )
    }
    scrollStates[nodeID] = physics
    if gesture.shouldRetain {
      scrollGestures[nodeID] = gesture
    } else {
      scrollGestures.removeValue(forKey: nodeID)
    }
    if changed { backend.invalidateDamage() }
    return changed
  }

  /// Records an incoming `@AppActor` virtual-scroll row-window sync so the subsequent commit
  /// preserves continuous 120 Hz scroll offset and velocity rather than treating it as a jump.
  public func markVirtualScrollSynced(nodeID: NodeID, offset: Double) {
    guard offset.isFinite else { return }
    lastSyncedVirtualOffsets[nodeID] = max(offset, 0.0)
  }

  /// Single-hop snapshot of live scroll offsets and activity for virtual-scroll synchronization.
  public func virtualScrollSyncSnapshot(for nodeIDs: [NodeID]? = nil) -> [VirtualScrollSyncEntry] {
    let targetIDs = nodeIDs ?? Array(scrollStates.keys)
    var result: [VirtualScrollSyncEntry] = []
    result.reserveCapacity(targetIDs.count)
    for nodeID in targetIDs {
      guard let physics = scrollStates[nodeID] else { continue }
      let gesture = scrollGestures[nodeID]
      let gestureNeedsTick =
        (gesture?.isActive == true && gesture?.hasNativePhases == false)
        && ((gesture?.hasExplicitPhase == false) || physics.isCurrentlyDragging)
      let isActive =
        physics.isAnimating || physics.isCurrentlyDragging || gestureNeedsTick
        || (gesture?.isOSMomentumActive == true) || scrollAnimations[nodeID] != nil
      result.append(
        VirtualScrollSyncEntry(
          nodeID: nodeID, offsetY: physics.offset.y, maxY: physics.maxOffset.y, isActive: isActive
        )
      )
    }
    return result
  }

  private func handleNativeScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    switch phase {
    case .mayBegin:
      return nativeMayBegin(
        nodeID: nodeID, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .began, .changed:
      return nativeDragChange(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .ended, .cancelled:
      return nativeEndGesture(
        nodeID: nodeID, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .momentum:
      return nativeMomentum(
        nodeID: nodeID, delta: delta, momentumPhase: momentumPhase,
        timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .discrete:
      return applyDiscreteScroll(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    }
  }

  private func nativeMayBegin(
    nodeID: NodeID,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    let hadAnim = scrollAnimations.removeValue(forKey: nodeID) != nil
    let wasActive =
      physics.isAnimating || physics.isOverscrolled || hadAnim || gesture.isOSMomentumActive
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if physics.isOverscrolled {
      physics.beginDrag()
    } else if physics.isAnimating || hadAnim {
      physics.endDrag(velocity: .zero)
    }
    gesture.beginNative(enteredDrag: physics.isCurrentlyDragging, at: timestamp)
    let showedBar =
      wasActive ? markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp) : false
    return wasActive || showedBar
  }

  private func nativeDragChange(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    let hadAnim = scrollAnimations.removeValue(forKey: nodeID) != nil
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if !gesture.isActive || !gesture.hasNativePhases {
      gesture.beginNative(enteredDrag: true, at: timestamp)
    } else {
      gesture.isOSMomentumActive = false
      gesture.suppressOSMomentum = false
      gesture.hasOSMomentumVelocity = false
      gesture.osMomentumVelocity = .zero
      gesture.hasEnteredDrag = true
    }
    if !physics.isCurrentlyDragging { physics.beginDrag() }
    physics.drag(by: delta)
    if delta != .zero {
      gesture.recordSample(delta: delta, timestamp: timestamp)
    } else {
      gesture.lastEventTimestamp = timestamp
    }
    let showedBar = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
    return delta != .zero || hadAnim || showedBar
  }

  private func nativeEndGesture(
    nodeID: NodeID,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    let wasDragging = physics.isCurrentlyDragging
    let wasOverscrolled = physics.isOverscrolled
    let wasGestureActive = gesture.isActive
    if wasOverscrolled {
      physics.endDrag(velocity: .zero)
      gesture.suppressOSMomentum = true
      scrollGestureEndTimestamps[nodeID] = timestamp
    } else {
      if wasDragging { physics.endDrag(velocity: .zero) }
      gesture.suppressOSMomentum = false
    }
    gesture.isActive = false
    gesture.hasEnteredDrag = false
    gesture.isOSMomentumActive = false
    gesture.hasOSMomentumVelocity = false
    gesture.osMomentumVelocity = .zero
    gesture.lastEventTimestamp = timestamp
    let barTransitioned = notifyScrollBarSettledIfNeeded(
      nodeID: nodeID, physics: physics, gesture: gesture, at: timestamp
    )
    return wasDragging || wasOverscrolled || (wasGestureActive && barTransitioned)
  }

  private func nativeMomentum(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    momentumPhase: ScrollGestureMomentumPhase,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    if momentumPhase == .ended || momentumPhase == .cancelled {
      let wasOSMomentum = gesture.isOSMomentumActive
      gesture.isOSMomentumActive = false
      gesture.suppressOSMomentum = false
      gesture.hasOSMomentumVelocity = false
      gesture.osMomentumVelocity = .zero
      gesture.lastEventTimestamp = timestamp
      let barTransitioned = notifyScrollBarSettledIfNeeded(
        nodeID: nodeID, physics: physics, gesture: gesture, at: timestamp
      )
      return wasOSMomentum || barTransitioned
    }
    if gesture.isActive || gesture.suppressOSMomentum { return false }
    scrollAnimations.removeValue(forKey: nodeID)
    if physics.isCurrentlyDragging { physics.endDrag(velocity: .zero) }
    if physics.isOverscrolled {
      gesture.suppressOSMomentum = true
      gesture.isOSMomentumActive = false
      return false
    }
    let bounds = physics.maxOffset
    let canX = physics.axisLock != .vertical && bounds.x > Self.scrollableAxisThreshold
    let canY = physics.axisLock != .horizontal && bounds.y > Self.scrollableAxisThreshold
    let filtered = SIMD2(canX ? delta.x : 0.0, canY ? delta.y : 0.0)
    gesture.hasNativePhases = true
    gesture.isOSMomentumActive = true
    gesture.recordOSMomentumSample(
      delta: filtered, momentumPhase: momentumPhase, timestamp: timestamp
    )
    let proposed = physics.offset + filtered
    let crossedX = canX && (proposed.x < 0.0 || proposed.x > bounds.x)
    let crossedY = canY && (proposed.y < 0.0 || proposed.y > bounds.y)
    if !crossedX && !crossedY {
      physics.offset = proposed
      physics.velocity = .zero
      let showedBar = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
      return filtered != .zero || showedBar
    }
    let vx = Self.resolveMomentumBounceAxis(
      crossed: crossedX, scrollable: canX, proposed: proposed.x, maxBound: bounds.x,
      delta: filtered.x, tracked: gesture.osMomentumVelocity.x,
      hasTracked: gesture.hasOSMomentumVelocity, offset: &physics.offset.x
    )
    let vy = Self.resolveMomentumBounceAxis(
      crossed: crossedY, scrollable: canY, proposed: proposed.y, maxBound: bounds.y,
      delta: filtered.y, tracked: gesture.osMomentumVelocity.y,
      hasTracked: gesture.hasOSMomentumVelocity, offset: &physics.offset.y
    )
    physics.fling(velocity: SIMD2(vx, vy))
    scrollGestureEndTimestamps[nodeID] = timestamp
    gesture.suppressOSMomentum = true
    gesture.isOSMomentumActive = false
    _ = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
    return true
  }
}

extension RenderPipeline {
  /// Checks gesture timeouts: 10 s deadman watchdog for native phases, 350 ms safety watchdog for
  /// fallback explicit phases, or 45 ms inactivity release for implicit-phase devices.
  internal func stepScrollGestureInactivity(
    nodeID: NodeID,
    physics: inout ScrollPhysics,
    now: Double
  ) -> Bool? {
    guard var gesture = scrollGestures[nodeID] else { return nil }
    if !gesture.isActive {
      if gesture.isOSMomentumActive && (now - gesture.lastEventTimestamp) >= 0.5 {
        gesture.isOSMomentumActive = false
        gesture.suppressOSMomentum = false
        gesture.hasOSMomentumVelocity = false
        gesture.osMomentumVelocity = .zero
        if gesture.shouldRetain {
          scrollGestures[nodeID] = gesture
        } else {
          scrollGestures.removeValue(forKey: nodeID)
        }
        _ = notifyScrollBarSettledIfNeeded(
          nodeID: nodeID, physics: physics, gesture: gesture, at: now
        )
        return false
      }
      if !gesture.isOSMomentumActive && !physics.isAnimating
        && now - gesture.lastEventTimestamp >= 0.5
      {
        scrollGestures.removeValue(forKey: nodeID)
      }
      return nil
    }
    if gesture.hasNativePhases {
      if now - gesture.lastEventTimestamp >= ScrollGestureState.nativeDeadmanTimeout {
        if physics.isCurrentlyDragging {
          physics.endDrag(velocity: .zero)
          scrollGestureEndTimestamps[nodeID] =
            gesture.lastEventTimestamp + ScrollGestureState.nativeDeadmanTimeout
        }
        gesture.reset()
        scrollGestures.removeValue(forKey: nodeID)
        return false
      }
      return nil
    }
    if gesture.hasExplicitPhase {
      if now - gesture.lastEventTimestamp >= ScrollGestureState.explicitWatchdogTimeout {
        if physics.isCurrentlyDragging {
          physics.endDrag(velocity: .zero)
          scrollGestureEndTimestamps[nodeID] =
            gesture.lastEventTimestamp + ScrollGestureState.explicitWatchdogTimeout
        }
        gesture.reset()
        scrollGestures.removeValue(forKey: nodeID)
        return false
      }
      return physics.isCurrentlyDragging ? true : nil
    }
    if now - gesture.lastEventTimestamp >= ScrollGestureState.inactivityReleaseTimeout {
      let releaseVelocity = gesture.computeReleaseVelocity(
        at: gesture.lastEventTimestamp, physics: physics, cancelled: false,
        isInactivityFallback: true, now: now
      )
      physics.endDrag(velocity: releaseVelocity)
      scrollGestureEndTimestamps[nodeID] = gesture.lastEventTimestamp
      gesture.reset()
      scrollGestures.removeValue(forKey: nodeID)
      return false
    }
    return true
  }

  private func handleFallbackScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    phase: ScrollGesturePhase,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    switch phase {
    case .mayBegin:
      return fallbackMayBegin(
        nodeID: nodeID, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .began:
      return beginScrollGesture(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .changed, .momentum:
      return applyPreciseScrollChange(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    case .ended, .cancelled:
      return endScrollGesture(
        nodeID: nodeID, cancelled: phase == .cancelled, timestamp: timestamp,
        physics: &physics, gesture: &gesture
      )
    case .discrete:
      return applyDiscreteScroll(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    }
  }

  private func fallbackMayBegin(
    nodeID: NodeID,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    let hadAnim = scrollAnimations.removeValue(forKey: nodeID) != nil
    let wasActive = physics.isAnimating || physics.isOverscrolled || hadAnim
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if physics.isOverscrolled {
      physics.beginDrag()
    } else if physics.isAnimating || hadAnim {
      physics.endDrag(velocity: .zero)
    }
    gesture.begin(explicit: true, enteredDrag: physics.isCurrentlyDragging, at: timestamp)
    let showedBar = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
    return wasActive || showedBar
  }

  private func beginScrollGesture(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    let hadAnim = scrollAnimations.removeValue(forKey: nodeID) != nil
    let wasActive = physics.isAnimating || physics.isOverscrolled || hadAnim
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if physics.isOverscrolled {
      physics.beginDrag()
      gesture.begin(explicit: true, enteredDrag: true, at: timestamp)
    } else {
      if wasActive { physics.endDrag(velocity: .zero) }
      gesture.begin(explicit: true, enteredDrag: false, at: timestamp)
    }
    if delta != .zero {
      return applyPreciseScrollChange(
        nodeID: nodeID, delta: delta, timestamp: timestamp, physics: &physics, gesture: &gesture
      )
    }
    return wasActive
  }

  private func applyPreciseScrollChange(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    scrollAnimations.removeValue(forKey: nodeID)
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if !gesture.isActive {
      physics.beginDrag()
      gesture.begin(explicit: false, enteredDrag: true, at: timestamp)
    } else if !gesture.hasEnteredDrag || !physics.isCurrentlyDragging {
      physics.beginDrag()
      gesture.hasEnteredDrag = true
    }
    physics.drag(by: delta)
    if delta != .zero {
      gesture.recordSample(delta: delta, timestamp: timestamp)
    } else {
      gesture.lastEventTimestamp = timestamp
    }
    _ = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
    return true
  }

  private func endScrollGesture(
    nodeID: NodeID,
    cancelled: Bool,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    guard gesture.isActive else { return false }
    let wasDragging = physics.isCurrentlyDragging
    if wasDragging {
      let releaseVelocity = gesture.computeReleaseVelocity(
        at: timestamp, physics: physics, cancelled: cancelled,
        isInactivityFallback: false, now: timestamp
      )
      physics.endDrag(velocity: releaseVelocity)
      scrollGestureEndTimestamps[nodeID] = timestamp
    }
    gesture.reset()
    let barTransitioned = notifyScrollBarSettledIfNeeded(
      nodeID: nodeID, physics: physics, gesture: gesture, at: timestamp
    )
    return wasDragging || barTransitioned
  }

  private func applyDiscreteScroll(
    nodeID: NodeID,
    delta: SIMD2<Double>,
    timestamp: Double,
    physics: inout ScrollPhysics,
    gesture: inout ScrollGestureState
  ) -> Bool {
    gesture.reset()
    scrollGestureEndTimestamps.removeValue(forKey: nodeID)
    if hasAttachedSurface {
      if physics.isCurrentlyDragging { physics.endDrag(velocity: .zero) }
      let bounds = physics.maxOffset
      let canX = physics.axisLock != .vertical && bounds.x > Self.scrollableAxisThreshold
      let canY = physics.axisLock != .horizontal && bounds.y > Self.scrollableAxisThreshold
      let baseTarget = scrollAnimations[nodeID]?.target ?? physics.offset
      let nextTarget = SIMD2(
        min(max(baseTarget.x + (canX ? delta.x : 0.0), 0.0), bounds.x),
        min(max(baseTarget.y + (canY ? delta.y : 0.0), 0.0), bounds.y)
      )
      let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
      let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
      physics.offset = SIMD2(curX, curY)
      if abs(curX - nextTarget.x) <= 0.05 && abs(curY - nextTarget.y) <= 0.05 {
        scrollAnimations.removeValue(forKey: nodeID)
        physics.offset = nextTarget
        physics.velocity = .zero
      } else {
        scrollAnimations[nodeID] = ScrollSpringTarget(
          target: nextTarget, spring: Self.discreteWheelSpring
        )
        scrollGestureEndTimestamps[nodeID] = timestamp
      }
      _ = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
      return true
    }
    scrollAnimations.removeValue(forKey: nodeID)
    physics.beginDrag()
    physics.drag(by: delta)
    physics.endDrag(velocity: .zero)
    scrollGestureEndTimestamps[nodeID] = timestamp
    _ = markScrollBarActive(nodeID: nodeID, physics: physics, at: timestamp)
    return true
  }

  private static func resolveMomentumBounceAxis(
    crossed: Bool,
    scrollable: Bool,
    proposed: Double,
    maxBound: Double,
    delta: Double,
    tracked: Double,
    hasTracked: Bool,
    offset: inout Double
  ) -> Double {
    if crossed {
      offset = proposed < 0.0 ? 0.0 : maxBound
      let fallback = min(
        max(
          delta / ScrollGestureState.defaultFirstMomentumDT,
          -ScrollGestureState.maxOSMomentumSpeed
        ),
        ScrollGestureState.maxOSMomentumSpeed
      )
      return (hasTracked && tracked * delta > 0.0 && abs(tracked) > 1.0) ? tracked : fallback
    }
    if scrollable {
      offset = proposed
      return hasTracked ? tracked : 0.0
    }
    return 0.0
  }
}
