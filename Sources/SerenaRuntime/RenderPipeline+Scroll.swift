import SerenaGPU
import SerenaLayout
import SerenaMotion

internal struct ScrollSpringTarget: BitwiseCopyable, Sendable, Equatable {
  var target: SIMD2<Double>
  var spring: Spring
}

extension RenderPipeline {
  private static let scrollPositionEpsilon = 0.05
  private static let scrollVelocityEpsilon = 0.5

  /// Returns live scroll viewport geometry for `nodeID`, or `nil` when `nodeID` is not a mounted
  /// scrollable container.
  public func scrollGeometry(for nodeID: NodeID) -> ScrollGeometry? {
    guard let physics = scrollStates[nodeID] else {
      return nil
    }
    let ox = Self.finiteFloat(physics.offset.x)
    let oy = Self.finiteFloat(physics.offset.y)
    let cw = Self.finiteNonNegativeFloat(physics.contentSize.x)
    let ch = Self.finiteNonNegativeFloat(physics.contentSize.y)
    let vw = Self.finiteNonNegativeFloat(physics.viewportSize.x)
    let vh = Self.finiteNonNegativeFloat(physics.viewportSize.y)
    return ScrollGeometry(
      contentOffset: SIMD2(ox, oy),
      contentSize: SIMD2(cw, ch),
      containerSize: SIMD2(vw, vh),
      visibleRect: LayoutRect(x: ox, y: oy, width: vw, height: vh)
    )
  }

  /// Returns live `ScrollGeometry` snapshots for all currently mounted scroll containers.
  public func allScrollGeometries() -> [NodeID: ScrollGeometry] {
    var result: [NodeID: ScrollGeometry] = [:]
    result.reserveCapacity(scrollStates.count)
    for nodeID in scrollStates.keys {
      if let geometry = scrollGeometry(for: nodeID) {
        result[nodeID] = geometry
      }
    }
    return result
  }

  /// Programmatically updates the scroll offset of `nodeID`, clamping cleanly to `[0, maxScroll]`,
  /// canceling any active fling velocity, optionally animating via spring, and marking damage.
  public func setScrollOffset(
    for nodeID: NodeID,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) {
    guard var physics = scrollStates[nodeID] else {
      return
    }
    let clamped = Self.clampScrollTarget(offset, bounds: physics.maxOffset)
    physics.endDrag(velocity: .zero)
    let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
    let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
    physics.offset = SIMD2(curX, curY)

    let alreadyAtTarget =
      abs(curX - clamped.x) <= Self.scrollPositionEpsilon
      && abs(curY - clamped.y) <= Self.scrollPositionEpsilon
    if animated && !alreadyAtTarget {
      scrollAnimations[nodeID] = ScrollSpringTarget(target: clamped, spring: physics.bounceSpring)
    } else {
      scrollAnimations.removeValue(forKey: nodeID)
      physics.offset = clamped
    }
    scrollStates[nodeID] = physics
    backend.invalidateDamage()
  }

  /// Animates `nodeID`'s scroll position onto `targetOffset` (clamped to `[0, maxScroll]`) using a
  /// critically damped spring while preserving current release velocity.
  public func applyScrollSnap(for nodeID: NodeID, targetOffset: SIMD2<Float>) {
    guard var physics = scrollStates[nodeID] else {
      return
    }
    let clamped = Self.clampScrollTarget(targetOffset, bounds: physics.maxOffset)
    let safeVel = SIMD2(
      physics.velocity.x.isFinite ? physics.velocity.x : 0.0,
      physics.velocity.y.isFinite ? physics.velocity.y : 0.0
    )
    physics.endDrag(velocity: safeVel)
    let curX = physics.offset.x.isFinite ? physics.offset.x : 0.0
    let curY = physics.offset.y.isFinite ? physics.offset.y : 0.0
    physics.offset = SIMD2(curX, curY)

    let settled =
      abs(curX - clamped.x) <= Self.scrollPositionEpsilon
      && abs(curY - clamped.y) <= Self.scrollPositionEpsilon
      && abs(physics.velocity.x) <= Self.scrollVelocityEpsilon
      && abs(physics.velocity.y) <= Self.scrollVelocityEpsilon
    if settled {
      scrollAnimations.removeValue(forKey: nodeID)
      physics.offset = clamped
      physics.velocity = .zero
    } else {
      scrollAnimations[nodeID] = ScrollSpringTarget(target: clamped, spring: physics.bounceSpring)
    }
    scrollStates[nodeID] = physics
    backend.invalidateDamage()
  }

