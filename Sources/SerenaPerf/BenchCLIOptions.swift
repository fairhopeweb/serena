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

/// Parsed command-line options for the `serena-bench` executable.
package struct BenchCLIOptions: ParsableArguments, Sendable, Equatable {
  package static let defaultSamples = 7
  package static let defaultGPUProfileFrames = 60

  @Option(
    name: .long,
    help: ArgumentHelp(
      "Samples per benchmark, or frames for --gpu-profile (default: 7 / 60).",
      valueName: "N"
    )
  )
  package var samples: Int?

  @Option(
    name: .long,
    help: ArgumentHelp(
      "Warmup iterations per benchmark or GPU profile workload.",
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

  package init(
    samples: Int?,
    warmup: Int? = nil,
    filter: String? = nil,
    json: Bool = false,
    checkAlloc: Bool = false,
    gpuProfile: Bool = false,
    logLevel: Logger.Level? = nil
  ) {
    self.samples = samples
    self.warmup = warmup
    self.filter = filter
    self.json = json
    self.checkAlloc = checkAlloc
    self.gpuProfile = gpuProfile
    self.logLevel = logLevel
  }

  /// Sample count used for CPU/UI benchmarks: explicit `--samples N` when provided, otherwise `7`.
  package var effectiveSamples: Int {
    max(samples ?? Self.defaultSamples, 1)
  }

  /// Frame count used by `--gpu-profile`: explicit `--samples N` when provided, otherwise `60`.
  package var effectiveGPUProfileFrames: Int {
    max(samples ?? Self.defaultGPUProfileFrames, 1)
  }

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
    lhs.samples == rhs.samples
      && lhs.warmup == rhs.warmup
      && lhs.filter == rhs.filter
      && lhs.json == rhs.json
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
