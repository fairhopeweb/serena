/// A randomized paired experiment on metrics for which smaller values are better.
///
/// Each observation is a complete run. Positive differences mean that head costs more than
/// base. The two-sided signed-rank test assumes independent pairs with symmetric differences.
/// Intervals are per metric. The regression gate controls family-wise error across all metrics.
public struct BenchmarkComparison: Sendable, Equatable, Encodable {
  public enum Variant: String, Sendable, Encodable {
    case base
    case head
  }

  /// The measurements of one adjacent base/head pair, in their original units.
  public struct Pair: Sendable, Equatable, Encodable {
    public let base: [String: Double]
    public let head: [String: Double]
    public let first: Variant

    public init(base: [String: Double], head: [String: Double], first: Variant) {
      self.base = base
      self.head = head
      self.first = first
    }
  }

  public struct Metric: Sendable, Equatable, Encodable {
    public let name: String
    /// Median of the Walsh averages of paired head minus base differences.
    public let hodgesLehmann: Double
    /// Equal-tailed signed-rank interval for the paired shift, with nominal 90% coverage.
    public let lower90: Double
    public let upper90: Double
    /// Sum of positive midranks, after discarding zero differences.
    public let positiveRankSum: Double
    /// Exact two-sided Wilcoxon probability conditional on the observed absolute ranks.
    public let pValue: Double
    /// Holm-Bonferroni step-down adjustment across the complete metric family.
    public let adjustedPValue: Double
    /// A positive shift significant at the family-wise 5% level.
    public let regression: Bool
  }

  public enum Failure: Error, Equatable, CustomStringConvertible {
    case invalidPairCount(Int)
    case emptyMetrics
    case mismatchedMetrics(pair: Int)
    case invalidMeasurement(pair: Int, metric: String)

    public var description: String {
      switch self {
      case .invalidPairCount(let count):
        return "Exact comparison requires 6 through 127 pairs, got \(count)"
      case .emptyMetrics:
        return "Expected at least one named metric"
      case .mismatchedMetrics(let pair):
        return "Pair \(pair) does not contain the same metrics as the first base run"
      case .invalidMeasurement(let pair, let metric):
        return "Non-finite measurement or difference for '\(metric)' in pair \(pair)"
      }
    }
  }

  /// All 2^n sign assignments must fit the exact unsigned 128-bit rank distribution.
  public static let pairCounts = 6...127

  public let pairs: [Pair]
  public let metrics: [Metric]
  public let hasRegression: Bool

  /// Analyzes paired observations collected elsewhere, validating the entire metric family.
  public init(pairs: [Pair]) throws(Failure) {
    try Self.checkCount(pairs.count)
    var sample = Sample()
    for pair in pairs { try sample.append(pair) }
    self.init(sample)
  }

  private init(_ sample: Sample) {
    let trim = SignedRanks.intervalTrim(count: sample.pairs.count)
    let columns = sample.differences.sorted { $0.key < $1.key }
    let results = columns.map { SignedRanks($0.value, trim: trim) }
    let adjusted = Self.holm(results.map(\.pValue))
    self.pairs = sample.pairs
    self.metrics = columns.indices.map { index in
      let result = results[index]
      return Metric(
        name: columns[index].key,
        hodgesLehmann: result.shift,
        lower90: result.lower,
        upper90: result.upper,
        positiveRankSum: result.positive,
        pValue: result.pValue,
        adjustedPValue: adjusted[index],
        regression: adjusted[index] <= 0.05 && result.shift > 0
      )
    }
    self.hasRegression = metrics.contains(where: \.regression)
  }

  /// Runs each pair serially, shuffling a balanced schedule before the first measurement.
  /// A failed measurement or cancellation aborts the experiment without a partial report.
  public static func run(
    pairs count: Int,
    measure: (Variant) async throws -> [String: Double]
  ) async throws -> Self {
    try checkCount(count)
    var order = (0..<(count / 2)).flatMap { _ in [Variant.base, .head] }
    if !count.isMultiple(of: 2) { order.append(Bool.random() ? .base : .head) }
    order.shuffle()
    var sample = Sample()
    for first in order {
      try Task.checkCancellation()
      let a = try await measure(first)
      try Task.checkCancellation()
      let b = try await measure(first == .base ? .head : .base)
      try Task.checkCancellation()
      let pair = Pair(base: first == .base ? a : b, head: first == .head ? a : b, first: first)
      try sample.append(pair)
    }
    return Self(sample)
  }

