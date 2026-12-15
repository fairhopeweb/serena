package import SerenaCore
package import SerenaLayout
private import SerenaMotion
internal import SerenaRender

/// Ordered UTF-8 ranges supplied by the UI. They never participate in shaping.
package struct InlineSelectionRule: Sendable, Equatable {
  package enum Mode: Sendable, Equatable { case character, atomic, skip }

  let range: Range<Int>
  let mode: Mode
  let replacement: String?

  package init(_ range: Range<Int>, mode: Mode, replacement: String?) {
    self.range = range
    self.mode = mode
    self.replacement = replacement
  }
}

extension AppSession {
  /// Expand partially selected indivisible runs and cut holes for excluded ranges.
  package func readOnlySelectionRanges(for id: NodeID, range: Range<Int>) -> [Range<Int>] {
    guard !range.isEmpty else { return [] }
    let rules = textEmitter.inlineSelections[id] ?? []
    guard !rules.isEmpty else { return [range] }
    var start = range.lowerBound
    var end = range.upperBound
    var segments: [Range<Int>] = []
    for rule in rules where rule.range.overlaps(range) {
      switch rule.mode {
      case .character: continue
      case .atomic:
        start = min(start, rule.range.lowerBound)
        end = max(end, rule.range.upperBound)
      case .skip:
        if rule.range.lowerBound > start { segments.append(start..<rule.range.lowerBound) }
        start = rule.range.upperBound
      }
    }
    if end > start { segments.append(start..<end) }
    return segments
  }

  /// Serialize source bytes, including text behind ellipses, with semantic substitutions.
  package func readOnlyTextSlice(for id: NodeID, range: Range<Int>) -> String? {
    guard let text = committedText(for: id) else { return nil }
    let bytes = text.utf8
    let rules = textEmitter.inlineSelections[id] ?? []
    var result = ""
    func append(_ range: Range<Int>) {
      guard !range.isEmpty else { return }
      let lo = bytes.index(bytes.startIndex, offsetBy: range.lowerBound)
      let hi = bytes.index(bytes.startIndex, offsetBy: range.upperBound)
      result += String(decoding: bytes[lo..<hi], as: UTF8.self)
    }
    for part in readOnlySelectionRanges(for: id, range: range.clamped(to: 0..<bytes.count)) {
      var start = part.lowerBound
      for rule in rules where rule.range.overlaps(part) {
        guard let replacement = rule.replacement else { continue }
        if start < rule.range.lowerBound { append(start..<rule.range.lowerBound) }
        result += replacement
        start = min(rule.range.upperBound, part.upperBound)
      }
      append(start..<part.upperBound)
    }
    return result
  }

  /// Resolves a presented fragment from the last glyph emission, without re-entering TextSystem.
  package func inlineTextHit(at point: SIMD2<Float>, in hit: PickHit) -> InlineTextHit? {
    guard let fragments = textEmitter.inlineHits[hit.nodeID],
      let origin = textContentOrigin(for: hit.nodeID), let base = lastLayoutRect(for: hit.nodeID),
      let inverse = hit.transform.inverse
    else { return nil }
    let offset = origin + SIMD2(hit.rect.x - base.x, hit.rect.y - base.y)
    let local = inverse.apply(to: point) - offset
    for var fragment in fragments.reversed() {
      let rect = fragment.rect
      guard local.x >= rect.x && local.x < rect.x + rect.width,
        local.y >= rect.y && local.y < rect.y + rect.height
      else { continue }
      let p = offset + SIMD2(rect.x, rect.y)
      let center = hit.transform.apply(to: p + SIMD2(rect.width, rect.height) * 0.5)
      let width = abs(hit.transform.a) * rect.width + abs(hit.transform.c) * rect.height
      let height = abs(hit.transform.b) * rect.width + abs(hit.transform.d) * rect.height
      fragment.rect = LayoutRect(
        x: center.x - width * 0.5, y: center.y - height * 0.5, width: width, height: height
      )
      return fragment
    }
    return nil
  }
}

package struct InlineTextHit: Sendable {
  package let range: Range<Int>
  package internal(set) var rect: LayoutRect
  package let wasTruncated: Bool
  internal let hover: InlineHover?
  package var hoverTarget: Live<Float>? { hover?.target }
}

internal struct InlineBackground: Sendable {
  let instance: GPUInstance
  let fillDelta: SIMD4<Float>
  let borderDelta: SIMD4<Float>
  let hover: InlineHover?
}

/// A wrapped run shares a single animation across all its line fragments.
internal final class InlineHover: Sendable {
  let target = Live<Float>(0)
  @RenderActor private var state = InlineHoverMachine.State.rest(0)

  @RenderActor
  func sample(time: Double, reducedMotion: Bool, animate: inout Bool) -> Float {
    let effects = InlineHoverMachine.step(
      state: &state, event: .init(time: time, target: target.value, snap: reducedMotion)
    )
    effects.forEachEffect { _ in animate = true }
    return state.value
  }
}

/// A synchronous render tick handles reversals from the current interpolated color.
private enum InlineHoverMachine: PureStateMachine {
  enum State: Sendable {
    case rest(Float)
    case tween(start: Double, from: Float, to: Float, current: Float)

    var value: Float {
      switch self {
      case .rest(let value), .tween(_, _, _, let value): value
      }
    }
  }

  struct Event: Sendable {
    let time: Double
    let target: Float
    let snap: Bool
  }

  enum Effect: Sendable { case scheduleFrame }

  static func step(state: inout State, event: Event) -> Effects<Effect> {
    if event.snap || !event.time.isFinite {
      state = .rest(event.target)
      return .none
    }
    if case .tween(let start, let from, let to, _) = state {
      let t = Float(CubicBezier.easeInOut.evaluate((event.time - start) / 0.12))
      let current = from + (to - from) * t
      if to == event.target && t < 1 {
        state = .tween(start: start, from: from, to: to, current: current)
        return .one(.scheduleFrame)
      }
      state = .rest(current)
    }
    let value = state.value
    guard event.target != value else { return .none }
    state = .tween(start: event.time, from: value, to: event.target, current: value)
    return .one(.scheduleFrame)
  }
}

extension SceneEncoder {
  internal func emitInlineBackgrounds(
    payload: PresentedNodePayload, rect: LayoutRect, clipState: NodeClipState,
    opacity: Float, state: EncodeState
  ) {
    let origin = (SIMD2(rect.x, rect.y) + payload.contentInsetOrigin) * state.scale
    for background in payload.sharedTextInstances.backgrounds {
      var inst = background.instance
      if let hover = background.hover {
        let progress = hover.sample(
          time: state.timestamp, reducedMotion: state.reducedMotion, animate: &animatingInlineText
        )
        inst.fill += background.fillDelta * progress
        inst.border += background.borderDelta * progress
      }
      inst.rect.x += origin.x
      inst.rect.y += origin.y
      inst.fill *= opacity
      inst.border *= opacity
      inst.clip = clipState.contentClipPx
      inst.fade = clipState.contentFade
      instanceBuffer.append(inst)
    }
  }
}
