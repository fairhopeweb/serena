/// Reason why `DamagePlanner` fell back to redrawing the whole frame.
package enum WholeFrameReason: Sendable, Equatable {
  case firstFrame
  case viewportChanged
  case clearColorChanged
  case globalsFlagsChanged
  case unsupportedClearColor
  case backdropBlurPresent
  case effectSlotPresent
  case externalTexturePresent
  case turnedLayerPresent
  case blurredLayerPresent
  case unbalancedLayers
  case invalidated
}

/// Outcome of partial-damage planning for one frame.
package enum KeptDraw: Sendable, Equatable {
  /// Kept framebuffer is current: only `rects` (`<= 4`) need redrawing; empty array skips redraw.
  case partial([PixelRect])
  /// Whole frame must be drawn into the retained framebuffer to keep it current.
  case whole(reason: WholeFrameReason)

  package var isWhole: Bool {
    if case .whole = self { return true }
    return false
  }

  package var isPartialDamage: Bool {
    if case .partial = self { return true }
    return false
  }

  package var isNoOpSkip: Bool {
    if case .partial(let rects) = self { return rects.isEmpty }
    return false
  }
}

/// Partial-damage dirty-rect planner (`maxRects = 4`) mirroring Rune's `damaged.rs` + `cull.rs`.
///
/// Diffs current vs previous frame `Span<GPUInstance>`, coalesces up to 4 dirty `PixelRect`s, and
/// falls back to `.whole(reason:)` on first frame, viewport changes, unsupported clears, or
/// blur/effect/turned layers.
package struct DamagePlanner: ~Copyable {
  package static let maxRects = 4
  package static let bleedPadding = 2
  package static let mergeProximity = 8
  package static let cullGapBridge = 16

  private var previousInstances: [GPUInstance]
  private var previousViewport: SIMD2<Float>
  private var previousClearColor: SIMD4<Float>
  private var previousGlobalsFlags: SIMD4<Float>
  private var previousHazard: WholeFrameReason?
  private var hasBaseline: Bool
  private var explicitlyInvalidated: Bool

  package init() {
    self.previousInstances = []
    self.previousViewport = .zero
    self.previousClearColor = .zero
    self.previousGlobalsFlags = .zero
    self.previousHazard = nil
    self.hasBaseline = false
    self.explicitlyInvalidated = false
  }

  /// Whether a scissored partial-damage clear supports `clearColor` (opaque or transparent black).
  package static func supportsPartialClear(_ clearColor: SIMD4<Float>) -> Bool {
    clearColor.w == 1.0 || clearColor == .zero
  }

  /// Marks the retained baseline stale so the next planned frame redraws whole.
  package mutating func invalidate() {
    hasBaseline = false
    explicitlyInvalidated = true
    previousHazard = nil
    previousInstances.removeAll(keepingCapacity: true)
  }

  /// Plans either `.partial([PixelRect])` (`<= 4` coalesced dirty rects) or `.whole(reason:)`.
  package mutating func plan(
    viewport: SIMD2<Float>,
    clearColor: SIMD4<Float> = .zero,
    globalsFlags: SIMD4<Float> = .zero,
    instances: Span<GPUInstance>
  ) -> KeptDraw {
    let width = clampedInt(viewport.x.rounded(.down), min: 0, max: 1_073_741_824)
    let height = clampedInt(viewport.y.rounded(.down), min: 0, max: 1_073_741_824)
    let currentInstanceHazard = scanInstanceHazards(instances)

    if let hazard = wholeFrameHazard(
      viewport: viewport,
      clearColor: clearColor,
      globalsFlags: globalsFlags,
      currentInstanceHazard: currentInstanceHazard
    ) {
      storeSnapshot(
        viewport: viewport, clearColor: clearColor, globalsFlags: globalsFlags,
        instances: instances, hazard: currentInstanceHazard
      )
      return .whole(reason: hazard)
    }

    if isIdenticalToBaseline(instances) {
      return .partial([])
    }

    if let prevHazard = previousHazard {
      storeSnapshot(
        viewport: viewport, clearColor: clearColor, globalsFlags: globalsFlags,
        instances: instances, hazard: nil
      )
      return .whole(reason: prevHazard)
    }

    let dirty = collectDirtyRects(
      previous: previousInstances,
      current: instances,
      width: width,
      height: height
    )
    let coalesced = Self.coalesce(rects: dirty, viewportWidth: width, viewportHeight: height)
    Self.copySpan(instances, into: &previousInstances)
    previousViewport = viewport
    previousClearColor = clearColor
    previousGlobalsFlags = globalsFlags
    previousHazard = nil
    hasBaseline = true
    explicitlyInvalidated = false
    return .partial(coalesced)
  }

  /// Coalesces arbitrary dirty `PixelRect`s into at most `maxRects` (4) clamped rectangles.
  package static func coalesce(
    rects: [PixelRect],
    viewportWidth: Int,
    viewportHeight: Int
  ) -> [PixelRect] {
    guard viewportWidth > 0 && viewportHeight > 0 else { return [] }
    var merged: [PixelRect] = []
    merged.reserveCapacity(min(rects.count, 32))
    var totalBounds = PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    for rawIdx in rects.indices {
      let raw = rects[rawIdx]
      guard !raw.isEmpty else { continue }
      var candidate = PixelRect(
        x0: max(raw.x0 - bleedPadding, 0),
        y0: max(raw.y0 - bleedPadding, 0),
        x1: min(raw.x1 + bleedPadding, viewportWidth),
        y1: min(raw.y1 + bleedPadding, viewportHeight)
      )
      guard !candidate.isEmpty else { continue }
      totalBounds = unionRect(totalBounds, candidate)
      var idx = 0
      while idx < merged.count {
        if areNear(merged[idx], candidate) {
          candidate = unionRect(candidate, merged.remove(at: idx))
          idx = 0
        } else {
          idx += 1
        }
      }
      merged.append(candidate)
      if merged.count > 32 {
        for remIdx in (rawIdx + 1)..<rects.count {
          let rem = rects[remIdx]
          guard !rem.isEmpty else { continue }
          let c = PixelRect(
            x0: max(rem.x0 - bleedPadding, 0),
            y0: max(rem.y0 - bleedPadding, 0),
            x1: min(rem.x1 + bleedPadding, viewportWidth),
            y1: min(rem.y1 + bleedPadding, viewportHeight)
          )
          totalBounds = unionRect(totalBounds, c)
        }
        return totalBounds.isEmpty ? [] : [totalBounds]
      }
    }
    while merged.count > maxRects {
      mergeClosestPair(in: &merged)
    }
    return merged
  }

  /// Culls `instances` against each dirty rect (1 px extra bleed, bridging gaps `<= 16`).
  package static func cullInstances(
    instances: Span<GPUInstance>,
    to rects: [PixelRect],
    viewport: SIMD2<Float>
  ) -> [[Range<Int>]] {
    let width = clampedInt(viewport.x.rounded(.down), min: 0, max: 1_073_741_824)
    let height = clampedInt(viewport.y.rounded(.down), min: 0, max: 1_073_741_824)
    guard !rects.isEmpty && instances.count > 0 else {
      return rects.map { _ in [] }
    }
    let units = buildUnits(from: instances, width: width, height: height)
    return rects.map { dirty in
      var runs: [Range<Int>] = []
      for (unitRange, bounds) in units {
        let touches =
          !bounds.isEmpty && (bounds.x0 - 1) < dirty.x1 && dirty.x0 < (bounds.x1 + 1)
          && (bounds.y0 - 1) < dirty.y1 && dirty.y0 < (bounds.y1 + 1)
        if !touches { continue }
        if let last = runs.last, unitRange.lowerBound - last.upperBound <= cullGapBridge {
          runs[runs.count - 1] = last.lowerBound..<unitRange.upperBound
        } else {
          runs.append(unitRange)
        }
      }
      return runs
    }
  }

  private func wholeFrameHazard(
    viewport: SIMD2<Float>,
    clearColor: SIMD4<Float>,
    globalsFlags: SIMD4<Float>,
    currentInstanceHazard: WholeFrameReason?
  ) -> WholeFrameReason? {
    if explicitlyInvalidated { return .invalidated }
    if !hasBaseline { return .firstFrame }
    if viewport != previousViewport { return .viewportChanged }
    if clearColor != previousClearColor { return .clearColorChanged }
    if globalsFlags != previousGlobalsFlags { return .globalsFlagsChanged }
    if !Self.supportsPartialClear(clearColor) { return .unsupportedClearColor }
    return currentInstanceHazard
  }

  private func scanInstanceHazards(_ instances: Span<GPUInstance>) -> WholeFrameReason? {
    var depth = 0
    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard let kind = PinnedSpanPlanner.decodeKind(inst) else { continue }
      switch kind {
      case .backdropBlur:
        return .backdropBlurPresent
      case .effect:
        return .effectSlotPresent
      case .image where inst.externalTextureID != nil:
        return .externalTexturePresent
      case .layer:
        depth += 1
        if inst.border.y.isFinite && inst.border.y != 0.0 {
          return .turnedLayerPresent
        }
        if LayerPlanner.decodeLayerScale(inst) != nil {
          return .turnedLayerPresent
        }
        if inst.params.x == 2.0 && depth == 1 {
          return .turnedLayerPresent
        }
        if inst.params.z.isFinite && inst.params.z > 0.05 {
          return .blurredLayerPresent
        }
      case .layerEnd:
        if depth == 0 { return .unbalancedLayers }
        depth -= 1
      default:
        break
      }
    }
    return depth == 0 ? nil : .unbalancedLayers
  }

  private func isIdenticalToBaseline(_ instances: Span<GPUInstance>) -> Bool {
    guard previousInstances.count == instances.count else { return false }
    for idx in 0..<instances.count where previousInstances[idx] != instances[idx] {
      return false
    }
    return true
  }

  private mutating func storeSnapshot(
    viewport: SIMD2<Float>,
    clearColor: SIMD4<Float>,
    globalsFlags: SIMD4<Float>,
    instances: Span<GPUInstance>,
    hazard: WholeFrameReason?
  ) {
    Self.copySpan(instances, into: &previousInstances)
    previousViewport = viewport
    previousClearColor = clearColor
    previousGlobalsFlags = globalsFlags
    previousHazard = hazard
    hasBaseline = true
    explicitlyInvalidated = false
  }
}

