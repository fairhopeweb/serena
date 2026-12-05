public import SerenaCore
public import SerenaRender

/// Provenance of a compiled Windfoil shader pipeline.
@frozen
public enum ShaderSourceKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case precompiled = 0
  case compiledWGSL = 1
}

/// What text layout/shaping can expect from the active renderer's outline shader support.
@frozen
public enum OutlineSupport: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case untried = 0
  case drawn = 1
  case unavailable = 2
}

/// Active uber-shader variant currently bound for the main frame pass.
@frozen
public enum ActiveUberVariant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case classic = 0
  case windfoil = 1
  case lcdDualSource = 2
}

/// Explicit `SerenaCore.StateMachine` governing uber-shader variant transitions (`classic` ->
/// `buildingWindfoil` -> `windfoil` -> `buildingLCD` -> `lcd`, or `unavailable` fallback) with
/// strict `Attempt` fencing so stale async shader compilation callbacks are cleanly dropped.
public enum ShaderVariantMachine: StateMachine {
  public enum State: Sendable, Equatable {
    /// `clip.wgsl` + `shader.wgsl` alone, no outline texture binding.
    case classic
    /// Compiling Windfoil asynchronously under `attempt`; optionally chains into LCD if requested.
    case buildingWindfoil(attempt: Attempt, pendingLCD: Bool)
    /// Windfoil outline shader active (`source`), with optional sticky LCD refusal flag.
    case windfoil(source: ShaderSourceKind, lcdRefused: Bool)
    /// Windfoil active while compiling the dual-source LCD variant under `attempt`.
    case buildingLCD(source: ShaderSourceKind, attempt: Attempt)
    /// Windfoil + dual-source subpixel LCD shader active.
    case lcd(source: ShaderSourceKind)
    /// Windfoil could not be built on this device; remains Classic until device reset.
    case unavailable(reason: String)

    public var activeVariant: ActiveUberVariant {
      switch self {
      case .classic, .buildingWindfoil, .unavailable:
        return .classic
      case .windfoil, .buildingLCD:
        return .windfoil
      case .lcd:
        return .lcdDualSource
      }
    }

    public var outlineSupport: OutlineSupport {
      switch self {
      case .classic, .buildingWindfoil:
        return .untried
      case .windfoil, .buildingLCD, .lcd:
        return .drawn
      case .unavailable:
        return .unavailable
      }
    }

    public var activeAttempt: Attempt? {
      switch self {
      case .buildingWindfoil(let attempt, _), .buildingLCD(_, let attempt):
        return attempt
      case .classic, .windfoil, .lcd, .unavailable:
        return nil
      }
    }

    public var diagnosticLabel: String {
      switch self {
      case .classic:
        return "classic"
      case .buildingWindfoil:
        return "classic (building windfoil)"
      case .windfoil(let source, _):
        return source == .precompiled ? "windfoil (precompiled)" : "windfoil (compiled)"
      case .buildingLCD(let source, _):
        return source == .precompiled
          ? "windfoil (precompiled, building lcd)"
          : "windfoil (compiled, building lcd)"
      case .lcd(let source):
        return source == .precompiled ? "lcd (precompiled)" : "lcd (compiled)"
      case .unavailable:
        return "unavailable"
      }
    }
  }

  public enum Event: Sendable, Equatable {
    case outlinesRequested
    case lcdRequested
    case windfoilBuilt(attempt: Attempt, source: ShaderSourceKind)
    case windfoilFailed(attempt: Attempt, reason: String)
    case lcdBuilt(attempt: Attempt)
    case lcdFailed(attempt: Attempt, reason: String)
    case deviceReset
  }

  public enum Effect: Sendable, Equatable {
    case compileWindfoil(attempt: Attempt)
    case adoptWindfoil(source: ShaderSourceKind)
    case fallbackToClassic(reason: String)
    case compileLCD(attempt: Attempt)
    case adoptLCD
    case fallbackToGrayscaleWindfoil(reason: String)
    case resetPipelines
  }

  public static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (_, .deviceReset):
      _ = sequence.next()
      state = .classic
      return .one(.resetPipelines)

    case (.classic, .outlinesRequested):
      let attempt = sequence.next()
      state = .buildingWindfoil(attempt: attempt, pendingLCD: false)
      return .one(.compileWindfoil(attempt: attempt))

    case (.classic, .lcdRequested):
      let attempt = sequence.next()
      state = .buildingWindfoil(attempt: attempt, pendingLCD: true)
      return .one(.compileWindfoil(attempt: attempt))

    case (.buildingWindfoil(let attempt, _), .lcdRequested):
      state = .buildingWindfoil(attempt: attempt, pendingLCD: true)
      return .none

