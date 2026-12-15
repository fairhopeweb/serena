/// Pipeline choice for a contiguous instance draw run.
package enum PipelineChoice: BitwiseCopyable, Sendable, Equatable, Hashable {
  case generalUber
  case pinned(PrimitiveKind)
}

/// Contiguous instance subrange paired with the pipeline selected to draw it.
package struct PinnedDrawRun: BitwiseCopyable, Sendable, Equatable {
  package let start: Int
  package let end: Int
  package let pipeline: PipelineChoice

  package init(start: Int, end: Int, pipeline: PipelineChoice) {
    self.start = start
    self.end = end
    self.pipeline = pipeline
  }

  package var range: Range<Int> { start..<end }

  package var count: Int { max(end - start, 0) }
}

/// Result of the `fewRuns` heuristic for a draw span.
package enum SpanDrawPlan: Sendable, Equatable {
  case singleUber(Range<Int>)
  case pinnedRuns([PinnedDrawRun])

  package var drawCallCount: Int {
    switch self {
    case .singleUber(let range):
      return range.isEmpty ? 0 : 1
    case .pinnedRuns(let runs):
      return runs.count
    }
  }

  package var usesPinnedSplit: Bool {
    if case .pinnedRuns = self {
      return true
    }
    return false
  }
}

/// Heuristic deciding when to split homogeneous `.rect`/`.shadow`/`.glyph` spans onto kind-pinned
/// fragment pipelines vs drawing one call with the general uber pipeline.
package enum PinnedSpanPlanner {
  /// Maximum number of homogeneous runs before pipeline switching outweighs smaller shaders.
  package static let maxRuns = 64
  /// Minimum average instances per run required to justify splitting multi-run spans.
  package static let minAverageRunLength = 8

  /// Returns whether `kind` has a dedicated pinned fragment pipeline.
  package static func isPinnedKind(_ kind: PrimitiveKind) -> Bool {
    kind == .rect || kind == .shadow || kind == .glyph
  }

  /// Decodes the `PrimitiveKind` discriminant stored in `instance.params.y`.
  package static func decodeKind(_ instance: GPUInstance) -> PrimitiveKind? {
    let raw = instance.params.y
    guard raw.isFinite && raw >= 0.0 && raw <= 255.0 else { return nil }
    let rounded = Int((raw + 0.5).rounded(.down))
    guard abs(raw - Float(rounded)) < 1e-4 else { return nil }
    return PrimitiveKind(rawValue: UInt8(rounded))
  }

  /// Predicate over an instance `Span`: true for a single homogeneous run, or
  /// `runs <= maxRuns && runs * minAverageRunLength <= span.count`.
  package static func fewRuns(instances: Span<GPUInstance>, range: Range<Int>) -> Bool {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    let len = hi - lo
    guard len > 0 else { return false }

    var runCount = 0
    var cursor = lo
    while cursor < hi {
      let first = decodeKind(instances[cursor])
      cursor += 1
      while cursor < hi && decodeKind(instances[cursor]) == first {
        cursor += 1
      }
      runCount += 1
      if runCount > maxRuns {
        return false
      }
    }
    return runCount <= 1 || (runCount <= maxRuns && runCount * minAverageRunLength <= len)
  }

  /// Splits `range` into contiguous runs of equal `PrimitiveKind`.
  package static func kindRuns(
    instances: Span<GPUInstance>,
    range: Range<Int>
  ) -> [(kind: PrimitiveKind?, range: Range<Int>)] {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    guard lo < hi else { return [] }

    var runs: [(kind: PrimitiveKind?, range: Range<Int>)] = []
    var cursor = lo
    while cursor < hi {
      let start = cursor
      let first = decodeKind(instances[cursor])
      cursor += 1
      while cursor < hi && decodeKind(instances[cursor]) == first {
        cursor += 1
      }
      runs.append((kind: first, range: start..<cursor))
    }
    return runs
  }

  /// Plans either a single general uber draw or kind-pinned sub-runs for `range`.
  package static func plan(
    instances: Span<GPUInstance>,
    range: Range<Int>,
    pinnedAvailable: Bool = true,
    isMainFrameTarget: Bool = true,
    isLCDDualSource: Bool = false
  ) -> SpanDrawPlan {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    let clamped = lo..<hi
    guard !clamped.isEmpty else { return .singleUber(clamped) }
    // External images deliberately occupy one draw each. Avoid allocating the run arrays
    // for any singleton that cannot select a specialized pipeline.
    if clamped.count == 1 {
      guard let kind = decodeKind(instances[lo]), isPinnedKind(kind) else {
        return .singleUber(clamped)
      }
    }

    guard pinnedAvailable && isMainFrameTarget && !isLCDDualSource,
      fewRuns(instances: instances, range: clamped)
    else {
      return .singleUber(clamped)
    }

    let rawRuns = kindRuns(instances: instances, range: clamped)
    var hasAnyPinned = false
    var planned: [PinnedDrawRun] = []
    planned.reserveCapacity(rawRuns.count)
    for item in rawRuns {
      if let kind = item.kind, isPinnedKind(kind) {
        hasAnyPinned = true
        planned.append(
          PinnedDrawRun(
            start: item.range.lowerBound, end: item.range.upperBound, pipeline: .pinned(kind)
          )
        )
      } else if let last = planned.last, last.pipeline == .generalUber {
        planned[planned.count - 1] = PinnedDrawRun(
          start: last.start, end: item.range.upperBound, pipeline: .generalUber
        )
      } else {
        planned.append(
          PinnedDrawRun(
            start: item.range.lowerBound, end: item.range.upperBound, pipeline: .generalUber
          )
        )
      }
    }
    return hasAnyPinned ? .pinnedRuns(planned) : .singleUber(clamped)
  }
}