extension DamagePlanner {
  private static func copySpan(_ instances: Span<GPUInstance>, into target: inout [GPUInstance]) {
    target.removeAll(keepingCapacity: true)
    target.reserveCapacity(instances.count)
    for idx in 0..<instances.count {
      target.append(instances[idx])
    }
  }

  private func collectDirtyRects(
    previous: [GPUInstance],
    current: Span<GPUInstance>,
    width: Int,
    height: Int
  ) -> [PixelRect] {
    let total = max(previous.count, current.count)
    var dirty: [PixelRect] = []
    for idx in 0..<total {
      let same = idx < previous.count && idx < current.count && previous[idx] == current[idx]
      if same { continue }
      if idx < previous.count {
        let b = Self.patchedBounds(in: previous.span, at: idx, width: width, height: height)
        if !b.isEmpty { dirty.append(b) }
      }
      if idx < current.count {
        let b = Self.patchedBounds(in: current, at: idx, width: width, height: height)
        if !b.isEmpty { dirty.append(b) }
      }
    }
    return dirty
  }

  private static func buildUnits(
    from instances: Span<GPUInstance>,
    width: Int,
    height: Int
  ) -> [(Range<Int>, PixelRect)] {
    var units: [(Range<Int>, PixelRect)] = []
    units.reserveCapacity(instances.count)
    var idx = 0
    while idx < instances.count {
      let start = idx
      var bounds = instanceBounds(instances[idx], width: width, height: height)
      if PinnedSpanPlanner.decodeKind(instances[idx]) == .layer {
        var depth = 1
        while depth > 0 && idx + 1 < instances.count {
          idx += 1
          bounds = unionRect(bounds, instanceBounds(instances[idx], width: width, height: height))
          let kind = PinnedSpanPlanner.decodeKind(instances[idx])
          if kind == .layer { depth += 1 } else if kind == .layerEnd { depth -= 1 }
        }
      }
      idx += 1
      units.append((start..<idx, bounds))
    }
    return units
  }

