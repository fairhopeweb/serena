public import SerenaRef
private import Synchronization

/// Evaluated SMIL override produced for one animation channel at a sampled timestamp.
public struct SMILEvaluatedChannel: Sendable, Equatable {
  public let targetTagIndex: Int
  public let target: SMILTargetKind
  public let values: [Float]

  public init(targetTagIndex: Int, target: SMILTargetKind, values: [Float]) {
    self.targetTagIndex = targetTagIndex
    self.target = target
    self.values = values
  }
}

/// Compiled bounded monochrome SMIL animated SVG icon supporting `<animateTransform>` and
/// `<animate>` evaluation and rasterization via `SVGRasterizer`.
public struct AnimatedSVGIcon: Sendable, Equatable {
  public let sourceHash: UInt64
  internal let baseTags: [SVGRasterizer.XMLTag]
  public let animations: [SMILAnimation]

  /// Evaluates the progression state (`.moving`, `.waitingUntil(nextTime)`, or `.finished`) at
  /// `timestamp` (seconds).
  public func frameState(at timestamp: Double) -> AnimatedIconFrameState {
    let t = timestamp.isFinite ? max(timestamp, 0.0) : 0.0
    var earliestWait: Double?
    for anim in animations {
      if t < anim.begin {
        earliestWait = earliestWait.map { min($0, anim.begin) } ?? anim.begin
        continue
      }
      let end = anim.activeEnd
      if t >= end { continue }
      if anim.calcMode != .discrete {
        return .moving
      }
      if let nextJump = nextDiscreteTransition(for: anim, at: t, activeEnd: end) {
        earliestWait = earliestWait.map { min($0, nextJump) } ?? nextJump
      }
    }
    if let waitTime = earliestWait {
      return .waitingUntil(waitTime)
    }
    return .finished
  }

  /// Evaluates all active or frozen SMIL animations at `timestamp` (seconds).
  public func evaluate(at timestamp: Double) -> [SMILEvaluatedChannel] {
    let t = timestamp.isFinite ? max(timestamp, 0.0) : 0.0
    var results: [SMILEvaluatedChannel] = []
    results.reserveCapacity(animations.count)
    for anim in animations {
      guard let vals = evaluateAnimation(anim, at: t) else { continue }
      results.append(
        SMILEvaluatedChannel(targetTagIndex: anim.targetTagIndex, target: anim.target, values: vals)
      )
    }
    return results
  }

  /// Rasterizes the animated icon at `timestamp` into an `RGBA8Framebuffer` of `size`.
  public func rasterize(
    at timestamp: Double,
    size: (width: Int, height: Int),
    options: SVGRasterOptions = .default
  ) throws(ImageError) -> RGBA8Framebuffer {
    var tags = baseTags
    let evaluated = evaluate(at: timestamp)
    for channel in evaluated {
      guard channel.targetTagIndex >= 0 && channel.targetTagIndex < tags.count else { continue }
      applyChannel(channel, to: &tags[channel.targetTagIndex])
    }
    return try SVGRasterizer.rasterizeTags(tags, targetSize: size, options: options)
  }

  private func nextDiscreteTransition(
    for anim: SMILAnimation,
    at t: Double,
    activeEnd: Double
  ) -> Double? {
    let elapsed = t - anim.begin
    let cycleIndex = (elapsed / anim.duration).rounded(.down)
    let cycleStart = anim.begin + cycleIndex * anim.duration
    let localFrac = (t - cycleStart) / anim.duration
    for kt in anim.keyTimes where kt > localFrac + 1e-9 {
      let candidate = cycleStart + kt * anim.duration
      if candidate < activeEnd { return candidate }
    }
    let nextCycleStart = cycleStart + anim.duration
    if nextCycleStart < activeEnd {
      return nextCycleStart
    }
    return activeEnd.isFinite ? activeEnd : nil
  }

  private func evaluateAnimation(_ anim: SMILAnimation, at t: Double) -> [Float]? {
    guard !anim.values.isEmpty else { return nil }
    if t < anim.begin { return nil }
    let end = anim.activeEnd
    let progress: Double
    if t >= end {
      guard anim.fill == .freeze else { return nil }
      if case .finite(let rep) = anim.repeatCount {
        let frac = rep - rep.rounded(.down)
        progress = frac > 1e-9 ? frac : 1.0
      } else {
        progress = 1.0
      }
    } else {
      let elapsed = t - anim.begin
      let cyclePos = elapsed.truncatingRemainder(dividingBy: anim.duration)
      progress = min(max(cyclePos / anim.duration, 0.0), 1.0)
    }
    return interpolate(anim: anim, progress: progress)
  }

