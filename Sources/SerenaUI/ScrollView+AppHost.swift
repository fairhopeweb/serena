internal import SerenaCore
internal import SerenaHost
internal import SerenaLayout
internal import SerenaMotion
public import SerenaRuntime

// MARK: - SerenaAppHost Scroll Integration

extension SerenaAppHost {
  public func scrollGeometry(forKey key: String) async -> ScrollGeometry? {
    guard let id = keyToNodeID[key] else { return nil }
    return await session.scrollGeometry(for: id)
  }

  public func setScrollOffset(
    forKey key: String,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) async {
    guard let id = keyToNodeID[key] else { return }
    await session.setScrollOffset(for: id, offset: offset, animated: animated)
    let bucket = subtreeCache.scrollHost
    guard let g = await session.scrollGeometry(for: id) else { return }
    if var reg = bucket.scrollRegistrations[id] {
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
          bucket.scrollRegistrations[id] = reg
          if current != before {
            ScrollDirtyScope.$isActive.withValue(true) {
              binding.wrappedValue = current
            }
          }
          if var refreshed = bucket.scrollRegistrations[id] {
            refreshed.lastAppliedSnapshot = binding.wrappedValue
            bucket.scrollRegistrations[id] = refreshed
          }
        } else {
          bucket.scrollRegistrations[id] = reg
        }
      } else {
        bucket.scrollRegistrations[id] = reg
      }
    }
    ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
    await refreshNativeSurfaceScrollPlacementsIfNeeded()
  }

  public func syncScrollState() async {
    let bucket = subtreeCache.scrollHost
    for id in Array(bucket.scrollRegistrations.keys) {
      guard let initReg = bucket.scrollRegistrations[id] else { continue }
      if initReg.isIndexedList {
        await syncIndexedListRegistration(id: id, in: bucket)
        continue
      }
      guard var g = await session.scrollGeometry(for: id) else { continue }
      if let pending = initReg.pendingProxyScroll,
        pending.revision != initReg.lastAppliedProxyRevision
      {
        g = await applyProxyScroll(pending, id: id, geometry: g, in: bucket)
      }
      if let freshReg = bucket.scrollRegistrations[id],
        let binding = freshReg.positionBinding
      {
        g = await syncPositionBinding(binding, id: id, geometry: g, in: bucket)
      } else if var fresh = bucket.scrollRegistrations[id] {
        fresh.lastSyncedGeometry = g
        bucket.scrollRegistrations[id] = fresh
      }
      ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
    }
  }

  internal func applyPendingProgrammaticScrollPositions() async {
    let bucket = subtreeCache.scrollHost
    for id in Array(bucket.scrollRegistrations.keys) {
      guard let reg = bucket.scrollRegistrations[id] else { continue }
      if reg.isIndexedList { continue }
      let hasProxy =
        reg.pendingProxyScroll.map { $0.revision != reg.lastAppliedProxyRevision } ?? false
      let hasPos =
        reg.positionBinding.map {
          ScrollRuntimeCoordinator.needsProgrammaticApply($0.wrappedValue, reg)
        } ?? false
      guard hasProxy || hasPos else { continue }
      guard var g = await session.scrollGeometry(for: id) else { continue }
      if let pending = reg.pendingProxyScroll, pending.revision != reg.lastAppliedProxyRevision {
        g = await applyProxyScroll(pending, id: id, geometry: g, in: bucket)
      }
      if let binding = bucket.scrollRegistrations[id]?.positionBinding {
        g = await syncPositionBinding(binding, id: id, geometry: g, in: bucket)
      }
      ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
    }
  }

  internal func syncUserScrollPosition(for id: NodeID) async {
    let bucket = subtreeCache.scrollHost
    guard let reg = bucket.scrollRegistrations[id],
      let binding = reg.positionBinding
    else { return }
    guard let g = await session.scrollGeometry(for: id) else { return }
    writeUserScrollBack(binding: binding, id: id, geometry: g, forceUserFlag: true, in: bucket)
  }

  @discardableResult
  public func applyScrollSnap(
    forKey key: String,
    projectedOffset: SIMD2<Double>? = nil,
    velocity: SIMD2<Double> = .zero
  ) async -> SIMD2<Float>? {
    guard let id = keyToNodeID[key] else { return nil }
    return await applyScrollSnap(for: id, projectedOffset: projectedOffset, velocity: velocity)
  }

  @discardableResult
  internal func applyScrollSnap(
    for id: NodeID,
    projectedOffset: SIMD2<Double>? = nil,
    velocity: SIMD2<Double> = .zero
  ) async -> SIMD2<Float>? {
    guard let g = await session.scrollGeometry(for: id) else { return nil }
    let reg = subtreeCache.scrollHost.scrollRegistrations[id]
    let targetBehavior = reg?.targetBehavior ?? .free
    let axis = reg?.axisLock ?? .vertical
    let cur = SIMD2(Double(g.contentOffset.x), Double(g.contentOffset.y))
    let proj = projectedOffset ?? cur
    let xBehavior = resolveSnapBehavior(
      targetBehavior, isHorizontal: true, id: id, geometry: g, reg: reg
    )
    let yBehavior = resolveSnapBehavior(
      targetBehavior, isHorizontal: false, id: id, geometry: g, reg: reg
    )
    let tx =
      axis == .vertical
      ? cur.x
      : ScrollSnapPlanner.snapTarget(
        projectedOffset: proj.x,
        currentOffset: cur.x,
        velocity: velocity.x,
        maxOffset: max(0.0, Double(g.contentSize.x - g.containerSize.x)),
        behavior: xBehavior
      )
    let ty =
      axis == .horizontal
      ? cur.y
      : ScrollSnapPlanner.snapTarget(
        projectedOffset: proj.y,
        currentOffset: cur.y,
        velocity: velocity.y,
        maxOffset: max(0.0, Double(g.contentSize.y - g.containerSize.y)),
        behavior: yBehavior
      )
    let snapped = SIMD2(Float(tx), Float(ty))
    await session.applyScrollSnap(for: id, targetOffset: snapped)
    needsPresent = true
    return snapped
  }

  internal func applyScrollSnapIfNeeded(
    for id: NodeID,
    phase: ScrollPhase,
    momentumPhase: ScrollMomentumPhase,
    hasNativePhases: Bool
  ) async {
    guard let reg = subtreeCache.scrollHost.scrollRegistrations[id],
      reg.targetBehavior != .free
    else { return }
    let shouldSnap =
      phase == .discrete
      || (phase == .ended && !hasNativePhases)
      || (phase == .momentum && (momentumPhase == .ended || momentumPhase == .cancelled))
    guard shouldSnap else { return }
    guard let kin = await session.pipeline.scrollSnapKinematics(for: id) else { return }
    _ = await applyScrollSnap(
      for: id,
      projectedOffset: kin.projectedOffset,
      velocity: kin.velocity
    )
  }
}