  private static func checkCount(_ count: Int) throws(Failure) {
    guard pairCounts.contains(count) else { throw .invalidPairCount(count) }
  }

  private struct Sample {
    var pairs: [Pair] = []
    var differences: [String: [Double]] = [:]

    mutating func append(_ pair: Pair) throws(Failure) {
      let number = pairs.count + 1
      let expected = pairs.first?.base.keys ?? pair.base.keys
      guard !expected.isEmpty else { throw .emptyMetrics }
      guard pair.base.keys == expected, pair.head.keys == expected else {
        throw .mismatchedMetrics(pair: number)
      }
      for (name, base) in pair.base {
        guard !name.allSatisfy(\.isWhitespace) else { throw .emptyMetrics }
        guard let head = pair.head[name], (head - base).isFinite else {
          throw .invalidMeasurement(pair: number, metric: name)
        }
        differences[name, default: []].append(head - base)
      }
      pairs.append(pair)
    }
  }

  private static func holm(_ probabilities: [Double]) -> [Double] {
    let order = probabilities.indices.sorted { probabilities[$0] < probabilities[$1] }
    var adjusted = probabilities
    var prior = 0.0
    for (rank, index) in order.enumerated() {
      prior = min(1, max(prior, probabilities[index] * Double(order.count - rank)))
      adjusted[index] = prior
    }
    return adjusted
  }
}

/// Exact sign enumeration by subset-sum dynamic programming. Midranks are doubled so ties
/// need neither rounding nor an asymptotic variance correction.
private struct SignedRanks {
  let positive: Double
  let pValue: Double
  let shift: Double
  let lower: Double
  let upper: Double

  init(_ differences: [Double], trim: Int) {
    let sorted = differences.filter { $0 != 0 }.sorted { abs($0) < abs($1) }
    var ranks: [Int] = []
    var sum = 0
    while ranks.count < sorted.count {
      let start = ranks.count
      var end = start + 1
      while end < sorted.count && abs(sorted[end]) == abs(sorted[start]) { end += 1 }
      let twiceRank = start + 1 + end
      for i in start..<end {
        ranks.append(twiceRank)
        if sorted[i] > 0 { sum += twiceRank }
      }
    }
    let smaller = min(sum, ranks.reduce(0, +) - sum)
    let tail = Self.distribution(ranks).prefix(smaller + 1).reduce(0, +)
    self.positive = Double(sum) / 2
    self.pValue = min(1, 2 * Double(tail) / Double(UInt128(1) << ranks.count))

    // The shift interval concerns every pair, including zeros discarded under the point null.
    var walsh: [Double] = []
    for i in differences.indices {
      for j in i..<differences.count {
        walsh.append(Self.average(differences[i], differences[j]))
      }
    }
    walsh.sort()
    self.shift = Self.average(walsh[(walsh.count - 1) / 2], walsh[walsh.count / 2])
    self.lower = walsh[trim]
    self.upper = walsh[walsh.count - 1 - trim]
  }

  /// Invert the untied signed-rank distribution, trimming at most 5% from each tail.
  static func intervalTrim(count: Int) -> Int {
    let limit = (UInt128(1) << count) / 20
    var cumulative: UInt128 = 0
    for (rank, ways) in distribution(Array(1...count)).enumerated() {
      cumulative += ways
      if cumulative > limit { return rank }
    }
    preconditionFailure("The full distribution contains more than 5% of its mass")
  }

  private static func distribution(_ ranks: [Int]) -> [UInt128] {
    var counts = [UInt128](repeating: 0, count: ranks.reduce(0, +) + 1)
    counts[0] = 1
    var maximum = 0
    for rank in ranks {
      for index in stride(from: maximum, through: 0, by: -1) {
        counts[index + rank] += counts[index]
      }
      maximum += rank
    }
    return counts
  }

  private static func average(_ a: Double, _ b: Double) -> Double {
    let sum = a + b
    return sum.isFinite ? sum / 2 : a / 2 + b / 2
  }
}