  private func interpolate(anim: SMILAnimation, progress u: Double) -> [Float] {
    let count = anim.values.count
    if count == 1 { return anim.values[0] }
    switch anim.calcMode {
    case .discrete:
      var chosen = 0
      for idx in 0..<count where anim.keyTimes[idx] <= u + 1e-9 {
        chosen = idx
      }
      return anim.values[chosen]
    case .paced:
      return interpolatePaced(values: anim.values, progress: u)
    case .linear, .spline:
      if u <= anim.keyTimes[0] { return anim.values[0] }
      if u >= anim.keyTimes[count - 1] { return anim.values[count - 1] }
      var seg = 0
      for idx in 0..<(count - 1) {
        if u >= anim.keyTimes[idx] && u <= anim.keyTimes[idx + 1] {
          seg = idx
          break
        }
      }
      let t0 = anim.keyTimes[seg]
      let t1 = anim.keyTimes[seg + 1]
      let span = max(t1 - t0, 1e-9)
      let localT = min(max((u - t0) / span, 0.0), 1.0)
      let easedT: Double =
        if anim.calcMode == .spline && seg < anim.keySplines.count {
          Self.solveCubicSpline(anim.keySplines[seg], x: localT)
        } else {
          localT
        }
      return lerpFrame(anim.values[seg], anim.values[seg + 1], t: Float(easedT))
    }
  }

  private func interpolatePaced(values: [[Float]], progress u: Double) -> [Float] {
    let count = values.count
    var cumulative: [Double] = [0.0]
    cumulative.reserveCapacity(count)
    var total = 0.0
    for idx in 0..<(count - 1) {
      total += frameDistance(values[idx], values[idx + 1])
      cumulative.append(total)
    }
    guard total > 1e-9 else { return values[0] }
    let targetDist = min(max(u, 0.0), 1.0) * total
    for idx in 0..<(count - 1) {
      if targetDist <= cumulative[idx + 1] || idx == count - 2 {
        let segLen = max(cumulative[idx + 1] - cumulative[idx], 1e-9)
        let localT = min(max((targetDist - cumulative[idx]) / segLen, 0.0), 1.0)
        return lerpFrame(values[idx], values[idx + 1], t: Float(localT))
      }
    }
    return values[count - 1]
  }

  private func frameDistance(_ a: [Float], _ b: [Float]) -> Double {
    let n = min(a.count, b.count)
    var sumSq = 0.0
    for i in 0..<n {
      let d = Double(b[i] - a[i])
      sumSq += d * d
    }
    return sumSq.squareRoot()
  }

  private func lerpFrame(_ a: [Float], _ b: [Float], t: Float) -> [Float] {
    let n = min(a.count, b.count)
    var out: [Float] = []
    out.reserveCapacity(n)
    for i in 0..<n {
      out.append(a[i] + (b[i] - a[i]) * t)
    }
    return out
  }

  private func applyChannel(
    _ channel: SMILEvaluatedChannel,
    to tag: inout SVGRasterizer.XMLTag
  ) {
    switch channel.target {
    case .transform(let kind, let additive):
      let args = channel.values.map { Self.formatFloat($0) }.joined(separator: " ")
      let expr = "\(kind.svgFunctionName)(\(args))"
      if additive, let existing = tag.attributes["transform"], !existing.isEmpty {
        tag.attributes["transform"] = "\(existing) \(expr)"
      } else if let existing = tag.attributes["transform"], !existing.isEmpty,
        !additive
      {
        tag.attributes["transform"] = expr
      } else {
        tag.attributes["transform"] = expr
      }
    case .attribute(.opacity):
      if let v = channel.values.first {
        tag.attributes["opacity"] = Self.formatFloat(min(max(v, 0.0), 1.0))
      }
    case .attribute(.strokeDashoffset):
      if let v = channel.values.first {
        tag.attributes["stroke-dashoffset"] = Self.formatFloat(v)
      }
    case .attribute(.strokeDasharray):
      let list = channel.values.map { Self.formatFloat(max($0, 0.0)) }.joined(separator: " ")
      tag.attributes["stroke-dasharray"] = list
    }
  }

  private static func formatFloat(_ value: Float) -> String {
    guard value.isFinite else { return "0" }
    return String(value)
  }

  /// Solves cubic Bézier timing curve `B_x(t) = x` and returns `B_y(t)` via Newton-Raphson with
  /// bisection fallback for guaranteed convergence on `[0, 1]`.
  internal static func solveCubicSpline(_ spline: SMILCubicSpline, x targetX: Double) -> Double {
    let x = min(max(targetX, 0.0), 1.0)
    if x <= 0.0 { return 0.0 }
    if x >= 1.0 { return 1.0 }
    var lo = 0.0
    var hi = 1.0
    var t = x
    for _ in 0..<8 {
      let cx = sampleBezier(spline.x1, spline.x2, t: t) - x
      if abs(cx) < 1e-6 { break }
      let dx = sampleBezierDeriv(spline.x1, spline.x2, t: t)
      if abs(dx) > 1e-6 {
        let next = t - cx / dx
        if next >= lo && next <= hi {
          t = next
          continue
        }
      }
      if cx < 0.0 { lo = t } else { hi = t }
      t = 0.5 * (lo + hi)
    }
    return sampleBezier(spline.y1, spline.y2, t: t)
  }

  private static func sampleBezier(_ p1: Double, _ p2: Double, t: Double) -> Double {
    let u = 1.0 - t
    return 3.0 * u * u * t * p1 + 3.0 * u * t * t * p2 + t * t * t
  }

