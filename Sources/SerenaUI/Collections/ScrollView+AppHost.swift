internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaMotion
public import SerenaRuntime

// MARK: - Public SerenaAppHost Scroll Integration

extension SerenaAppHost {
  public func scrollGeometry(forKey key: String) async -> ScrollGeometry? {
    guard let id = tables.keyToNodeID[key] else { return nil }
    return await session.scrollGeometry(for: id)
  }

  public func setScrollOffset(
    forKey key: String,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) async {
    guard let id = tables.keyToNodeID[key] else { return }
    await subtreeCache.scrollHost.setScrollOffset(
      for: id, offset: offset, animated: animated, session: session
    )
    await deliverScrollUpdates()
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
  }

  public func syncScrollState() async {
    await subtreeCache.scrollHost.syncScrollState(session: session)
    await deliverScrollUpdates()
  }

  internal func applyPendingProgrammaticScrollPositions() async {
    await subtreeCache.scrollHost.applyPendingProgrammaticScrollPositions(session: session)
    await deliverScrollUpdates(afterCommit: true)
  }

  internal func syncUserScrollPosition(for id: NodeID) async {
    await subtreeCache.scrollHost.syncUserScrollPosition(for: id, session: session)
  }

  @discardableResult
  public func applyScrollSnap(
    forKey key: String,
    projectedOffset: SIMD2<Double>? = nil,
    velocity: SIMD2<Double> = .zero
  ) async -> SIMD2<Float>? {
    guard let id = tables.keyToNodeID[key] else { return nil }
    return await subtreeCache.scrollHost.applyScrollSnap(
      for: id, projectedOffset: projectedOffset, velocity: velocity,
      session: session, markNeedsPresent: { needsPresent = true }
    )
  }

  internal func applyScrollSnapIfNeeded(
    for id: NodeID,
    phase: ScrollInputPhase,
    momentumPhase: ScrollMomentumPhase,
    hasNativePhases: Bool
  ) async {
    await subtreeCache.scrollHost.applyScrollSnapIfNeeded(
      for: id, phase: phase, momentumPhase: momentumPhase,
      hasNativePhases: hasNativePhases, session: session,
      markNeedsPresent: { needsPresent = true }
    )
  }
}

// MARK: - ScrollHostBucket Sync, Proxy, & Snap Coordinator

