import SerenaPerf
import Testing

extension SerenaPerfTests {
  private func report(_ differences: [Double]) throws -> BenchmarkComparison.Metric {
    let pairs = differences.map {
      BenchmarkComparison.Pair(base: ["time": 0], head: ["time": $0], first: .base)
    }
    let comparison = try BenchmarkComparison(pairs: pairs)
    return try #require(comparison.metrics.first)
  }

  @Test("Signed ranks and equal-tailed Walsh bounds match exact enumeration")
  func referenceVectors() throws {
    // 2 of 64 assignments reach an extreme. Trimming three of 21 Walsh averages
    // at either end leaves [2, 5], with 3/64 mass outside each bound.
    let minimum = try report([1, 2, 3, 4, 5, 6])
    #expect(minimum.positiveRankSum == 21)
    #expect(minimum.pValue == 2.0 / 64)
    #expect(minimum.hodgesLehmann == 3.5)
    #expect(minimum.lower90 == 2)
    #expect(minimum.upper90 == 5)
    #expect(minimum.regression)

    // 10 of 256 assignments place W+ at or below 3, or at or above 33.
    let mixed = try report([-2, -1, 3, 5, 6, 7, 9, 14])
    #expect(mixed.positiveRankSum == 33)
    #expect(mixed.pValue == 10.0 / 256)
    #expect(mixed.hodgesLehmann == 5.25)
    #expect(mixed.lower90 == 2)
    #expect(mixed.upper90 == 8.5)

    let improvement = try report([2, 1, -3, -5, -6, -7, -9, -14])
    #expect(improvement.positiveRankSum == 3)
    #expect(improvement.pValue == mixed.pValue)
    #expect(improvement.hodgesLehmann == -mixed.hodgesLehmann)
    #expect(improvement.lower90 == -mixed.upper90)
    #expect(improvement.upper90 == -mixed.lower90)
    #expect(!improvement.regression)
  }

  @Test("Exact conditional midranks handle ties, zeros and large finite differences")
  func tiesAndZeros() throws {
    let tied = try report([-1, 1, 2, -2, 3, 4, 4, 0])
    #expect(tied.positiveRankSum == 23)
    #expect(tied.pValue == 22.0 / 128)
    #expect(tied.hodgesLehmann == 1.5)
    #expect(tied.lower90 == 0)
    #expect(tied.upper90 == 3)
    #expect(!tied.regression)
    let unchanged = try report(Array(repeating: 0, count: 6))
    #expect(unchanged.positiveRankSum == 0)
    #expect(unchanged.pValue == 1)
    #expect(unchanged.hodgesLehmann == 0)
    #expect(!unchanged.regression)
    let extreme = try report(Array(repeating: Double.greatestFiniteMagnitude, count: 127))
    #expect(extreme.hodgesLehmann == .greatestFiniteMagnitude)
    #expect(extreme.pValue == 1 / Double(UInt128(1) << 126))
  }

  @Test("Holm orders p-values, enforces monotonicity, and gates only positive shifts")
  func holmCorrection() throws {
    var pairs: [BenchmarkComparison.Pair] = []
    for n in 1...8 {
      let value = Double(n)
      let head = ["a": n == 2 ? -value : value, "b": value, "c": n == 2 ? value : -value, "d": 0]
      pairs.append(.init(base: ["a": 0, "b": 0, "c": 0, "d": 0], head: head, first: .head))
    }
    let report = try BenchmarkComparison(pairs: pairs)
    let raw = [6.0, 2.0, 6.0, 256.0].map { $0 / 256 }
    let adjusted = [18.0, 8.0, 18.0, 256.0].map { $0 / 256 }
    #expect(report.metrics.map(\.name) == ["a", "b", "c", "d"])
    #expect(report.metrics.map(\.pValue) == raw)
    #expect(report.metrics.map(\.adjustedPValue) == adjusted)
    #expect(report.metrics.map(\.regression) == [false, true, false, false])
    let guarded = try BenchmarkComparison(pairs: Array(pairs.prefix(6)))
    #expect(!guarded.hasRegression)
  }

  @Test("Pair counts are rejected before any work, including overflows of exact sign counts")
  func preflight() async throws {
    for count in [Int.min, 0, 1, 5, 128, Int.max] {
      await #expect(throws: BenchmarkComparison.Failure.invalidPairCount(count)) {
        try await BenchmarkComparison.run(pairs: count) { _ in
          Issue.record("Measurement ran before preflight")
          return [:]
        }
      }
    }
    #expect(throws: BenchmarkComparison.Failure.invalidPairCount(0)) {
      try BenchmarkComparison(pairs: [])
    }
  }

  @Test("Malformed pairs cannot be silently removed from the experiment")
  func invalidPairs() throws {
    let baseline = BenchmarkComparison.Pair(base: ["x": 0], head: ["x": 1], first: .base)
    let valid = Array(repeating: baseline, count: 5)
    let missing = BenchmarkComparison.Pair(base: ["x": 0], head: ["y": 0], first: .head)
    #expect(throws: BenchmarkComparison.Failure.mismatchedMetrics(pair: 6)) {
      try BenchmarkComparison(pairs: valid + [missing])
    }
    for value in [Double.infinity, .nan, -.greatestFiniteMagnitude] {
      let invalid = BenchmarkComparison.Pair(
        base: ["x": .greatestFiniteMagnitude], head: ["x": value], first: .base)
      #expect(throws: BenchmarkComparison.Failure.invalidMeasurement(pair: 6, metric: "x")) {
        try BenchmarkComparison(pairs: valid + [invalid])
      }
    }
    let empty = BenchmarkComparison.Pair(base: [:], head: [:], first: .base)
    #expect(throws: BenchmarkComparison.Failure.emptyMetrics) {
      try BenchmarkComparison(pairs: Array(repeating: empty, count: 6))
    }
  }

  @Test("Balanced randomization preserves pairing and stops immediately on measurement errors")
  func interleaved() async throws {
    var order: [BenchmarkComparison.Variant] = []
    let report = try await BenchmarkComparison.run(pairs: 9) { variant in
      order.append(variant)
      return ["cost": variant == .head ? 4 : 2]
    }
    #expect(order.count == 18)
    #expect((4...5).contains(report.pairs.filter { $0.first == .base }.count))
    for (index, pair) in report.pairs.enumerated() {
      #expect(order[index * 2] == pair.first)
      #expect(order[index * 2 + 1] != pair.first)
      #expect(pair.head["cost"] == 4)
      #expect(pair.base["cost"] == 2)
    }
    #expect(report.hasRegression)
    struct ProbeError: Error {}
    var calls = 0
    await #expect(throws: ProbeError.self) {
      try await BenchmarkComparison.run(pairs: 6) { _ in
        calls += 1
        if calls == 3 { throw ProbeError() }
        return ["cost": 1]
      }
    }
    #expect(calls == 3)
  }
}