  internal func stepAnimatedScroll(
    nodeID: NodeID,
    physics: inout ScrollPhysics,
    dt: Double
  ) -> Bool? {
    guard let anim = scrollAnimations[nodeID] else {
      return nil
    }
    let bounds = physics.maxOffset
    let target = SIMD2(
      min(max(anim.target.x, 0.0), bounds.x),
      min(max(anim.target.y, 0.0), bounds.y)
    )
    let safeOffset = SIMD2(
      physics.offset.x.isFinite ? physics.offset.x : 0.0,
      physics.offset.y.isFinite ? physics.offset.y : 0.0
    )
    let safeVel = SIMD2(
      physics.velocity.x.isFinite ? physics.velocity.x : 0.0,
      physics.velocity.y.isFinite ? physics.velocity.y : 0.0
    )
    guard dt.isFinite && dt > 0.0 else {
      return true
    }
    let sx = anim.spring.sample(
      from: safeOffset.x,
      to: target.x,
      initialVelocity: safeVel.x,
      elapsed: dt
    )
    let sy = anim.spring.sample(
      from: safeOffset.y,
      to: target.y,
      initialVelocity: safeVel.y,
      elapsed: dt
    )
    let settledX =
      abs(sx.value - target.x) <= Self.scrollPositionEpsilon
      && abs(sx.velocity) <= Self.scrollVelocityEpsilon
    let settledY =
      abs(sy.value - target.y) <= Self.scrollPositionEpsilon
      && abs(sy.velocity) <= Self.scrollVelocityEpsilon
    physics.offset = SIMD2(settledX ? target.x : sx.value, settledY ? target.y : sy.value)
    physics.velocity = SIMD2(settledX ? 0.0 : sx.velocity, settledY ? 0.0 : sy.velocity)
    if settledX && settledY {
      scrollAnimations.removeValue(forKey: nodeID)
      return false
    }
    return true
  }

  internal func resolveSubtreeRect(
    payload: PresentedNodePayload,
    presented: PresentedNode,
    fromMotionScene: Bool,
    context: EmitContext,
    ownLiveOffset: SIMD2<Float>,
    scrollOrigins: [(id: NodeID, originY: Float)]
  ) -> (rect: LayoutRect, stickyDeltaY: Float) {
    let baseOffset =
      fromMotionScene
      ? context.inheritedOffset : (context.inheritedOffset + context.ancestorExitDelta)
    var rect = Self.resolvedPresentedRect(
      presented: presented,
      inheritedOffset: baseOffset,
      liveOffset: ownLiveOffset
    )
    let stickyDeltaY = resolveStickyDeltaY(for: payload, rect: rect, scrollOrigins: scrollOrigins)
    rect.y += stickyDeltaY
    return (rect, stickyDeltaY)
  }

  private static func resolvedPresentedRect(
    presented: PresentedNode,
    inheritedOffset: SIMD2<Float>,
    liveOffset: SIMD2<Float>
  ) -> LayoutRect {
    var rect = presented.rect
    let rawScale = Float(presented.scale)
    let nodeScale = rawScale.isFinite ? max(rawScale, 0.0) : 1.0
    if abs(nodeScale - 1.0) > 1e-4 {
      let cx = rect.x + rect.width * 0.5
      let cy = rect.y + rect.height * 0.5
      let sw = max(rect.width * nodeScale, 0.0)
      let sh = max(rect.height * nodeScale, 0.0)
      rect = LayoutRect(x: cx - sw * 0.5, y: cy - sh * 0.5, width: sw, height: sh)
    }
    rect.x += inheritedOffset.x + liveOffset.x
    rect.y += inheritedOffset.y + liveOffset.y
    return rect
  }