  private static func patchedBounds(
    in instances: Span<GPUInstance>,
    at index: Int,
    width: Int,
    height: Int
  ) -> PixelRect {
    let inst = instances[index]
    var bounds = instanceBounds(inst, width: width, height: height)
    guard PinnedSpanPlanner.decodeKind(inst) == .layer else { return bounds }
    var depth = 1
    var cursor = index + 1
    while depth > 0 && cursor < instances.count {
      let child = instances[cursor]
      bounds = unionRect(bounds, instanceBounds(child, width: width, height: height))
      let k = PinnedSpanPlanner.decodeKind(child)
      if k == .layer { depth += 1 } else if k == .layerEnd { depth -= 1 }
      cursor += 1
    }
    if inst.clip != GPUInstance.noClip && !bounds.isEmpty {
      let clipRect = clipPixelRect(inst.clip, width: width, height: height)
      bounds = bounds.intersected(with: clipRect)
    }
    return bounds
  }

  private static func instanceBounds(_ inst: GPUInstance, width: Int, height: Int) -> PixelRect {
    guard let kind = PinnedSpanPlanner.decodeKind(inst) else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let world: SIMD4<Float>?
    switch kind {
    case .segment:
      let pad = min(max(inst.params.x, 0.5), 4096.0) + 1.5
      world = SIMD4(
        min(inst.radii.x, inst.radii.z) - pad, min(inst.radii.y, inst.radii.w) - pad,
        max(inst.radii.x, inst.radii.z) + pad, max(inst.radii.y, inst.radii.w) + pad
      )
    case .triangle:
      world = SIMD4(
        min(min(inst.radii.x, inst.radii.z), inst.uv.x) - 1.5,
        min(min(inst.radii.y, inst.radii.w), inst.uv.y) - 1.5,
        max(max(inst.radii.x, inst.radii.z), inst.uv.x) + 1.5,
        max(max(inst.radii.y, inst.radii.w), inst.uv.y) + 1.5
      )
    case .shadow:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let g = min(max(inst.params.z, 0.0), 512.0) * 3.0 + 1.0
      world = SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g)
    case .glyph:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let turn = inst.params.x.isFinite ? inst.params.x : 0.0
      if turn != 0.0 {
        world = rotatedRectBounds(rect: inst.rect, angle: turn, pad: 1.0)
      } else {
        let g: Float = inst.radii.w > 0.0 ? 1.0 : 0.0
        world = SIMD4(
          inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
          inst.rect.y + inst.rect.w + g)
      }
    case .image, .insetShadow, .backdropBlur, .layer, .effect:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      world = SIMD4(
        inst.rect.x - 1.0, inst.rect.y - 1.0,
        inst.rect.x + inst.rect.z + 1.0, inst.rect.y + inst.rect.w + 1.0)
    case .layerEnd:
      world = nil
    default:
      guard inst.rect.z > 0.0 && inst.rect.w > 0.0 else {
        return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
      }
      let soft = inst.params.z.isFinite ? min(max(inst.params.z, 0.0), 512.0) : 0.0
      let g = 1.0 + soft * 2.0
      world = SIMD4(
        inst.rect.x - g, inst.rect.y - g, inst.rect.x + inst.rect.z + g,
        inst.rect.y + inst.rect.w + g)
    }
    guard let w = world, w.x.isFinite && w.y.isFinite && w.z.isFinite && w.w.isFinite else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    let rect = PixelRect(
      x0: clampCoord(w.x.rounded(.down), maxVal: width),
      y0: clampCoord(w.y.rounded(.down), maxVal: height),
      x1: clampCoord(w.z.rounded(.up), maxVal: width),
      y1: clampCoord(w.w.rounded(.up), maxVal: height)
    )
    if inst.clip == GPUInstance.noClip { return rect }
    return rect.intersected(with: clipPixelRect(inst.clip, width: width, height: height))
  }

  private static func clipPixelRect(_ clip: SIMD4<Float>, width: Int, height: Int) -> PixelRect {
    PixelRect(
      x0: clampCoord((clip.x - 1.0).rounded(.down), maxVal: width),
      y0: clampCoord((clip.y - 1.0).rounded(.down), maxVal: height),
      x1: clampCoord((clip.z + 1.0).rounded(.up), maxVal: width),
      y1: clampCoord((clip.w + 1.0).rounded(.up), maxVal: height)
    )
  }

  private static func clampCoord(_ value: Float, maxVal: Int) -> Int {
    clampedInt(value, min: 0, max: maxVal)
  }

  private static func areNear(_ a: PixelRect, _ b: PixelRect) -> Bool {
    a.x0 <= b.x1 + mergeProximity && b.x0 <= a.x1 + mergeProximity
      && a.y0 <= b.y1 + mergeProximity && b.y0 <= a.y1 + mergeProximity
  }

  private static func unionRect(_ a: PixelRect, _ b: PixelRect) -> PixelRect {
    if a.isEmpty { return b }
    if b.isEmpty { return a }
    return PixelRect(
      x0: min(a.x0, b.x0), y0: min(a.y0, b.y0), x1: max(a.x1, b.x1), y1: max(a.y1, b.y1))
  }

  private static func mergeClosestPair(in rects: inout [PixelRect]) {
    var bestI = 0
    var bestJ = 1
    var bestWaste = Int.max
    for i in 0..<rects.count {
      for j in (i + 1)..<rects.count {
        let u = unionRect(rects[i], rects[j])
        let waste =
          u.width * u.height - rects[i].width * rects[i].height - rects[j].width * rects[j].height
        if waste < bestWaste {
          bestWaste = waste
          bestI = i
          bestJ = j
        }
      }
    }
    let merged = unionRect(rects[bestI], rects[bestJ])
    rects.remove(at: bestJ)
    rects[bestI] = merged
  }
}