    case (
      .buildingWindfoil(let expected, let pendingLCD),
      .windfoilBuilt(let attempt, let source)
    ):
      guard attempt == expected else { return .none }
      if pendingLCD {
        let lcdAttempt = sequence.next()
        state = .buildingLCD(source: source, attempt: lcdAttempt)
        return .two(.adoptWindfoil(source: source), .compileLCD(attempt: lcdAttempt))
      }
      state = .windfoil(source: source, lcdRefused: false)
      return .one(.adoptWindfoil(source: source))

    case (.buildingWindfoil(let expected, _), .windfoilFailed(let attempt, let reason)):
      guard attempt == expected else { return .none }
      state = .unavailable(reason: reason)
      return .one(.fallbackToClassic(reason: reason))

    case (.windfoil(let source, let lcdRefused), .lcdRequested):
      guard !lcdRefused else { return .none }
      let attempt = sequence.next()
      state = .buildingLCD(source: source, attempt: attempt)
      return .one(.compileLCD(attempt: attempt))

    case (.buildingLCD(let source, let expected), .lcdBuilt(let attempt)):
      guard attempt == expected else { return .none }
      state = .lcd(source: source)
      return .one(.adoptLCD)

    case (.buildingLCD(let source, let expected), .lcdFailed(let attempt, let reason)):
      guard attempt == expected else { return .none }
      state = .windfoil(source: source, lcdRefused: true)
      return .one(.fallbackToGrayscaleWindfoil(reason: reason))

    default:
      return .none
    }
  }
}

/// Pipeline choice for a contiguous instance draw run.
@frozen
public enum PipelineChoice: BitwiseCopyable, Sendable, Equatable, Hashable {
  case generalUber
  case pinned(PrimitiveKind)
}

/// Contiguous instance subrange paired with the pipeline selected to draw it.
@frozen
public struct PinnedDrawRun: BitwiseCopyable, Sendable, Equatable {
  public let start: Int
  public let end: Int
  public let pipeline: PipelineChoice

  @inlinable
  public init(start: Int, end: Int, pipeline: PipelineChoice) {
    self.start = start
    self.end = end
    self.pipeline = pipeline
  }

  @inlinable
  public var range: Range<Int> { start..<end }

  @inlinable
  public var count: Int { max(end - start, 0) }
}

/// Result of Rune's `fewRuns` heuristic for a draw span.
public enum SpanDrawPlan: Sendable, Equatable {
  case singleUber(Range<Int>)
  case pinnedRuns([PinnedDrawRun])

  public var drawCallCount: Int {
    switch self {
    case .singleUber(let range):
      return range.isEmpty ? 0 : 1
    case .pinnedRuns(let runs):
      return runs.count
    }
  }

  public var usesPinnedSplit: Bool {
    if case .pinnedRuns = self {
      return true
    }
    return false
  }
}

/// Rune's `fewRuns` heuristic deciding when to split homogeneous `.rect`/`.shadow`/`.glyph` spans
/// onto kind-pinned fragment pipelines vs drawing one call with the general uber pipeline.
public enum PinnedSpanPlanner {
  /// Maximum number of homogeneous runs before pipeline switching outweighs smaller shaders.
  public static let maxRuns = 64
  /// Minimum average instances per run required to justify splitting multi-run spans.
  public static let minAverageRunLength = 8

  /// Returns whether `kind` has a dedicated pinned fragment pipeline.
  @inlinable
  public static func isPinnedKind(_ kind: PrimitiveKind) -> Bool {
    kind == .rect || kind == .shadow || kind == .glyph
  }

  /// Decodes the `PrimitiveKind` discriminant stored in `instance.params.y`.
  @inlinable
  public static func decodeKind(_ instance: GPUInstance) -> PrimitiveKind? {
    let raw = instance.params.y
    guard raw.isFinite && raw >= 0.0 && raw <= 255.0 else { return nil }
    let rounded = Int((raw + 0.5).rounded(.down))
    guard abs(raw - Float(rounded)) < 1e-4 else { return nil }
    return PrimitiveKind(rawValue: UInt8(rounded))
  }

  /// Rune's `few_runs` predicate over an instance `Span`: true for a single homogeneous run, or
  /// `runs <= maxRuns && runs * minAverageRunLength <= span.count`.
  public static func fewRuns(instances: Span<GPUInstance>, range: Range<Int>) -> Bool {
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
  public static func kindRuns(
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
  public static func plan(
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
            start: item.range.lowerBound, end: item.range.upperBound, pipeline: .pinned(kind))
        )
      } else if let last = planned.last, last.pipeline == .generalUber {
        planned[planned.count - 1] = PinnedDrawRun(
          start: last.start, end: item.range.upperBound, pipeline: .generalUber)
      } else {
        planned.append(
          PinnedDrawRun(
            start: item.range.lowerBound, end: item.range.upperBound, pipeline: .generalUber)
        )
      }
    }
    return hasAnyPinned ? .pinnedRuns(planned) : .singleUber(clamped)
  }
}
