public import SerenaCore
public import SerenaLayout
public import SerenaMotion
import SerenaRender

/// Axis for an overlay scrollbar thumb computed by `RenderPipeline.computeScrollBarThumb`.
@frozen
public enum ScrollBarAxis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case vertical = 0
  case horizontal = 1
}

/// Lifecycle phase of a 120 Hz GPU overlay scrollbar indicator.
@frozen
public enum ScrollBarOverlayPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case hidden = 0
  case fadingIn = 1
  case visible = 2
  case holding = 3
  case fadingOut = 4
}

/// Per-container overlay scrollbar fade state retained on `@RenderActor`.
@frozen
public struct ScrollBarOverlayState: BitwiseCopyable, Sendable, Equatable {
  public static let fadeInDuration: Double = 0.08
  public static let holdDuration: Double = 0.75
  public static let fadeOutDuration: Double = 0.30

  public var opacity: Float = 0.0
  public var lastActiveTimestamp: Double = 0.0
  public var phase: ScrollBarOverlayPhase = .hidden

  internal var phaseStartTimestamp: Double = 0.0
  internal var transitionStartOpacity: Float = 0.0
  internal var needsPhaseStartSync: Bool = false

  @inlinable
  public init(
    opacity: Float = 0.0,
    lastActiveTimestamp: Double = 0.0,
    phase: ScrollBarOverlayPhase = .hidden
  ) {
    self.opacity = opacity
    self.lastActiveTimestamp = lastActiveTimestamp
    self.phase = phase
  }
}

extension RenderPipeline {
  private nonisolated static let scrollBarTrackMargin: Double = 3.0
  private nonisolated static let scrollBarTrackPad: Double = 4.0
  private nonisolated static let scrollBarThumbThickness: Double = 6.5
  private nonisolated static let scrollBarMinBaseThumb: Double = 28.0
  private nonisolated static let scrollBarMinScrunchedThumb: Double = 12.0
  private nonisolated static let scrollBarScrunchViewportRatio: Double = 0.18
  private nonisolated static let scrollBarScrunchMinReference: Double = 40.0
  private nonisolated static let scrollBarScrollableThreshold: Double = 0.5

  /// Returns live overlay scrollbar state for `nodeID`, or `nil` when hidden.
  public func scrollBarOverlayState(for nodeID: NodeID) -> ScrollBarOverlayState? {
    scrollBars[nodeID]
  }

  /// Computes the logical-point thumb rectangle for a vertical or horizontal overlay scrollbar,
  /// applying rubber-band scrunch compression when `offset` overshoots `[0, maxScroll]`.
  public nonisolated static func computeScrollBarThumb(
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
        origin: Double(rect.y),
        viewportExtent: Double(rect.height),
        contentExtent: contentSize.y,
        offset: offset.y,
        trailingClearance: cornerClearance
      )
      let thickness = min(Self.scrollBarThumbThickness, max(Double(rect.width) - 2.0, 1.0))
      let thumbX = max(
        Double(rect.x),
        Double(rect.x + rect.width) - Self.scrollBarTrackMargin - thickness
      )
      return LayoutRect(
        x: Float(thumbX),
        y: Float(span.position),
        width: Float(thickness),
        height: Float(span.length)
      )

