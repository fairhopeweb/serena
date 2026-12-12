import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender

extension ScrollCoordinator {
  private nonisolated static let scrollBarTrackMargin: Double = 3.0
  private nonisolated static let scrollBarTrackPad: Double = 4.0
  private nonisolated static let scrollBarThumbThickness: Double = 6.5
  private nonisolated static let scrollBarMinBaseThumb: Double = 28.0
  private nonisolated static let scrollBarMinScrunchedThumb: Double = 12.0
  private nonisolated static let scrollBarScrunchViewportRatio: Double = 0.18
  private nonisolated static let scrollBarScrunchMinReference: Double = 40.0
  private nonisolated static let scrollBarScrollableThreshold: Double = 0.5

  internal func markScrollBarActive(
    _ entry: inout ScrollContainerEntry,
    at timestamp: Double?,
    fallback: Double
  ) -> Bool {
    guard entry.showsIndicators else { return false }
    let bounds = entry.physics.maxOffset
    let scrollableX =
      entry.physics.axisLock != .vertical && bounds.x > Self.scrollBarScrollableThreshold
    let scrollableY =
      entry.physics.axisLock != .horizontal && bounds.y > Self.scrollBarScrollableThreshold
    guard scrollableX || scrollableY else { return false }
    _ = entry.bar.send(.activity(timestamp: timestamp, fallbackTimestamp: fallback))
    return true
  }

  internal func notifyScrollBarSettled(
    _ entry: inout ScrollContainerEntry,
    at timestamp: Double
  ) -> Bool {
    guard !entry.bar.state.isHidden else { return false }
    let stillActive = isContainerActive(entry)
    guard !stillActive else { return false }
    let effects = entry.bar.send(.settled(timestamp: timestamp, isScrollActive: false))
    return !effects.isEmpty || entry.bar.state.needsAnimationTick
  }

  internal func markVirtualScrollSynced(nodeID: NodeID, offset: Double) {
    guard offset.isFinite, var entry = containers[nodeID] else { return }
    entry.lastSyncedVirtualOffset = max(offset, 0.0)
    containers[nodeID] = entry
  }

  internal func virtualScrollSyncSnapshot(
    for nodeIDs: [NodeID]? = nil
  ) -> [VirtualScrollSyncEntry] {
    let targetIDs = nodeIDs ?? Array(containers.keys)
    var result: [VirtualScrollSyncEntry] = []
    result.reserveCapacity(targetIDs.count)
    for nodeID in targetIDs {
      guard let entry = containers[nodeID] else { continue }
      let st = entry.interaction.state
      let gestureNeedsTick = st.needsGestureFrameTick(
        isPhysicsDragging: entry.physics.isCurrentlyDragging
      )
      let isActive =
        entry.physics.isAnimating || entry.physics.isCurrentlyDragging || gestureNeedsTick
        || st.isOSMomentumActive || st.springTarget != nil
      result.append(
        VirtualScrollSyncEntry(
          nodeID: nodeID,
          offsetY: entry.physics.offset.y,
          maxY: entry.physics.maxOffset.y,
          isActive: isActive
        )
      )
    }
    return result
  }

  internal func hasPendingVirtualScrollSync(
    thresholds: [NodeID: Double],
    payloadsByID: PayloadTable
  ) -> Bool {
    guard !containers.isEmpty else { return false }
    for (nodeID, entry) in containers {
      let clampedMax =
        entry.physics.maxOffset.y.isFinite ? max(entry.physics.maxOffset.y, 0.0) : 0.0
      let rawY = entry.physics.offset.y.isFinite ? entry.physics.offset.y : 0.0
      let targetY = min(max(rawY, 0.0), clampedMax)
      let delta = abs(targetY - entry.lastSyncedVirtualOffset)
      let threshold = virtualScrollSyncThreshold(
        for: nodeID, explicitThresholds: thresholds, payloadsByID: payloadsByID
      )
      let st = entry.interaction.state
      let gestureNeedsTick = st.needsGestureFrameTick(
        isPhysicsDragging: entry.physics.isCurrentlyDragging
      )
      let isActive =
        entry.physics.isAnimating || entry.physics.isCurrentlyDragging || gestureNeedsTick
        || st.isOSMomentumActive || st.springTarget != nil
      if delta >= threshold || (!isActive && delta > 0.25) {
        return true
      }
    }
    return false
  }

