/// Typed CLI parsing and gate errors reported by `serena-bench`.
public enum BenchCLIError: Error, Sendable, Equatable, CustomStringConvertible {
  case missingValue(String)
  case invalidSamples(String)
  case unknownArgument(String)
  case allocationGateFailed(AllocationDelta)

  /// Standard POSIX exit code (`2` for CLI argument errors, `1` for allocation gate failures).
  public var exitCode: Int32 {
    switch self {
    case .missingValue, .invalidSamples, .unknownArgument:
      return 2
    case .allocationGateFailed:
      return 1
    }
  }

  public var description: String {
    switch self {
    case .missingValue(let flag):
      return "error: missing value for \(flag)"
    case .invalidSamples(let raw):
      return "error: --samples requires a positive integer, got '\(raw)'"
    case .unknownArgument(let arg):
      return "error: unknown argument '\(arg)' (use --help for usage)"
    case .allocationGateFailed(let delta):
      return
        "error: steady-frame allocation gate failed (blocksDelta=\(delta.blocksDelta), "
        + "bytesDelta=\(delta.bytesDelta), hasBlockCounter=\(delta.hasBlockCounter), "
        + "hasByteCounter=\(delta.hasByteCounter))"
    }
  }
}

/// Parsed command-line options for the `serena-bench` executable.
public struct BenchCLIOptions: Sendable, Equatable {
  public static let defaultSamples = 7
  public static let defaultGPUProfileFrames = 60

  public var samples: Int {
    didSet {
      hasExplicitSamples = true
    }
  }
  public var filter: String?
  public var json: Bool
  public var checkAlloc: Bool
  public var gpuProfile: Bool
  public var showHelp: Bool
  private var hasExplicitSamples: Bool

  public init(
    samples: Int = Self.defaultSamples,
    filter: String? = nil,
    json: Bool = false,
    checkAlloc: Bool = false,
    gpuProfile: Bool = false,
    showHelp: Bool = false,
    hasExplicitSamples: Bool? = nil
  ) {
    self.samples = samples
    self.filter = filter
    self.json = json
    self.checkAlloc = checkAlloc
    self.gpuProfile = gpuProfile
    self.showHelp = showHelp
    self.hasExplicitSamples = hasExplicitSamples ?? (samples != Self.defaultSamples)
  }

  /// Frame count used by `--gpu-profile`: explicit `--samples N` when provided, otherwise `60`.
  public var effectiveGPUProfileFrames: Int {
    hasExplicitSamples ? max(samples, 1) : Self.defaultGPUProfileFrames
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.samples == rhs.samples
      && lhs.filter == rhs.filter
      && lhs.json == rhs.json
      && lhs.checkAlloc == rhs.checkAlloc
      && lhs.gpuProfile == rhs.gpuProfile
      && lhs.showHelp == rhs.showHelp
      && lhs.hasExplicitSamples == rhs.hasExplicitSamples
  }

  /// Parses `CommandLine.arguments`-style arrays (skipping argv[0]) with strict validation.
  public static func parse(_ arguments: [String]) throws(BenchCLIError) -> Self {
    var options = Self()
    var index = 1
    while index < arguments.count {
      let arg = arguments[index]
      switch arg {
      case "--help", "-h":
        options.showHelp = true
      case "--json":
        options.json = true
      case "--check-alloc":
        options.checkAlloc = true
      case "--gpu-profile":
        options.gpuProfile = true
      case "--samples":
        index += 1
        guard index < arguments.count else {
          throw .missingValue("--samples")
        }
        options.samples = try Self.parseSampleCount(arguments[index])
      case "--filter":
        index += 1
        guard index < arguments.count else {
          throw .missingValue("--filter")
        }
        options.filter = arguments[index]
      default:
        if let value = Self.stripPrefix("--samples=", from: arg) {
          options.samples = try Self.parseSampleCount(value)
        } else if let value = Self.stripPrefix("--filter=", from: arg) {
          options.filter = value
        } else {
          throw .unknownArgument(arg)
        }
      }
      index += 1
    }
    return options
  }

  /// Human-readable usage text printed for `--help` / `-h`.
  public static let usageText = """
    Usage: serena-bench [options]

    Options:
      --samples N        Samples per benchmark, or frames for --gpu-profile (default: 7 / 60)
      --filter <substr>  Only run benchmarks whose name contains <substr>
      --gpu-profile      Profile WebGPU cold init, RSS delta, and per-stage frame timings
      --json             Emit a pure-Swift RFC 8259 JSON report
      --check-alloc      Exit non-zero if steady-frame 120 Hz allocation gate fails
      --help, -h         Print this help message
    """

  private static func parseSampleCount(_ raw: String) throws(BenchCLIError) -> Int {
    guard let parsed = Int(raw), parsed > 0 else {
      throw .invalidSamples(raw)
    }
    return parsed
  }

  private static func stripPrefix(_ prefix: String, from value: String) -> String? {
    guard value.hasPrefix(prefix) else {
      return nil
    }
    return String(value.dropFirst(prefix.count))
  }
}