  internal func resolveStickyDeltaY(
    for payload: PresentedNodePayload,
    rect: LayoutRect,
    scrollOrigins: [(id: NodeID, originY: Float)]
  ) -> Float {
    guard let pin = payload.visual.stickyPin,
      pin.pinTop.isFinite && pin.minContentY.isFinite && pin.maxContentY.isFinite,
      let scrollState = scrollStates[pin.scrollContainerID],
      rect.y.isFinite && rect.height.isFinite
    else {
      return 0.0
    }
    let scrollOffsetY = Float(scrollState.offset.y)
    guard scrollOffsetY.isFinite else {
      return 0.0
    }
    let containerOriginY = resolveScrollOriginY(
      for: pin.scrollContainerID,
      scrollOrigins: scrollOrigins
    )
    let safeHeight = max(rect.height, 0.0)
    let maxPinY = max(pin.minContentY, pin.maxContentY - safeHeight)
    let desiredContentY = scrollOffsetY + pin.pinTop
    let targetContentY = min(max(desiredContentY, pin.minContentY), maxPinY)
    let targetScreenY = containerOriginY + targetContentY - scrollOffsetY
    let deltaY = targetScreenY - rect.y
    return deltaY.isFinite ? deltaY : 0.0
  }

  internal func orderedChildIDs(
    for payload: PresentedNodePayload,
    exitingChildren: [NodeID]?
  ) -> [NodeID]? {
    let exitingCount = exitingChildren?.count ?? 0
    let totalCount = payload.childIDs.count + exitingCount
    guard totalCount > 1 else {
      return nil
    }
    var hasNonZeroZ = false
    for childID in payload.childIDs {
      if resolvedZIndex(for: childID) != 0.0 {
        hasNonZeroZ = true
        break
      }
    }
    if !hasNonZeroZ, let exitingChildren {
      for childID in exitingChildren where resolvedZIndex(for: childID) != 0.0 {
        hasNonZeroZ = true
        break
      }
    }
    guard hasNonZeroZ else {
      return nil
    }
    var entries: [(order: Int, zIndex: Float, id: NodeID)] = []
    entries.reserveCapacity(totalCount)
    var index = 0
    for childID in payload.childIDs {
      entries.append((order: index, zIndex: resolvedZIndex(for: childID), id: childID))
      index += 1
    }
    if let exitingChildren {
      for childID in exitingChildren {
        entries.append((order: index, zIndex: resolvedZIndex(for: childID), id: childID))
        index += 1
      }
    }
    entries.sort { lhs, rhs in
      if lhs.zIndex != rhs.zIndex {
        return lhs.zIndex < rhs.zIndex
      }
      return lhs.order < rhs.order
    }
    return entries.map(\.id)
  }

  private func resolvedZIndex(for nodeID: NodeID) -> Float {
    guard let z = payloadsByID[nodeID]?.visual.zIndex, z.isFinite else {
      return 0.0
    }
    return z == 0.0 ? 0.0 : z
  }

  private func resolveScrollOriginY(
    for containerID: NodeID,
    scrollOrigins: [(id: NodeID, originY: Float)]
  ) -> Float {
    for entry in scrollOrigins.reversed() where entry.id == containerID {
      return entry.originY.isFinite ? entry.originY : 0.0
    }
    if let presentedY = lastPresentedByID[containerID]?.rect.y, presentedY.isFinite {
      return presentedY
    }
    if let layoutY = payloadsByID[containerID]?.layoutRect.y, layoutY.isFinite {
      return layoutY
    }
    return 0.0
  }

  private static func finiteFloat(_ value: Double) -> Float {
    let narrowed = Float(value)
    return narrowed.isFinite ? narrowed : 0.0
  }