  private func virtualScrollSyncThreshold(
    for nodeID: NodeID,
    explicitThresholds: [NodeID: Double],
    payloadsByID: PayloadTable
  ) -> Double {
    if let explicit = explicitThresholds[nodeID], explicit.isFinite, explicit > 0.0 {
      return max(explicit, 16.0)
    }
    if let firstChildID = payloadsByID[nodeID]?.childIDs.first,
      let rowHeight = payloadsByID[firstChildID]?.layoutRect.height,
      rowHeight.isFinite, rowHeight > 0.0
    {
      return max(Double(rowHeight), 16.0)
    }
    return 16.0
  }

  internal func resolveStickyDeltaY(
    for payload: PresentedNodePayload,
    rect: LayoutRect,
    scrollOrigins: [(id: NodeID, originY: Float)],
    sceneTree: RetainedSceneTree
  ) -> Float {
    guard let pin = payload.visual.stickyPin,
      pin.pinTop.isFinite && pin.minContentY.isFinite && pin.maxContentY.isFinite,
      let entry = containers[pin.scrollContainerID],
      rect.y.isFinite && rect.height.isFinite
    else {
      return 0.0
    }
    let scrollOffsetY = Float(entry.physics.offset.y)
    guard scrollOffsetY.isFinite else { return 0.0 }
    let containerOriginY = resolveScrollOriginY(
      for: pin.scrollContainerID, scrollOrigins: scrollOrigins, sceneTree: sceneTree
    )
    let safeHeight = max(rect.height, 0.0)
    let maxPinY = max(pin.minContentY, pin.maxContentY - safeHeight)
    let desiredContentY = scrollOffsetY + pin.pinTop
    let targetContentY = min(max(desiredContentY, pin.minContentY), maxPinY)
    let targetScreenY = containerOriginY + targetContentY - scrollOffsetY
    let deltaY = targetScreenY - rect.y
    return deltaY.isFinite ? deltaY : 0.0
  }

  private func resolveScrollOriginY(
    for containerID: NodeID,
    scrollOrigins: [(id: NodeID, originY: Float)],
    sceneTree: RetainedSceneTree
  ) -> Float {
    for entry in scrollOrigins.reversed() where entry.id == containerID {
      return entry.originY.isFinite ? entry.originY : 0.0
    }
    if let presentedY = sceneTree.lastPresentedByID[containerID]?.rect.y, presentedY.isFinite {
      return presentedY
    }
    if let layoutY = sceneTree.payloadsByID[containerID]?.layoutRect.y, layoutY.isFinite {
      return layoutY
    }
    return 0.0
  }

  internal func emitOverlayScrollBarsIfNeeded(
    nodeID: NodeID,
    payload: PresentedNodePayload,
    rect: LayoutRect,
    clipState: NodeClipState,
    opacity: Float,
    scale: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    guard payload.scrollSpec?.scrollShowsIndicators == true,
      let entry = containers[nodeID]
    else {
      return
    }
    let barOpacity = entry.bar.state.opacity
    guard barOpacity > 0.001 else { return }
    let combinedOpacity = min(max(barOpacity * opacity, 0.0), 1.0)
    guard combinedOpacity > 0.001 else { return }
    if let vThumb = Self.computeScrollBarThumb(
      containerRect: rect, contentSize: entry.physics.contentSize,
      offset: entry.physics.offset, axis: .vertical, axisLock: entry.physics.axisLock
    ) {
      Self.emitThumb(
        vThumb, clipPx: clipState.contentClipPx, opacity: combinedOpacity,
        scale: scale, into: &instances
      )
    }
    if let hThumb = Self.computeScrollBarThumb(
      containerRect: rect, contentSize: entry.physics.contentSize,
      offset: entry.physics.offset, axis: .horizontal, axisLock: entry.physics.axisLock
    ) {
      Self.emitThumb(
        hThumb, clipPx: clipState.contentClipPx, opacity: combinedOpacity,
        scale: scale, into: &instances
      )
    }
  }

  private static func emitThumb(
    _ thumbRect: LayoutRect,
    clipPx: SIMD4<Float>,
    opacity: Float,
    scale: Float,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    let rectPx = SIMD4<Float>(
      thumbRect.x * scale, thumbRect.y * scale, thumbRect.width * scale, thumbRect.height * scale
    )
    guard rectPx.z > 0.0 && rectPx.w > 0.0 else { return }
    let radiusPx = (min(thumbRect.width, thumbRect.height) * 0.5) * scale
    let fill = Color.srgb(red: 0.55, green: 0.57, blue: 0.62, alpha: 0.52 * opacity)
    let border = Color.srgb(red: 0.12, green: 0.13, blue: 0.16, alpha: 0.18 * opacity)
    var inst = GPUInstance.roundedRect(
      rect: rectPx, radius: radiusPx, fill: fill, border: border,
      borderWidth: max(0.5 * scale, 0.5), clip: clipPx
    )
    inst.params.z = 0.5
    inst.params.w = opacity
    instances.append(inst)
  }