extension ScrollHostBucket {
  internal func setScrollOffset(
    for id: NodeID,
    offset: SIMD2<Float>,
    animated: Bool,
    session: AppSession
  ) async {
    await session.setScrollOffset(for: id, offset: offset, animated: animated)
    guard let g = await session.scrollGeometry(for: id) else { return }
    if var reg = scrollRegistrations[id] {
      reg.lastSyncedGeometry = g
      if let binding = reg.positionBinding {
        let before = binding.wrappedValue
        var current = before
        if !ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg) {
          current.point = ScrollPosition.sanitize(
            SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y))
          )
          reg.hasAppliedInitialPosition = true
          reg.lastAppliedRevision = current.commandRevision
          reg.lastAppliedSnapshot = current
          scrollRegistrations[id] = reg
          if current != before {
            ScrollDirtyScope.$isActive.withValue(true) {
              binding.wrappedValue = current
            }
          }
          if var refreshed = scrollRegistrations[id] {
            refreshed.lastAppliedSnapshot = binding.wrappedValue
            scrollRegistrations[id] = refreshed
          }
        } else {
          scrollRegistrations[id] = reg
        }
      } else {
        scrollRegistrations[id] = reg
      }
    }
    ScrollRuntimeCoordinator.evaluateObservers(in: self, for: id, geometry: g)
  }

  internal func syncScrollState(session: AppSession) async {
    for id in Array(scrollRegistrations.keys) {
      guard let initReg = scrollRegistrations[id] else { continue }
      if initReg.isIndexedList {
        await syncIndexedListRegistration(id: id, session: session)
        continue
      }
      guard var g = await session.scrollGeometry(for: id),
        let live = scrollRegistrations[id], !live.isIndexedList
      else { continue }
      if let pending = live.pendingProxyScroll,
        pending.revision != live.lastAppliedProxyRevision
      {
        g = await applyProxyScroll(pending, id: id, geometry: g, session: session)
      }
      if let freshReg = scrollRegistrations[id], let binding = freshReg.positionBinding {
        g = await syncPositionBinding(binding, id: id, geometry: g, session: session)
      } else if var fresh = scrollRegistrations[id] {
        fresh.lastSyncedGeometry = g
        scrollRegistrations[id] = fresh
      }
      ScrollRuntimeCoordinator.evaluateObservers(in: self, for: id, geometry: g)
    }
  }

  internal func applyPendingProgrammaticScrollPositions(session: AppSession) async {
    for id in Array(scrollRegistrations.keys) {
      guard let reg = scrollRegistrations[id], !reg.isIndexedList else { continue }
      let hasProxy =
        reg.pendingProxyScroll.map { $0.revision != reg.lastAppliedProxyRevision } ?? false
      let hasPos =
        reg.positionBinding.map {
          ScrollRuntimeCoordinator.needsProgrammaticApply($0.wrappedValue, reg)
        } ?? false
      guard hasProxy || hasPos else { continue }
      guard var g = await session.scrollGeometry(for: id),
        let live = scrollRegistrations[id], !live.isIndexedList
      else { continue }
      if let pending = live.pendingProxyScroll, pending.revision != live.lastAppliedProxyRevision {
        g = await applyProxyScroll(pending, id: id, geometry: g, session: session)
      }
      if let binding = scrollRegistrations[id]?.positionBinding {
        g = await syncPositionBinding(binding, id: id, geometry: g, session: session)
      }
      ScrollRuntimeCoordinator.evaluateObservers(in: self, for: id, geometry: g)
    }
  }

  internal func syncUserScrollPosition(for id: NodeID, session: AppSession) async {
    guard let g = await session.scrollGeometry(for: id),
      let binding = scrollRegistrations[id]?.positionBinding
    else { return }
    writeUserScrollBack(binding: binding, id: id, geometry: g, forceUserFlag: true)
  }

  @discardableResult
  internal func applyScrollSnap(
    for id: NodeID,
    projectedOffset: SIMD2<Double>?,
    velocity: SIMD2<Double>,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async -> SIMD2<Float>? {
    guard let g = await session.scrollGeometry(for: id) else { return nil }
    let reg = scrollRegistrations[id]
    let targetBehavior = reg?.targetBehavior ?? .free
    let axis = reg?.axisLock ?? .vertical
    let cur = SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y))
    let proj = projectedOffset ?? cur
    let xBehavior = resolveSnapBehavior(
      targetBehavior, isHorizontal: true, id: id, geometry: g, reg: reg, session: session
    )
    let yBehavior = resolveSnapBehavior(
      targetBehavior, isHorizontal: false, id: id, geometry: g, reg: reg, session: session
    )
    let tx =
      axis == .vertical
      ? cur.x
      : ScrollSnapPlanner.snapTarget(
        projectedOffset: proj.x, currentOffset: cur.x, velocity: velocity.x,
        maxOffset: max(0.0, Double(g.contentSize.x - g.containerSize.x)), behavior: xBehavior
      )
    let ty =
      axis == .horizontal
      ? cur.y
      : ScrollSnapPlanner.snapTarget(
        projectedOffset: proj.y, currentOffset: cur.y, velocity: velocity.y,
        maxOffset: max(0.0, Double(g.contentSize.y - g.containerSize.y)), behavior: yBehavior
      )
    let snapped = SIMD2(Float(tx), Float(ty))
    await session.applyScrollSnap(for: id, targetOffset: snapped)
    markNeedsPresent()
    return snapped
  }

  internal func applyScrollSnapIfNeeded(
    for id: NodeID,
    phase: ScrollInputPhase,
    momentumPhase: ScrollMomentumPhase,
    hasNativePhases: Bool,
    session: AppSession,
    markNeedsPresent: () -> Void
  ) async {
    guard let reg = scrollRegistrations[id], reg.targetBehavior != .free else { return }
    let shouldSnap =
      phase == .discrete
      || (phase == .ended && !hasNativePhases)
      || (phase == .momentum && (momentumPhase == .ended || momentumPhase == .cancelled))
    guard shouldSnap else { return }
    guard let kin = await session.pipeline.scrollSnapKinematics(for: id) else { return }
    _ = await applyScrollSnap(
      for: id, projectedOffset: kin.projectedOffset, velocity: kin.velocity,
      session: session, markNeedsPresent: markNeedsPresent
    )
  }

  private func syncIndexedListRegistration(id: NodeID, session: AppSession) async {
    guard let reg = scrollRegistrations[id] else { return }
    if let binding = reg.positionBinding {
      let current = binding.wrappedValue
      if ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg),
        let onListCommand = reg.onListCommand
      {
        let resolved = onListCommand(current)
        if var fresh = scrollRegistrations[id] {
          fresh.hasAppliedInitialPosition = true
          fresh.lastAppliedRevision = current.commandRevision
          var synced = current
          if let resolved { synced.point = ScrollPosition.sanitize(resolved) }
          fresh.lastAppliedSnapshot = synced
          scrollRegistrations[id] = fresh
          if binding.wrappedValue.commandRevision == current.commandRevision
            && binding.wrappedValue != synced
          {
            binding.wrappedValue = synced
          }
          if var afterWrite = scrollRegistrations[id] {
            afterWrite.lastAppliedSnapshot = binding.wrappedValue
            scrollRegistrations[id] = afterWrite
          }
        }
        if let resolved, let g = await session.scrollGeometry(for: id) {
          let target = SIMD2(Float(resolved.x), Float(resolved.y))
          await session.setScrollOffset(for: id, offset: target, animated: current.animated)
          let updated = await session.scrollGeometry(for: id) ?? g
          if var fresh = scrollRegistrations[id] {
            fresh.lastSyncedGeometry = updated
            scrollRegistrations[id] = fresh
          }
          ScrollRuntimeCoordinator.evaluateObservers(in: self, for: id, geometry: updated)
        }
        return
      }
    }
    guard let g = await session.scrollGeometry(for: id) else { return }
    if let fresh = scrollRegistrations[id], let binding = fresh.positionBinding {
      writeUserScrollBack(binding: binding, id: id, geometry: g, forceUserFlag: false)
    } else if var fresh = scrollRegistrations[id] {
      fresh.lastSyncedGeometry = g
      scrollRegistrations[id] = fresh
    }
    ScrollRuntimeCoordinator.evaluateObservers(in: self, for: id, geometry: g)
  }

  private func applyProxyScroll(
    _ pending: ScrollRuntimeCoordinator.PendingProxyScroll,
    id: NodeID,
    geometry: ScrollGeometry,
    session: AppSession
  ) async -> ScrollGeometry {
    guard let reg = scrollRegistrations[id] else { return geometry }
    let sRect = session.lastLayoutRect(for: id) ?? .zero
    var target = geometry.contentOffset
    if let key = pending.targetID.base as? String,
      let cid = reg.childKeys[key],
      let r = session.lastLayoutRect(for: cid)
    {
      let rel = LayoutRect(x: r.x - sRect.x, y: r.y - sRect.y, width: r.width, height: r.height)
      let maxOff = SIMD2(
        max(0.0, Double(geometry.contentSize.x - geometry.containerSize.x)),
        max(0.0, Double(geometry.contentSize.y - geometry.containerSize.y))
      )
      let raw = ScrollPosition.sanitize(
        ScrollPosition.anchoredRectOffset(rel, anchor: pending.anchor, geometry: geometry)
      )
      target = SIMD2(Float(min(raw.x, maxOff.x)), Float(min(raw.y, maxOff.y)))
    }
    await session.setScrollOffset(for: id, offset: target, animated: pending.animated)
    let updated = await session.scrollGeometry(for: id) ?? geometry
    if var fresh = scrollRegistrations[id] {
      fresh.lastAppliedProxyRevision = pending.revision
      fresh.lastSyncedGeometry = updated
      scrollRegistrations[id] = fresh
    }
    return updated
  }

  private func syncPositionBinding(
    _ binding: Binding<ScrollPosition>,
    id: NodeID,
    geometry: ScrollGeometry,
    session: AppSession
  ) async -> ScrollGeometry {
    guard let reg = scrollRegistrations[id] else { return geometry }
    let current = binding.wrappedValue
    if ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg) {
      let rev = current.commandRevision
      let sRect = session.lastLayoutRect(for: id) ?? .zero
      let keys = reg.childKeys
      let target = current.resolvedRuntimeOffset(for: geometry, axisLock: reg.axisLock) { tid in
        guard let k = tid.value(as: String.self),
          let cid = keys[k],
          let r = session.lastLayoutRect(for: cid)
        else { return nil }
        return LayoutRect(x: r.x - sRect.x, y: r.y - sRect.y, width: r.width, height: r.height)
      }
      await session.setScrollOffset(for: id, offset: target, animated: current.animated)
      let updated = await session.scrollGeometry(for: id) ?? geometry
      if var fresh = scrollRegistrations[id], let binding = fresh.positionBinding,
        binding.wrappedValue == current
      {
        fresh.hasAppliedInitialPosition = true
        fresh.lastAppliedRevision = rev
        fresh.lastSyncedGeometry = updated
        var synced = current
        synced.point = ScrollPosition.sanitize(
          SIMD2(Double(updated.contentOffset.x), Double(updated.contentOffset.y))
        )
        fresh.lastAppliedSnapshot = synced
        scrollRegistrations[id] = fresh
        if binding.wrappedValue.commandRevision == rev && binding.wrappedValue != synced {
          binding.wrappedValue = synced
        }
        if var afterWrite = scrollRegistrations[id] {
          afterWrite.lastAppliedSnapshot = binding.wrappedValue
          scrollRegistrations[id] = afterWrite
        }
      }
      return updated
    }
    writeUserScrollBack(binding: binding, id: id, geometry: geometry, forceUserFlag: false)
    return geometry
  }

  private func writeUserScrollBack(
    binding: Binding<ScrollPosition>,
    id: NodeID,
    geometry: ScrollGeometry,
    forceUserFlag: Bool
  ) {
    guard var fresh = scrollRegistrations[id] else { return }
    let current = binding.wrappedValue
    guard !ScrollRuntimeCoordinator.needsProgrammaticApply(current, fresh) else { return }
    let prevOff = fresh.lastSyncedGeometry?.contentOffset ?? .zero
    let maxOff = SIMD2(
      max(0.0, Double(geometry.contentSize.x - geometry.containerSize.x)),
      max(0.0, Double(geometry.contentSize.y - geometry.containerSize.y))
    )
    let rawOff = SIMD2(Double(geometry.contentOffset.x), Double(geometry.contentOffset.y))
    let clampedPoint = SIMD2(
      min(max(rawOff.x.isFinite ? rawOff.x : 0.0, 0.0), maxOff.x),
      min(max(rawOff.y.isFinite ? rawOff.y : 0.0, 0.0), maxOff.y)
    )
    let drifted =
      abs(geometry.contentOffset.x - prevOff.x) > 1e-3
      || abs(geometry.contentOffset.y - prevOff.y) > 1e-3
    fresh.hasAppliedInitialPosition = true
    fresh.lastSyncedGeometry = geometry
    guard drifted || forceUserFlag else {
      if fresh.lastAppliedSnapshot == nil { fresh.lastAppliedSnapshot = current }
      scrollRegistrations[id] = fresh
      return
    }
    var updated = current
    let needsWrite =
      updated.point != clampedPoint || !updated.isPositionedByUser
      || updated.id != nil || updated.edge != nil
    if needsWrite {
      updated.point = clampedPoint
      updated.id = nil
      updated.edge = nil
      updated.isPositionedByUser = true
      fresh.lastAppliedRevision = updated.commandRevision
      fresh.lastAppliedSnapshot = updated
      scrollRegistrations[id] = fresh
      ScrollDirtyScope.$isActive.withValue(true) {
        binding.wrappedValue = updated
      }
      if var afterWrite = scrollRegistrations[id] {
        afterWrite.lastAppliedSnapshot = binding.wrappedValue
        scrollRegistrations[id] = afterWrite
      }
    } else {
      fresh.lastAppliedSnapshot = current
      scrollRegistrations[id] = fresh
    }
  }

  private func resolveSnapBehavior(
    _ target: ScrollTargetBehavior,
    isHorizontal: Bool,
    id: NodeID,
    geometry: ScrollGeometry,
    reg: ScrollRuntimeCoordinator.Registration?,
    session: AppSession
  ) -> ScrollSnapBehavior {
    switch target {
    case .free:
      return .none
    case .paging:
      let extent = Double(isHorizontal ? geometry.containerSize.x : geometry.containerSize.y)
      return extent > 0.0 ? .paging(pageExtent: extent) : .none
    case .viewAligned:
      guard let reg, let sRect = session.lastLayoutRect(for: id) else { return .none }
      var offsets: [Double] = []
      offsets.reserveCapacity(reg.snapChildNodeIDs.count)
      for cid in reg.snapChildNodeIDs {
        guard let r = session.lastLayoutRect(for: cid) else { continue }
        let delta = Double(isHorizontal ? (r.x - sRect.x) : (r.y - sRect.y))
        if delta.isFinite && delta >= 0.0 { offsets.append(delta) }
      }
      return offsets.isEmpty ? .none : .viewAligned(itemOffsets: offsets)
    }
  }
}