// MARK: - Private Scroll Sync & Snap Helpers

extension SerenaAppHost {
  private func syncIndexedListRegistration(id: NodeID, in bucket: ScrollHostBucket) async {
    guard let reg = bucket.scrollRegistrations[id] else { return }
    if let binding = reg.positionBinding {
      let current = binding.wrappedValue
      if ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg),
        let onListCommand = reg.onListCommand
      {
        let resolved = onListCommand(current)
        if var fresh = bucket.scrollRegistrations[id] {
          fresh.hasAppliedInitialPosition = true
          fresh.lastAppliedRevision = current.commandRevision
          var synced = current
          if let resolved { synced.point = ScrollPosition.sanitize(resolved) }
          fresh.lastAppliedSnapshot = synced
          bucket.scrollRegistrations[id] = fresh
          if binding.wrappedValue.commandRevision == current.commandRevision
            && binding.wrappedValue != synced
          {
            binding.wrappedValue = synced
          }
          if var afterWrite = bucket.scrollRegistrations[id] {
            afterWrite.lastAppliedSnapshot = binding.wrappedValue
            bucket.scrollRegistrations[id] = afterWrite
          }
        }
        if let resolved, let g = await session.scrollGeometry(for: id) {
          let target = SIMD2(Float(resolved.x), Float(resolved.y))
          await session.setScrollOffset(for: id, offset: target, animated: current.animated)
          let updated = await session.scrollGeometry(for: id) ?? g
          if var fresh = bucket.scrollRegistrations[id] {
            fresh.lastSyncedGeometry = updated
            bucket.scrollRegistrations[id] = fresh
          }
          ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: updated)
        }
        return
      }
    }
    guard let g = await session.scrollGeometry(for: id) else { return }
    if let fresh = bucket.scrollRegistrations[id], let binding = fresh.positionBinding {
      writeUserScrollBack(binding: binding, id: id, geometry: g, forceUserFlag: false, in: bucket)
    } else if var fresh = bucket.scrollRegistrations[id] {
      fresh.lastSyncedGeometry = g
      bucket.scrollRegistrations[id] = fresh
    }
    ScrollRuntimeCoordinator.evaluateObservers(in: bucket, for: id, geometry: g)
  }

  private func applyProxyScroll(
    _ pending: ScrollRuntimeCoordinator.PendingProxyScroll,
    id: NodeID,
    geometry: ScrollGeometry,
    in bucket: ScrollHostBucket
  ) async -> ScrollGeometry {
    guard let reg = bucket.scrollRegistrations[id] else { return geometry }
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
    if var fresh = bucket.scrollRegistrations[id] {
      fresh.lastAppliedProxyRevision = pending.revision
      fresh.lastSyncedGeometry = updated
      bucket.scrollRegistrations[id] = fresh
    }
    return updated
  }

  private func syncPositionBinding(
    _ binding: Binding<ScrollPosition>,
    id: NodeID,
    geometry: ScrollGeometry,
    in bucket: ScrollHostBucket
  ) async -> ScrollGeometry {
    guard let reg = bucket.scrollRegistrations[id] else { return geometry }
    let current = binding.wrappedValue
    if ScrollRuntimeCoordinator.needsProgrammaticApply(current, reg) {
      let rev = current.commandRevision
      let sRect = session.lastLayoutRect(for: id) ?? .zero
      let keys = reg.childKeys
      let target = current.resolvedRuntimeOffset(for: geometry, axisLock: reg.axisLock) { tid in
        guard let k = tid.value(as: String.self),
          let cid = keys[k],
          let r = self.session.lastLayoutRect(for: cid)
        else { return nil }
        return LayoutRect(x: r.x - sRect.x, y: r.y - sRect.y, width: r.width, height: r.height)
      }
      await session.setScrollOffset(for: id, offset: target, animated: current.animated)
      let updated = await session.scrollGeometry(for: id) ?? geometry
      if var fresh = bucket.scrollRegistrations[id] {
        fresh.hasAppliedInitialPosition = true
        fresh.lastAppliedRevision = rev
        fresh.lastSyncedGeometry = updated
        var synced = current
        synced.point = ScrollPosition.sanitize(
          SIMD2(Double(updated.contentOffset.x), Double(updated.contentOffset.y))
        )
        fresh.lastAppliedSnapshot = synced
        bucket.scrollRegistrations[id] = fresh
        if binding.wrappedValue.commandRevision == rev && binding.wrappedValue != synced {
          binding.wrappedValue = synced
        }
        if var afterWrite = bucket.scrollRegistrations[id] {
          afterWrite.lastAppliedSnapshot = binding.wrappedValue
          bucket.scrollRegistrations[id] = afterWrite
        }
      }
      return updated
    }
    writeUserScrollBack(
      binding: binding, id: id, geometry: geometry, forceUserFlag: false, in: bucket
    )
    return geometry
  }

  private func writeUserScrollBack(
    binding: Binding<ScrollPosition>,
    id: NodeID,
    geometry: ScrollGeometry,
    forceUserFlag: Bool,
    in bucket: ScrollHostBucket
  ) {
    guard var fresh = bucket.scrollRegistrations[id] else { return }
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
      bucket.scrollRegistrations[id] = fresh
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
      bucket.scrollRegistrations[id] = fresh
      ScrollDirtyScope.$isActive.withValue(true) {
        binding.wrappedValue = updated
      }
      if var afterWrite = bucket.scrollRegistrations[id] {
        afterWrite.lastAppliedSnapshot = binding.wrappedValue
        bucket.scrollRegistrations[id] = afterWrite
      }
    } else {
      fresh.lastAppliedSnapshot = current
      bucket.scrollRegistrations[id] = fresh
    }
  }

  private func resolveSnapBehavior(
    _ target: ScrollTargetBehavior,
    isHorizontal: Bool,
    id: NodeID,
    geometry: ScrollGeometry,
    reg: ScrollRuntimeCoordinator.Registration?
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

  internal func reconcileAutoMeasuredListRows(liveNodeIDs: Set<NodeID>) {
    let bucket = subtreeCache.scrollHost
    if !autoMeasureRetriesByNodeID.isEmpty {
      for staleID in autoMeasureRetriesByNodeID.keys
      where !liveNodeIDs.contains(staleID) || bucket.autoMeasureLists[staleID] == nil {
        autoMeasureRetriesByNodeID.removeValue(forKey: staleID)
        autoMeasureLastOffsetByNodeID.removeValue(forKey: staleID)
      }
    }
    guard !bucket.autoMeasureLists.isEmpty else { return }
    for listID in Array(bucket.autoMeasureLists.keys) {
      guard liveNodeIDs.contains(listID), let entry = bucket.autoMeasureLists[listID] else {
        bucket.autoMeasureLists.removeValue(forKey: listID)
        autoMeasureRetriesByNodeID.removeValue(forKey: listID)
        autoMeasureLastOffsetByNodeID.removeValue(forKey: listID)
        continue
      }
      let currentOffset = entry.controller.scrollOffset
      if let prevOffset = autoMeasureLastOffsetByNodeID[listID],
        abs(currentOffset - prevOffset) > 0.5
      {
        autoMeasureRetriesByNodeID[listID] = 0
      }
      autoMeasureLastOffsetByNodeID[listID] = currentOffset

      let retries = autoMeasureRetriesByNodeID[listID] ?? 0
      guard retries < 3 else { continue }

      var anyChanged = false
      for item in entry.rows {
        guard let rect = session.lastLayoutRect(for: item.nodeID),
          rect.height.isFinite, rect.height > 0
        else { continue }
        let measuredH = Double(rect.height)
        let currentH = entry.controller.index.height(at: item.index)
        if abs(measuredH - currentH) > 0.5 {
          let delta = entry.controller.reportMeasuredHeight(at: item.index, height: measuredH)
          if abs(delta) > 0.5 { anyChanged = true }
        }
      }
      if anyChanged {
        let nextRetries = retries + 1
        autoMeasureRetriesByNodeID[listID] = nextRetries
        if nextRetries < 3 {
          subtreeCache.markSubtreesContainingForGeometryRetry(listID)
        }
      } else {
        autoMeasureRetriesByNodeID[listID] = 0
      }
    }
  }
}