  private static func finiteNonNegativeFloat(_ value: Double) -> Float {
    let narrowed = Float(value)
    return narrowed.isFinite ? max(narrowed, 0.0) : 0.0
  }

  private static func clampScrollTarget(
    _ offset: SIMD2<Float>,
    bounds: SIMD2<Double>
  ) -> SIMD2<Double> {
    let rawX = offset.x.isFinite ? Double(offset.x) : 0.0
    let rawY = offset.y.isFinite ? Double(offset.y) : 0.0
    return SIMD2(
      min(max(rawX, 0.0), bounds.x),
      min(max(rawY, 0.0), bounds.y)
    )
  }
}

extension RenderPipeline {
  internal func stepScrollPhysics(dt: Double) -> Int {
    var activeCount = 0
    for nodeID in scrollStates.keys {
      guard var physics = scrollStates[nodeID] else {
        continue
      }
      if let active = stepAnimatedScroll(nodeID: nodeID, physics: &physics, dt: dt) {
        scrollStates[nodeID] = physics
        if active {
          activeCount += 1
        }
        continue
      }
      let stepped = physics.step(dt: dt)
      scrollStates[nodeID] = physics
      if stepped || physics.isAnimating {
        activeCount += 1
      }
    }
    return activeCount
  }
}

extension AppSession {
  /// Returns live `ScrollGeometry` for `nodeID` sampled on `@RenderActor`.
  public func scrollGeometry(for nodeID: NodeID) async -> ScrollGeometry? {
    await pipeline.scrollGeometry(for: nodeID)
  }

  /// Programmatically updates `nodeID`'s scroll offset on `@RenderActor`.
  public func setScrollOffset(
    for nodeID: NodeID,
    offset: SIMD2<Float>,
    animated: Bool = false
  ) async {
    await pipeline.setScrollOffset(for: nodeID, offset: offset, animated: animated)
  }

  /// Snaps `nodeID`'s scroll offset toward `targetOffset` on `@RenderActor`.
  public func applyScrollSnap(for nodeID: NodeID, targetOffset: SIMD2<Float>) async {
    await pipeline.applyScrollSnap(for: nodeID, targetOffset: targetOffset)
  }

  /// Returns live `ScrollGeometry` snapshots for all mounted scroll containers on `@RenderActor`.
  public func allScrollGeometries() async -> [NodeID: ScrollGeometry] {
    await pipeline.allScrollGeometries()
  }

  internal func makeScrollSpec(for node: NodeDescriptor, rect: LayoutRect) -> ScrollSpec? {
    guard node.scrollEnabled else {
      return nil
    }
    var maxRight = Double(Self.finiteNonNegative(rect.width))
    var maxBottom = Double(Self.finiteNonNegative(rect.height))
    let padRight = Double(
      Self.finiteNonNegative(node.style.padding.right)
        + Self.finiteNonNegative(node.style.border.right)
    )
    let padBottom = Double(
      Self.finiteNonNegative(node.style.padding.bottom)
        + Self.finiteNonNegative(node.style.border.bottom)
    )
    for child in node.children where child.style.display != .none {
      guard let childLayoutID = layoutNodeID(for: child.id) else {
        continue
      }
      let childRect = layoutStore.absoluteLayout(of: childLayoutID)
      let relRight =
        Double(childRect.x + childRect.width - rect.x)
        + Double(Self.finiteNonNegative(child.style.margin.right)) + padRight
      let relBottom =
        Double(childRect.y + childRect.height - rect.y)
        + Double(Self.finiteNonNegative(child.style.margin.bottom)) + padBottom
      if relRight.isFinite {
        maxRight = max(maxRight, relRight)
      }
      if relBottom.isFinite {
        maxBottom = max(maxBottom, relBottom)
      }
    }
    return ScrollSpec(
      contentSize: SIMD2(max(maxRight, 0.0), max(maxBottom, 0.0)),
      viewportSize: SIMD2(
        Double(Self.finiteNonNegative(rect.width)),
        Double(Self.finiteNonNegative(rect.height))
      ),
      axisLock: node.scrollAxisLock
    )
  }
}
