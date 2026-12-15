package import ArgumentParser
package import Logging
private import SerenaCore

/// Typed allocation gate failure reported by `serena-bench`.
package enum BenchCLIError: Error, Sendable, Equatable, CustomStringConvertible {
  case allocationGateFailed(AllocationDelta)

  /// Standard POSIX exit code (`1` for allocation gate failures).
  package var exitCode: Int32 {
    switch self {
    case .allocationGateFailed:
      return ExitCode.failure.rawValue
    }
  }

  package var description: String {
    switch self {
    case .allocationGateFailed(let delta):
      return
        "error: steady-frame allocation gate failed (blocksDelta=\(delta.blocksDelta), "
        + "bytesDelta=\(delta.bytesDelta), hasBlockCounter=\(delta.hasBlockCounter), "
        + "hasByteCounter=\(delta.hasByteCounter), "
        + "cumulativeAllocations=\(delta.cumulativeAllocations), "
        + "cumulativeAllocatedBytes=\(delta.cumulativeAllocatedBytes), "
        + "hasCumulativeCounter=\(delta.hasCumulativeCounter))"
    }
  }
}

/// Workload arguments shared by both comparison entry points and single benchmark runs.
package struct BenchRunOptions: ParsableArguments, Sendable, Equatable {
  @Option(
    name: .long,
    help: ArgumentHelp(
      "Timed samples per benchmark or frames per profile.",
      valueName: "N"
    )
  )
  package var samples: Int?

  @Option(
    name: .long,
    help: ArgumentHelp(
      "Warmup iterations per benchmark.",
      valueName: "N"
    )
  )
  package var warmup: Int?

  @Option(
    name: .long,
    help: ArgumentHelp(
      "Only run benchmarks whose name contains <substr>.",
      valueName: "substr"
    )
  )
  package var filter: String?

  @Flag(
    name: .long,
    help: "Emit a pure-Swift RFC 8259 JSON report."
  )
  package var json = false

  @Option(help: "Base benchmark executable. Receives --json plus workload arguments.")
  package var base: String?

  @Option(help: "Head benchmark executable. Receives the same arguments as base.")
  package var head: String?

  @Option(help: "Randomly ordered comparison pairs (6 through 127, default 12).")
  package var pairs: Int?

  package init() {}

  package mutating func validate() throws {
    if let samples, samples <= 0 {
      throw ValidationError("--samples requires a positive integer, got '\(samples)'")
    }
    if let warmup, warmup < 0 {
      throw ValidationError("--warmup requires a non-negative integer, got '\(warmup)'")
    }
    if let filter, filter.allSatisfy(\.isWhitespace) {
      throw ValidationError("--filter must not be empty")
    }
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.samples == rhs.samples && lhs.warmup == rhs.warmup
      && lhs.filter == rhs.filter && lhs.json == rhs.json
      && lhs.base == rhs.base && lhs.head == rhs.head && lhs.pairs == rhs.pairs
  }
}

/// Parsed command-line options for the `serena-bench` executable.
package struct BenchCLIOptions: ParsableArguments, Sendable, Equatable {
  package static let defaultSamples = 7
  package static let defaultGPUProfileFrames = 60

  @OptionGroup
  package var workload: BenchRunOptions

  @Flag(help: "Compare --base and --head in randomized pairs and fail on regression.")
  package var compare = false

  @Flag(
    name: .long,
    help: "Exit non-zero if steady-frame 120 Hz allocation gate fails."
  )
  package var checkAlloc = false

  @Flag(
    name: .long,
    help: "Profile GPU cold init, RSS delta, and per-stage frame timings."
  )
  package var gpuProfile = false

  @Option(
    name: .long,
    help: ArgumentHelp(
      "Minimum log level written to stderr (trace, debug, info, notice, warning, error, critical).",
      valueName: "level"
    ),
    transform: Self.parseLogLevel
  )
  package var logLevel: Logger.Level?

  package init() {}

  /// Sample count used for CPU/UI benchmarks: explicit `--samples N` when provided, otherwise `7`.
  package var effectiveSamples: Int {
    max(workload.samples ?? Self.defaultSamples, 1)
  }

  /// Frame count used by `--gpu-profile`: explicit `--samples N` when provided, otherwise `60`.
  package var effectiveGPUProfileFrames: Int {
    max(workload.samples ?? Self.defaultGPUProfileFrames, 1)
  }

  package mutating func validate() throws {
    if compare {
      guard !gpuProfile && !checkAlloc else {
        throw ValidationError("--compare cannot be combined with --gpu-profile or --check-alloc")
      }
      try workload.validateComparison()
    } else if workload.base != nil || workload.head != nil || workload.pairs != nil {
      throw ValidationError("--base, --head and --pairs require --compare")
    }
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.workload == rhs.workload
      && lhs.compare == rhs.compare
      && lhs.checkAlloc == rhs.checkAlloc
      && lhs.gpuProfile == rhs.gpuProfile
      && lhs.logLevel == rhs.logLevel
  }

  private static func parseLogLevel(_ raw: String) throws -> Logger.Level {
    guard let parsed = SerenaLogging.parseLogLevel(raw) else {
      throw ValidationError(
        "Invalid --log-level '\(raw)'. Expected one of: "
          + "trace, debug, info, notice, warning, error, critical."
      )
    }
    return parsed
  }
}

extension BenchRunOptions {
  @discardableResult
  package func validateComparison() throws -> (base: String, head: String) {
    guard let base, let head, !base.allSatisfy(\.isWhitespace), !head.allSatisfy(\.isWhitespace)
    else {
      throw ValidationError("Comparison requires --base and --head executables")
    }
    if let pairs, !BenchmarkComparison.pairCounts.contains(pairs) {
      throw ValidationError(BenchmarkComparison.Failure.invalidPairCount(pairs).description)
    }
    return (base, head)
  }
}
