/// Aggregated latency and memory summary for a single benchmark workload.
public struct BenchmarkResult: Sendable, Equatable {
  /// Stable identifier for the benchmark workload.
  public let name: String
  /// Number of timed samples collected after warmup.
  public let samples: Int
  /// Fastest recorded sample in milliseconds.
  public let minMs: Double
  /// Median (50th percentile) sample in milliseconds.
  public let p50Ms: Double
  /// 95th percentile sample in milliseconds.
  public let p95Ms: Double
  /// Slowest recorded sample in milliseconds.
  public let maxMs: Double
  /// Live process resident set size (RSS) in bytes captured after sampling.
  public let residentBytes: UInt64
  /// Optional release-mode median latency budget in milliseconds (must be finite and `> 0`).
  public let budgetMs: Double?
  /// `true` when no budget is configured, or `budgetMs` is finite `> 0` and
  /// `0 <= p50Ms <= budgetMs`.
  public let passedBudget: Bool

  package init(
    name: String,
    samples: Int,
    minMs: Double,
    p50Ms: Double,
    p95Ms: Double,
    maxMs: Double,
    residentBytes: UInt64,
    budgetMs: Double? = nil,
    passedBudget: Bool? = nil
  ) {
    self.name = name
    self.samples = max(samples, 0)
    self.minMs = minMs
    self.p50Ms = p50Ms
    self.p95Ms = p95Ms
    self.maxMs = maxMs
    self.residentBytes = residentBytes
    self.budgetMs = budgetMs
    if let passedBudget {
      self.passedBudget = passedBudget
    } else if let budgetMs {
      self.passedBudget =
        budgetMs.isFinite && budgetMs > 0.0
        && p50Ms.isFinite && p50Ms >= 0.0
        && p50Ms <= budgetMs
    } else {
      self.passedBudget = true
    }
  }
}

/// Deterministic paired median-of-7 benchmark harness powered by `ContinuousClock`.
public enum BenchmarkRunner {
  /// Runs a synchronous workload for `warmup` unmeasured iterations followed by `samples` timed
  /// iterations, returning sorted min/p50/p95/max latencies and live process RSS.
  public static func run(
    name: String,
    warmup: Int = 2,
    samples: Int = 7,
    budgetMs: Double? = nil,
    _ body: () throws -> Void
  ) rethrows -> BenchmarkResult {
    let safeWarmup = max(warmup, 0)
    let safeSamples = max(samples, 1)

    for _ in 0..<safeWarmup {
      try body()
    }

    let clock = ContinuousClock()
    var durations: [Double] = []
    durations.reserveCapacity(safeSamples)

    for _ in 0..<safeSamples {
      let start = clock.now
      try body()
      let elapsed = start.duration(to: clock.now)
      durations.append(max(0.0, durationToMilliseconds(elapsed)))
    }

    return summarize(
      name: name,
      durationsMs: durations,
      residentBytes: AllocationGate.processRSSBytes(),
      budgetMs: budgetMs
    )
  }

  /// Runs an asynchronous workload for `warmup` unmeasured iterations followed by `samples` timed
  /// iterations, returning sorted min/p50/p95/max latencies and live process RSS.
  public static func runAsync(
    name: String,
    warmup: Int = 2,
    samples: Int = 7,
    budgetMs: Double? = nil,
    _ body: () async throws -> Void
  ) async rethrows -> BenchmarkResult {
    let safeWarmup = max(warmup, 0)
    let safeSamples = max(samples, 1)

    for _ in 0..<safeWarmup {
      try await body()
    }

    let clock = ContinuousClock()
    var durations: [Double] = []
    durations.reserveCapacity(safeSamples)

    for _ in 0..<safeSamples {
      let start = clock.now
      try await body()
      let elapsed = start.duration(to: clock.now)
      durations.append(max(0.0, durationToMilliseconds(elapsed)))
    }

    return summarize(
      name: name,
      durationsMs: durations,
      residentBytes: AllocationGate.processRSSBytes(),
      budgetMs: budgetMs
    )
  }

  /// Converts a Swift `Duration` into exact floating-point milliseconds.
  package static func durationToMilliseconds(_ duration: Duration) -> Double {
    let (seconds, attoseconds) = duration.components
    return Double(seconds) * 1_000.0 + Double(attoseconds) / 1_000_000_000_000_000.0
  }

  /// Computes a deterministic linearly interpolated percentile over a pre-sorted ascending slice.
  package static func percentile(_ sortedSamples: [Double], fraction: Double) -> Double {
    guard !sortedSamples.isEmpty else {
      return 0.0
    }
    guard sortedSamples.count > 1 else {
      return sortedSamples[0]
    }
    let clamped = fraction.isNaN ? 0.0 : min(max(fraction, 0.0), 1.0)
    let position = clamped * Double(sortedSamples.count - 1)
    let lowerIndex = min(max(Int(position.rounded(.down)), 0), sortedSamples.count - 1)
    let upperIndex = min(lowerIndex + 1, sortedSamples.count - 1)
    let weight = position - Double(lowerIndex)
    let lower = sortedSamples[lowerIndex]
    if lowerIndex == upperIndex || weight == 0.0 {
      return lower
    }
    let upper = sortedSamples[upperIndex]
    return lower + (upper - lower) * weight
  }

  internal static func summarize(
    name: String,
    durationsMs: [Double],
    residentBytes: UInt64,
    budgetMs: Double?
  ) -> BenchmarkResult {
    let sorted = durationsMs.sorted()
    let minMs = sorted.first ?? 0.0
    let maxMs = sorted.last ?? 0.0
    let p50Ms = percentile(sorted, fraction: 0.50)
    let p95Ms = percentile(sorted, fraction: 0.95)
    return BenchmarkResult(
      name: name,
      samples: sorted.count,
      minMs: minMs,
      p50Ms: p50Ms,
      p95Ms: p95Ms,
      maxMs: maxMs,
      residentBytes: residentBytes,
      budgetMs: budgetMs
    )
  }
}