    case .horizontal:
      guard hasHorizontal else { return nil }
      let span = computeThumbSpan(
        origin: Double(rect.x),
        viewportExtent: Double(rect.width),
        contentExtent: contentSize.x,
        offset: offset.x,
        trailingClearance: cornerClearance
      )
      let thickness = min(Self.scrollBarThumbThickness, max(Double(rect.height) - 2.0, 1.0))
      let thumbY = max(
        Double(rect.y),
        Double(rect.y + rect.height) - Self.scrollBarTrackMargin - thickness
      )
      return LayoutRect(
        x: Float(span.position),
        y: Float(thumbY),
        width: Float(span.length),
        height: Float(thickness)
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

extension RenderPipeline {
  internal var hasActiveScrollBars: Bool {
    for bar in scrollBars.values {
      switch bar.phase {
      case .fadingIn, .holding, .fadingOut:
        return true
      case .hidden, .visible:
        continue
      }
    }
    return false
  }

  @discardableResult
  internal func markScrollBarActive(
    nodeID: NodeID,
    physics: ScrollPhysics,
    at timestamp: Double?
  ) -> Bool {
    guard payloadsByID[nodeID]?.scrollSpec?.scrollShowsIndicators == true else {
      return false
    }
    let bounds = physics.maxOffset
    let scrollableX = physics.axisLock != .vertical && bounds.x > Self.scrollBarScrollableThreshold
    let scrollableY =
      physics.axisLock != .horizontal && bounds.y > Self.scrollBarScrollableThreshold
    guard scrollableX || scrollableY else {
      return false
    }
    let resolvedTime = timestamp ?? (lastTimestamp ?? 0.0)
    var bar = scrollBars[nodeID] ?? ScrollBarOverlayState()
    bar.lastActiveTimestamp = resolvedTime
    switch bar.phase {
    case .hidden:
      bar.phase = .fadingIn
      bar.phaseStartTimestamp = resolvedTime
      bar.transitionStartOpacity = 0.0
      bar.opacity = 0.0
      bar.needsPhaseStartSync = (timestamp == nil)
    case .fadingOut:
      bar.phase = .fadingIn
      bar.phaseStartTimestamp = resolvedTime
      bar.transitionStartOpacity = bar.opacity
      bar.needsPhaseStartSync = (timestamp == nil)
    case .holding:
      bar.phase = .visible
      bar.opacity = 1.0
      bar.phaseStartTimestamp = resolvedTime
      bar.needsPhaseStartSync = (timestamp == nil)
    case .fadingIn, .visible:
      if let timestamp, bar.needsPhaseStartSync {
        bar.phaseStartTimestamp = timestamp
        bar.needsPhaseStartSync = false
      }
    }
    scrollBars[nodeID] = bar
    return true
  }

  @discardableResult
  internal func notifyScrollBarSettledIfNeeded(
    nodeID: NodeID,
    physics: ScrollPhysics,
    gesture: ScrollGestureState,
    at timestamp: Double
  ) -> Bool {
    guard var bar = scrollBars[nodeID] else {
      return false
    }
    let stillActive =
      scrollAnimations[nodeID] != nil
      || physics.isCurrentlyDragging
      || physics.isAnimating
      || gesture.isOSMomentumActive
      || (gesture.isActive && gesture.hasNativePhases)
    guard !stillActive else {
      return false
    }
    if bar.phase == .visible {
      bar.phase = .holding
      bar.phaseStartTimestamp = timestamp
      bar.needsPhaseStartSync = false
      scrollBars[nodeID] = bar
      return true
    }
    return bar.phase == .fadingIn || bar.phase == .holding || bar.phase == .fadingOut
  }

  internal func stepScrollBars(dt: Double, now: Double) -> Int {
    _ = dt
    guard !scrollBars.isEmpty else {
      return 0
    }
    var activeCount = 0
    var toRemove: [NodeID] = []
    for nodeID in Array(scrollBars.keys) {
      guard payloadsByID[nodeID]?.scrollSpec?.scrollShowsIndicators == true,
        let physics = scrollStates[nodeID],
        var bar = scrollBars[nodeID]
      else {
        toRemove.append(nodeID)
        continue
      }
      if bar.needsPhaseStartSync {
        bar.phaseStartTimestamp = now
        bar.lastActiveTimestamp = now
        bar.needsPhaseStartSync = false
      }
      let isScrollActive = isScrollContainerActive(nodeID: nodeID, physics: physics)
      let needsTick = advanceScrollBar(&bar, isScrollActive: isScrollActive, now: now)
      if bar.phase == .hidden {
        toRemove.append(nodeID)
      } else {
        scrollBars[nodeID] = bar
        if needsTick {
          activeCount += 1
        }
      }
    }
    for nodeID in toRemove {
      scrollBars.removeValue(forKey: nodeID)
    }
    return activeCount
  }

  internal func emitOverlayScrollBarsIfNeeded(
    nodeID: NodeID,
    payload: PresentedNodePayload,
    rect: LayoutRect,
    clipState: NodeClipState,
    opacity: Float
  ) {
    guard payload.scrollSpec?.scrollShowsIndicators == true,
      let physics = scrollStates[nodeID],
      let bar = scrollBars[nodeID],
      bar.opacity > 0.001
    else {
      return
    }
    let combinedOpacity = min(max(bar.opacity * opacity, 0.0), 1.0)
    guard combinedOpacity > 0.001 else {
      return
    }
    if let vThumb = Self.computeScrollBarThumb(
      containerRect: rect,
      contentSize: physics.contentSize,
      offset: physics.offset,
      axis: .vertical,
      axisLock: physics.axisLock
    ) {
      emitScrollBarThumbInstance(vThumb, clipPx: clipState.contentClipPx, opacity: combinedOpacity)
    }
    if let hThumb = Self.computeScrollBarThumb(
      containerRect: rect,
      contentSize: physics.contentSize,
      offset: physics.offset,
      axis: .horizontal,
      axisLock: physics.axisLock
    ) {
      emitScrollBarThumbInstance(hThumb, clipPx: clipState.contentClipPx, opacity: combinedOpacity)
    }
  }

  private func emitScrollBarThumbInstance(
    _ thumbRect: LayoutRect,
    clipPx: SIMD4<Float>,
    opacity: Float
  ) {
    let rectPx = SIMD4<Float>(
      thumbRect.x * scale,
      thumbRect.y * scale,
      thumbRect.width * scale,
      thumbRect.height * scale
    )
    guard rectPx.z > 0.0 && rectPx.w > 0.0 else {
      return
    }
    let radiusPx = (min(thumbRect.width, thumbRect.height) * 0.5) * scale
    let fill = Color.srgb(red: 0.55, green: 0.57, blue: 0.62, alpha: 0.52 * opacity)
    let border = Color.srgb(red: 0.12, green: 0.13, blue: 0.16, alpha: 0.18 * opacity)
    var inst = GPUInstance.roundedRect(
      rect: rectPx,
      radius: radiusPx,
      fill: fill,
      border: border,
      borderWidth: max(0.5 * scale, 0.5),
      clip: clipPx
    )
    inst.params.z = 0.5
    inst.params.w = opacity
    instanceBuffer.append(inst)
  }

  private func isScrollContainerActive(nodeID: NodeID, physics: ScrollPhysics) -> Bool {
    if scrollAnimations[nodeID] != nil || physics.isCurrentlyDragging || physics.isAnimating {
      return true
    }
    if let gesture = scrollGestures[nodeID],
      gesture.isOSMomentumActive || (gesture.isActive && gesture.hasNativePhases)
    {
      return true
    }
    return false
  }

  private func advanceScrollBar(
    _ bar: inout ScrollBarOverlayState,
    isScrollActive: Bool,
    now: Double
  ) -> Bool {
    if bar.phase == .fadingIn {
      let duration =
        ScrollBarOverlayState.fadeInDuration * Double(max(1.0 - bar.transitionStartOpacity, 0.0))
      let elapsed = max(0.0, now - bar.phaseStartTimestamp)
      if duration <= 1e-6 || elapsed >= duration {
        let finishTime = bar.phaseStartTimestamp + duration
        bar.opacity = 1.0
        if isScrollActive {
          bar.phase = .visible
          bar.phaseStartTimestamp = finishTime
          return false
        }
        bar.phase = .holding
        bar.phaseStartTimestamp = finishTime
      } else {
        let t = min(max(elapsed / duration, 0.0), 1.0)
        bar.opacity = bar.transitionStartOpacity + (1.0 - bar.transitionStartOpacity) * Float(t)
        return true
      }
    }
    if bar.phase == .visible {
      bar.opacity = 1.0
      if isScrollActive {
        return false
      }
      bar.phase = .holding
      bar.phaseStartTimestamp = now
      return true
    }
    if bar.phase == .holding {
      if isScrollActive {
        bar.phase = .visible
        bar.opacity = 1.0
        bar.phaseStartTimestamp = now
        return false
      }
      let elapsed = max(0.0, now - bar.phaseStartTimestamp)
      if elapsed >= ScrollBarOverlayState.holdDuration {
        bar.phase = .fadingOut
        bar.phaseStartTimestamp += ScrollBarOverlayState.holdDuration
        bar.transitionStartOpacity = bar.opacity
      } else {
        bar.opacity = 1.0
        return true
      }
    }
    if bar.phase == .fadingOut {
      if isScrollActive {
        bar.phase = .fadingIn
        bar.phaseStartTimestamp = now
        bar.transitionStartOpacity = bar.opacity
        return true
      }
      let elapsed = max(0.0, now - bar.phaseStartTimestamp)
      if elapsed >= ScrollBarOverlayState.fadeOutDuration {
        bar.opacity = 0.0
        bar.phase = .hidden
        return false
      }
      let progress = min(max(elapsed / ScrollBarOverlayState.fadeOutDuration, 0.0), 1.0)
      let inv = 1.0 - progress
      bar.opacity = bar.transitionStartOpacity * Float(inv * inv * inv)
      return true
    }
    return false
  }
}