  internal nonisolated static func computeScrollBarThumb(
    containerRect rect: LayoutRect,
    contentSize: SIMD2<Double>,
    offset: SIMD2<Double>,
    axis: ScrollBarAxis,
    axisLock: ScrollAxisLock = .none
  ) -> LayoutRect? {
    guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
      rect.width > 0.0 && rect.height > 0.0
    else {
      return nil
    }
    let hasVertical =
      axisLock != .horizontal && contentSize.y.isFinite
      && contentSize.y > Double(rect.height) + Self.scrollBarScrollableThreshold
    let hasHorizontal =
      axisLock != .vertical && contentSize.x.isFinite
      && contentSize.x > Double(rect.width) + Self.scrollBarScrollableThreshold
    let cornerClearance =
      (hasVertical && hasHorizontal)
      ? (Self.scrollBarTrackMargin + Self.scrollBarThumbThickness) : 0.0
    switch axis {
    case .vertical:
      guard hasVertical else { return nil }
      let span = computeThumbSpan(
        origin: Double(rect.y), viewportExtent: Double(rect.height),
        contentExtent: contentSize.y, offset: offset.y, trailingClearance: cornerClearance
      )
      let thickness = min(Self.scrollBarThumbThickness, max(Double(rect.width) - 2.0, 1.0))
      let thumbX = max(
        Double(rect.x), Double(rect.x + rect.width) - Self.scrollBarTrackMargin - thickness
      )
      return LayoutRect(
        x: Float(thumbX), y: Float(span.position),
        width: Float(thickness), height: Float(span.length)
      )
    case .horizontal:
      guard hasHorizontal else { return nil }
      let span = computeThumbSpan(
        origin: Double(rect.x), viewportExtent: Double(rect.width),
        contentExtent: contentSize.x, offset: offset.x, trailingClearance: cornerClearance
      )
      let thickness = min(Self.scrollBarThumbThickness, max(Double(rect.height) - 2.0, 1.0))
      let thumbY = max(
        Double(rect.y), Double(rect.y + rect.height) - Self.scrollBarTrackMargin - thickness
      )
      return LayoutRect(
        x: Float(span.position), y: Float(thumbY),
        width: Float(span.length), height: Float(thickness)
      )
    }
  }

  private nonisolated static func computeThumbSpan(
    origin: Double,
    viewportExtent: Double,
    contentExtent: Double,
    offset: Double,
    trailingClearance: Double = 0.0
  ) -> (position: Double, length: Double) {
    let pad = Self.scrollBarTrackPad
    let trackLength = max(viewportExtent - pad * 2.0 - trailingClearance, 1.0)
    let maxScroll = max(contentExtent - viewportExtent, 1e-6)
    let baseThumb = min(
      max((viewportExtent / contentExtent) * trackLength, Self.scrollBarMinBaseThumb),
      trackLength
    )
    let safeOffset = offset.isFinite ? offset : 0.0
    let overshoot: Double
    if safeOffset < 0.0 {
      overshoot = -safeOffset
    } else if safeOffset > maxScroll {
      overshoot = safeOffset - maxScroll
    } else {
      overshoot = 0.0
    }
    let scrunchDenom = max(
      viewportExtent * Self.scrollBarScrunchViewportRatio,
      Self.scrollBarScrunchMinReference
    )
    let shrinkScale = 1.0 / (1.0 + overshoot / scrunchDenom)
    let minScrunched = min(Self.scrollBarMinScrunchedThumb, baseThumb)
    let thumbLength = max(minScrunched, baseThumb * shrinkScale)
    let thumbPos: Double
    if safeOffset <= 0.0 {
      thumbPos = origin + pad
    } else if safeOffset >= maxScroll {
      thumbPos = origin + pad + (trackLength - thumbLength)
    } else {
      let progress = safeOffset / maxScroll
      thumbPos = origin + pad + progress * (trackLength - thumbLength)
    }
    return (position: thumbPos, length: thumbLength)
  }
}
