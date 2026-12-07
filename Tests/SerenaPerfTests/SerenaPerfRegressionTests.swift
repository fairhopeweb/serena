import SerenaPerf
import Testing

extension SerenaPerfTests {
  @Test("AllocationDelta.isZeroNetAllocation enforces active counter matrix")
  func allocationDeltaCounterMatrix() {
    let noCountersZero = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    #expect(!noCountersZero.hasAnyAllocatorCounter)
    #expect(!noCountersZero.isZeroNetAllocation)

    let noCountersNegative = AllocationDelta(
      blocksDelta: -4,
      bytesDelta: -128,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    #expect(!noCountersNegative.isZeroNetAllocation)

    let linuxByteZero = AllocationDelta(
      blocksDelta: 99,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(linuxByteZero.hasAnyAllocatorCounter)
    #expect(linuxByteZero.isZeroNetAllocation)

    let linuxByteNeg = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: -64,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(linuxByteNeg.isZeroNetAllocation)

    let linuxBytePos = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 64,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true
    )
    #expect(!linuxBytePos.isZeroNetAllocation)

    let blockOnlyZero = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 256,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: false
    )
    #expect(blockOnlyZero.hasAnyAllocatorCounter)
    #expect(blockOnlyZero.isZeroNetAllocation)

    let blockOnlyPos = AllocationDelta(
      blocksDelta: 1,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: false
    )
    #expect(!blockOnlyPos.isZeroNetAllocation)

    let bothBlockPos = AllocationDelta(
      blocksDelta: 1,
      bytesDelta: -64,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    #expect(!bothBlockPos.isZeroNetAllocation)
  }

  @Test("AllocationGate.measure clamps iterations >= 1 and detects >= 256 KiB allocations")
  func largeAllocationDetectionAndIterationClamp() {
    var retained: [[UInt64]] = []
    retained.reserveCapacity(8)
    var calls = 0

    let delta = AllocationGate.measure(warmup: 0, iterations: 0) {
      calls += 1
      retained.append([UInt64](repeating: 1, count: 65_536))
    }

    withExtendedLifetime(retained) {}
    #expect(calls == 1)
    #expect(!delta.isZeroNetAllocation)
    #if !os(Windows)
      #expect(delta.hasAnyAllocatorCounter)
      if delta.hasByteCounter {
        #expect(delta.bytesDelta >= 512 * 1_024)
      }
      if delta.hasBlockCounter {
        #expect(delta.blocksDelta > 0)
      }
    #endif
  }

  @Test("BenchmarkRunner.percentile handles empty, out-of-range, and non-finite inputs")
  func percentileEdgeCases() {
    #expect(BenchmarkRunner.percentile([], fraction: 0.5) == 0.0)
    let samples = [2.0, 4.0, 8.0, 16.0]
    #expect(BenchmarkRunner.percentile(samples, fraction: -0.5) == 2.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: 1.5) == 16.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: .nan) == 2.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: .infinity) == 16.0)
    #expect(BenchmarkRunner.percentile(samples, fraction: -.infinity) == 2.0)

    let withInf = [1.0, Double.infinity]
    let p0 = BenchmarkRunner.percentile(withInf, fraction: 0.0)
    #expect(p0 == 1.0)
    #expect(!p0.isNaN)
    #expect(BenchmarkRunner.percentile(withInf, fraction: 1.0) == Double.infinity)
  }

  @Test("BenchmarkResult strictly validates positive finite budgets")
  func benchmarkResultBudgetValidation() {
    let noBudget = BenchmarkResult(
      name: "info",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: nil
    )
    #expect(noBudget.passedBudget)

    let zeroBudget = BenchmarkResult(
      name: "zero_budget",
      samples: 7,
      minMs: 0.0,
      p50Ms: 0.0,
      p95Ms: 0.0,
      maxMs: 0.0,
      residentBytes: 1_024,
      budgetMs: 0.0
    )
    #expect(!zeroBudget.passedBudget)

    let negBudget = BenchmarkResult(
      name: "neg_budget",
      samples: 7,
      minMs: 0.0,
      p50Ms: 0.0,
      p95Ms: 0.0,
      maxMs: 0.0,
      residentBytes: 1_024,
      budgetMs: -1.0
    )
    #expect(!negBudget.passedBudget)

    let nanBudget = BenchmarkResult(
      name: "nan_budget",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: .nan
    )
    #expect(!nanBudget.passedBudget)

    let infBudget = BenchmarkResult(
      name: "inf_budget",
      samples: 7,
      minMs: 0.1,
      p50Ms: 0.2,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: .infinity
    )
    #expect(!infBudget.passedBudget)

    let nanP50 = BenchmarkResult(
      name: "nan_p50",
      samples: 7,
      minMs: 0.1,
      p50Ms: .nan,
      p95Ms: 0.3,
      maxMs: 0.4,
      residentBytes: 1_024,
      budgetMs: 4.0
    )
    #expect(!nanP50.passedBudget)
  }

  @Test("formatTable and formatJSON handle control chars 0x00...0x1F and non-finite metrics")
  func formattersControlCharsAndNonFinite() {
    var allControls = "ctrl|"
    for code in UInt32(0x00)...UInt32(0x1F) {
      if let scalar = UnicodeScalar(code) {
        allControls.unicodeScalars.append(scalar)
      }
    }
    allControls += "end\u{2028}\u{2029}"

    let results = [
      BenchmarkResult(
        name: allControls,
        samples: 7,
        minMs: .nan,
        p50Ms: .infinity,
        p95Ms: -.infinity,
        maxMs: 1.5,
        residentBytes: 8 * 1_048_576,
        budgetMs: 0.0
      ),
      BenchmarkResult(
        name: "neg_budget",
        samples: 3,
        minMs: 0.1,
        p50Ms: 0.2,
        p95Ms: 0.3,
        maxMs: 0.4,
        residentBytes: 4 * 1_048_576,
        budgetMs: -2.0
      ),
    ]

    let table = BenchmarkRunner.formatTable(results)
    let lines = table.split(separator: "\n", omittingEmptySubsequences: false)
    #expect(lines.count == 4)
    #expect(table.contains("NaN"))
    #expect(table.contains("Inf"))
    #expect(table.contains("-Inf"))
    #expect(table.contains("invalid"))
    #expect(table.contains("FAIL"))

    let json = BenchmarkRunner.formatJSON(results)
    #expect(validateRFC8259JSON(json))
    #expect(json.contains("\\u0000"))
    #expect(json.contains("\\u001f"))
    #expect(json.contains("\\u2028"))
    #expect(json.contains("\\u2029"))
    #expect(json.contains("\"budgetMs\": null"))
    #expect(json.contains("\"allPassed\": false"))
  }

  @Test("BenchCLIOptions.parse validates flags, values, and exit codes")
  func cliOptionsParsing() throws {
    let defaults = try BenchCLIOptions.parse(["serena-bench"])
    #expect(defaults == BenchCLIOptions())

    let help = try BenchCLIOptions.parse(["serena-bench", "--help"])
    #expect(help.showHelp)
    let shortHelp = try BenchCLIOptions.parse(["serena-bench", "-h"])
    #expect(shortHelp.showHelp)

    let combined = try BenchCLIOptions.parse([
      "serena-bench", "--samples=3", "--filter", "spring", "--json", "--check-alloc",
    ])
    #expect(combined.samples == 3)
    #expect(combined.filter == "spring")
    #expect(combined.json)
    #expect(combined.checkAlloc)

    let eqFilter = try BenchCLIOptions.parse(["serena-bench", "--samples", "5", "--filter=layout"])
    #expect(eqFilter.samples == 5)
    #expect(eqFilter.filter == "layout")

    expectCLIError(["serena-bench", "--samples", "0"], expected: .invalidSamples("0"))
    expectCLIError(["serena-bench", "--samples", "-1"], expected: .invalidSamples("-1"))
    expectCLIError(["serena-bench", "--samples", "abc"], expected: .invalidSamples("abc"))
    expectCLIError(["serena-bench", "--samples=0"], expected: .invalidSamples("0"))
    expectCLIError(["serena-bench", "--samples"], expected: .missingValue("--samples"))
    expectCLIError(["serena-bench", "--filter"], expected: .missingValue("--filter"))
    expectCLIError(["serena-bench", "--bogus"], expected: .unknownArgument("--bogus"))

    let gateDelta = AllocationDelta(
      blocksDelta: 2,
      bytesDelta: 128,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: false
    )
    let gateErr = BenchCLIError.allocationGateFailed(gateDelta)
    #expect(gateErr.exitCode == 1)
    #expect(gateErr.description.contains("hasBlockCounter=false"))
    #expect(gateErr.description.contains("hasByteCounter=false"))
  }

  @Test("SerenaBenchmarks.runAll filters nil, empty, case-insensitive, and unmatched queries")
  func runAllFiltering() async {
    let none = await SerenaBenchmarks.runAll(samples: 1, filter: "no_such_bench")
    #expect(none.isEmpty)

    let springUpper = await SerenaBenchmarks.runAll(samples: 1, filter: "SPRING")
    #expect(springUpper.count == 1)
    #expect(springUpper.first?.name == SerenaBenchmarks.thousandSpringQuadsName)

    let variableFilter = await SerenaBenchmarks.runAll(samples: 1, filter: "variable_list")
    #expect(variableFilter.count == 1)
    #expect(variableFilter.first?.name == SerenaBenchmarks.millionRowVariableListName)

    let allEmpty = await SerenaBenchmarks.runAll(samples: 1, filter: "")
    #expect(allEmpty.count == 5)

    let allNil = await SerenaBenchmarks.runAll(samples: 1, filter: nil)
    #expect(allNil.count == 5)
  }

  private func expectCLIError(_ args: [String], expected: BenchCLIError) {
    do {
      _ = try BenchCLIOptions.parse(args)
      Issue.record("Expected BenchCLIError \(expected) for \(args)")
    } catch {
      #expect(error == expected)
      #expect(error.exitCode == 2)
    }
  }
}