  private static func sampleBezierDeriv(_ p1: Double, _ p2: Double, t: Double) -> Double {
    let u = 1.0 - t
    return 3.0 * u * u * p1 + 6.0 * u * t * (p2 - p1) + 3.0 * t * t * (1.0 - p2)
  }
}

/// Result returned by `AnimatedIconTileCache.renderFrame(...)`.
public struct AnimatedIconCacheFrame: Sendable, Equatable {
  public let framebuffer: RGBA8Framebuffer
  public let changed: Bool
  public let state: AnimatedIconFrameState
  public let generation: UInt64

  public init(
    framebuffer: RGBA8Framebuffer,
    changed: Bool,
    state: AnimatedIconFrameState,
    generation: UInt64
  ) {
    self.framebuffer = framebuffer
    self.changed = changed
    self.state = state
    self.generation = generation
  }
}

/// Bounded double-buffered tile cache for `AnimatedSVGIcon` avoiding redundant GPU uploads when
/// consecutive frames quantize to identical `RGBA8Framebuffer` pixels, plus forward pixel-change
/// probing.
@safe
public final class AnimatedIconTileCache: Sendable {
  public static let shared = AnimatedIconTileCache(maxEntries: 32)

  private struct CacheKey: Hashable, Sendable {
    let iconHash: UInt64
    let width: Int
    let height: Int
    let options: SVGRasterOptions
  }

  private struct CachedEntry: Sendable {
    var front: RGBA8Framebuffer
    var generation: UInt64
  }

  private struct State: Sendable {
    var entries: [CacheKey: CachedEntry] = [:]
    var order: [CacheKey] = []
    var skippedUploads: UInt64 = 0
    var totalUploads: UInt64 = 0
  }

  public let maxEntries: Int
  private let state = Mutex(State())

  public init(maxEntries: Int = 32) {
    self.maxEntries = max(maxEntries, 1)
  }

  public var entryCount: Int { state.withLock { $0.entries.count } }
  public var skippedUploadCount: UInt64 { state.withLock { $0.skippedUploads } }
  public var totalUploadCount: UInt64 { state.withLock { $0.totalUploads } }

  public func clear() {
    state.withLock { current in
      current.entries.removeAll()
      current.order.removeAll()
      current.skippedUploads = 0
      current.totalUploads = 0
    }
  }

  /// Rasterizes `icon` at `timestamp`, swaps the double-buffered slot only when pixels differ from
  /// the cached front buffer, and returns `changed == false` to skip redundant texture uploads.
  public func renderFrame(
    icon: AnimatedSVGIcon,
    at timestamp: Double,
    size: (width: Int, height: Int),
    options: SVGRasterOptions = .default
  ) throws(ImageError) -> AnimatedIconCacheFrame {
    let frameState = icon.frameState(at: timestamp)
    let rendered = try icon.rasterize(at: timestamp, size: size, options: options)
    let key = CacheKey(
      iconHash: icon.sourceHash, width: size.width, height: size.height, options: options
    )
    return state.withLock { current in
      if var existing = current.entries[key] {
        if let idx = current.order.firstIndex(of: key) {
          current.order.remove(at: idx)
          current.order.append(key)
        }
        if existing.front.bytes == rendered.bytes {
          current.skippedUploads &+= 1
          return AnimatedIconCacheFrame(
            framebuffer: existing.front, changed: false,
            state: frameState, generation: existing.generation
          )
        }
        existing.front = rendered
        existing.generation &+= 1
        current.entries[key] = existing
        current.totalUploads &+= 1
        return AnimatedIconCacheFrame(
          framebuffer: existing.front, changed: true,
          state: frameState, generation: existing.generation
        )
      }
      while current.entries.count >= maxEntries, !current.order.isEmpty {
        let evicted = current.order.removeFirst()
        current.entries.removeValue(forKey: evicted)
      }
      let entry = CachedEntry(front: rendered, generation: 1)
      current.entries[key] = entry
      current.order.append(key)
      current.totalUploads &+= 1
      return AnimatedIconCacheFrame(
        framebuffer: entry.front, changed: true, state: frameState, generation: 1
      )
    }
  }

  /// Probes forward from `timestamp` by `step` seconds (up to `maxSteps`) to locate the earliest
  /// future timestamp whose quantized `RGBA8Framebuffer` pixels visibly differ from `timestamp`.
  public func probeNextPixelChange(
    icon: AnimatedSVGIcon,
    from timestamp: Double,
    step: Double = 1.0 / 60.0,
    maxSteps: Int = 30,
    size: (width: Int, height: Int),
    options: SVGRasterOptions = .default
  ) throws(ImageError) -> Double? {
    guard step.isFinite && step > 0.0 && maxSteps > 0 else { return nil }
    let base = try icon.rasterize(at: timestamp, size: size, options: options)
    for k in 1...maxSteps {
      let candidate = timestamp + Double(k) * step
      let nextFrame = try icon.rasterize(at: candidate, size: size, options: options)
      if nextFrame.bytes != base.bytes {
        return candidate
      }
      if icon.frameState(at: candidate) == .finished {
        return nil
      }
    }
    return nil
  }
}
