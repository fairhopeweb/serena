package import SerenaCore
package import SerenaRender

/// Provenance of a compiled Windfoil shader pipeline.
package enum ShaderSourceKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case precompiled = 0
  case compiledWGSL = 1
}

/// What text layout/shaping can expect from the active renderer's outline shader support.
package enum OutlineSupport: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case untried = 0
  case drawn = 1
  case unavailable = 2
}

/// Explicit `SerenaCore.StateMachine` governing uber-shader variant transitions (`classic` ->
/// `buildingWindfoil` -> `windfoil` -> `buildingLCD` -> `lcd`, or `unavailable` fallback) with
/// strict `Attempt` fencing so stale async shader compilation callbacks are cleanly dropped.
package enum ShaderVariantMachine: StateMachine {
  package enum State: Sendable, Equatable {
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

    package var activeVariant: ActiveUberVariant {
      switch self {
      case .classic, .buildingWindfoil, .unavailable:
        return .classic
      case .windfoil, .buildingLCD:
        return .windfoil
      case .lcd:
        return .lcdDualSource
      }
    }

    package var outlineSupport: OutlineSupport {
      switch self {
      case .classic, .buildingWindfoil:
        return .untried
      case .windfoil, .buildingLCD, .lcd:
        return .drawn
      case .unavailable:
        return .unavailable
      }
    }

    package var activeAttempt: Attempt? {
      switch self {
      case .buildingWindfoil(let attempt, _), .buildingLCD(_, let attempt):
        return attempt
      case .classic, .windfoil, .lcd, .unavailable:
        return nil
      }
    }

    package var diagnosticLabel: String {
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

  package enum Event: Sendable, Equatable {
    case outlinesRequested
    case lcdRequested
    case windfoilBuilt(attempt: Attempt, source: ShaderSourceKind)
    case windfoilFailed(attempt: Attempt, reason: String)
    case lcdBuilt(attempt: Attempt)
    case lcdFailed(attempt: Attempt, reason: String)
    case deviceReset
  }

  package enum Effect: Sendable, Equatable {
    case compileWindfoil(attempt: Attempt)
    case adoptWindfoil(source: ShaderSourceKind)
    case fallbackToClassic(reason: String)
    case compileLCD(attempt: Attempt)
    case adoptLCD
    case fallbackToGrayscaleWindfoil(reason: String)
    case resetPipelines
  }

  package static func step(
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
