import Testing

@testable import SerenaPerf

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("SerenaPerf", .serialized)
struct SerenaPerfTests {
  @Test("Hard 0-alloc steady-frame CI gate holds across 120 ticks at 120 Hz")
  func steadyFrameZeroAllocationGate() {
    let delta = SerenaBenchmarks.steadyFrameAllocationAudit()
    #if !os(Windows)
      #expect(delta.isZeroNetAllocation)
      #expect(delta.blocksDelta <= 0)
      #expect(delta.bytesDelta <= 0)
      #expect(delta.hasByteCounter || delta.hasBlockCounter)
    #else
      #expect(delta.blocksDelta <= 0)
      #expect(delta.bytesDelta <= 0)
    #endif
  }

  @Test("AllocationGate.measure detects intentional retained heap allocations")
  func allocationGateDetectsHeapAllocations() {
    var retained: [[UInt64]] = []
    retained.reserveCapacity(128)

    let delta = AllocationGate.measure(warmup: 1, iterations: 16) {
      retained.append([UInt64](repeating: 0xDEAD_BEEF, count: 512))
    }

    withExtendedLifetime(retained) {}
    #expect(!delta.isZeroNetAllocation)
    #if !os(Windows)
      #expect(delta.bytesDelta > 0)
      if delta.hasBlockCounter {
        #expect(delta.blocksDelta > 0)
      }
    #endif
  }

  @Test("AllocationGate.processRSSBytes and HeapSnapshot report live positive memory")
  func processRSSAndSnapshot() {
    let rss = AllocationGate.processRSSBytes()
    let snap = AllocationGate.snapshot()
    #expect(rss > 0)
    #expect(snap.residentBytes > 0)
    #if !os(Windows)
      #expect(snap.hasByteCounter || snap.hasBlockCounter)
      if snap.hasByteCounter {
        #expect(snap.bytesInUse > 0)
      }
    #endif
  }

  @Test("AllocationGate.delta handles unsigned subtraction and saturation safely")
  func allocationDeltaEdgeCases() {
    let before = HeapSnapshot(
      blocksInUse: 100,
      bytesInUse: 4_096,
      residentBytes: 1_048_576,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let afterZero = HeapSnapshot(
      blocksInUse: 100,
      bytesInUse: 4_096,
      residentBytes: 1_048_576,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let zeroDelta = AllocationGate.delta(from: before, to: afterZero)
    #expect(zeroDelta.isZeroNetAllocation)
    #expect(zeroDelta.blocksDelta == 0)
    #expect(zeroDelta.bytesDelta == 0)

    let afterFree = HeapSnapshot(
      blocksInUse: 92,
      bytesInUse: 2_048,
      residentBytes: 1_000_000,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let freeDelta = AllocationGate.delta(from: before, to: afterFree)
    #expect(freeDelta.isZeroNetAllocation)
    #expect(freeDelta.blocksDelta == -8)
    #expect(freeDelta.bytesDelta == -2_048)

    let maxSnap = HeapSnapshot(
      blocksInUse: UInt64.max,
      bytesInUse: 0,
      residentBytes: 0,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let minSnap = HeapSnapshot(
      blocksInUse: 0,
      bytesInUse: UInt64.max,
      residentBytes: 0,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let saturated = AllocationGate.delta(from: minSnap, to: maxSnap)
    #expect(saturated.blocksDelta == Int64.max)
    #expect(saturated.bytesDelta == Int64.min)
  }

  @Test("BenchmarkRunner.run, runAsync, percentile interpolation, and budget checks")
  func benchmarkRunnerCore() async {
    #expect(BenchmarkRunner.durationToMilliseconds(.seconds(1)) == 1_000.0)
    #expect(BenchmarkRunner.durationToMilliseconds(.milliseconds(2)) == 2.0)
    #expect(BenchmarkRunner.durationToMilliseconds(.microseconds(500)) == 0.5)

    let odd = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0]
    #expect(BenchmarkRunner.percentile(odd, fraction: 0.0) == 1.0)
    #expect(BenchmarkRunner.percentile(odd, fraction: 0.5) == 4.0)
    #expect(abs(BenchmarkRunner.percentile(odd, fraction: 0.95) - 6.7) < 1e-9)
    #expect(BenchmarkRunner.percentile(odd, fraction: 1.0) == 7.0)

    let even = [10.0, 20.0, 30.0, 40.0]
    #expect(BenchmarkRunner.percentile(even, fraction: 0.5) == 25.0)
    #expect(BenchmarkRunner.percentile([42.0], fraction: 0.95) == 42.0)

    var syncCalls = 0
    let syncResult = BenchmarkRunner.run(
      name: "sync_probe",
      warmup: 2,
      samples: 7,
      budgetMs: 1_000.0
    ) {
      syncCalls += 1
    }
    #expect(syncCalls == 9)
    #expect(syncResult.samples == 7)
    #expect(syncResult.minMs <= syncResult.p50Ms)
    #expect(syncResult.p50Ms <= syncResult.p95Ms)
    #expect(syncResult.p95Ms <= syncResult.maxMs)
    #expect(syncResult.residentBytes > 0)
    #expect(syncResult.passedBudget)

    var asyncCalls = 0
    let asyncResult = await BenchmarkRunner.runAsync(
      name: "async_probe",
      warmup: 1,
      samples: 5,
      budgetMs: 1_000.0
    ) {
      asyncCalls += 1
      await Task.yield()
    }
    #expect(asyncCalls == 6)
    #expect(asyncResult.samples == 5)
    #expect(asyncResult.minMs <= asyncResult.p50Ms)
    #expect(asyncResult.p50Ms <= asyncResult.p95Ms)
    #expect(asyncResult.p95Ms <= asyncResult.maxMs)
    #expect(asyncResult.passedBudget)
  }

  @Test("BenchmarkRunner.formatTable and formatJSON emit clean table and valid RFC 8259 JSON")
  func benchmarkFormatters() throws {
    let sampleResults = [
      BenchmarkResult(
        name: "alpha \"quoted\"\\line\n\u{0007}",
        samples: 7,
        minMs: 0.120,
        p50Ms: 0.155,
        p95Ms: 0.210,
        maxMs: 0.240,
        residentBytes: 16 * 1_048_576,
        budgetMs: 4.0
      ),
      BenchmarkResult(
        name: "over_budget",
        samples: 7,
        minMs: 5.0,
        p50Ms: 6.25,
        p95Ms: 7.5,
        maxMs: 8.0,
        residentBytes: 24 * 1_048_576,
        budgetMs: 4.0
      ),
    ]

    let table = BenchmarkRunner.formatTable(sampleResults)
    #expect(table.contains("| Benchmark"))
    #expect(table.contains("PASS"))
    #expect(table.contains("FAIL"))
    #expect(table.contains("16.00"))
    #expect(table.contains("6.250"))

    let jsonWithoutAudit = BenchmarkRunner.formatJSON(sampleResults)
    #expect(validateRFC8259JSON(jsonWithoutAudit))
    #expect(!jsonWithoutAudit.contains("\"allocationAudit\""))

    let audit = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true
    )
    let json = BenchmarkRunner.formatJSON(sampleResults, allocationAudit: audit)
    #expect(validateRFC8259JSON(json))
    #expect(json.contains("\\\"quoted\\\"\\\\line\\n\\u0007"))

    let decoded = try JSONDecoder().decode(DecodedBenchmarkReport.self, from: Data(json.utf8))
    #expect(!decoded.allPassed)
    #expect(decoded.allocationAudit?.isZeroNetAllocation == true)
    #expect(decoded.allocationAudit?.isZeroAllocation == true)
    #expect(decoded.benchmarks.count == 2)
    #expect(decoded.benchmarks[0].name == sampleResults[0].name)
    #expect(decoded.benchmarks[0].passedBudget)
    #expect(!decoded.benchmarks[1].passedBudget)
  }

  @Test("Smoke runs of thousandSpringQuads, layoutSolve1000Nodes, virtualList, and coldFirstFrame")
  func canonicalBenchmarkSmokeRuns() async {
    let springs = SerenaBenchmarks.benchmarkThousandSpringQuads(samples: 3)
    #expect(springs.name == SerenaBenchmarks.thousandSpringQuadsName)
    #expect(springs.samples == 3)
    #expect(springs.minMs <= springs.p50Ms)
    #expect(springs.p50Ms <= springs.p95Ms)
    #expect(springs.p95Ms <= springs.maxMs)
    #expect(springs.residentBytes > 0)

    let layout = SerenaBenchmarks.benchmarkLayoutSolve1000Nodes(samples: 3)
    #expect(layout.name == SerenaBenchmarks.layoutSolve1000NodesName)
    #expect(layout.samples == 3)
    #expect(layout.minMs <= layout.p50Ms)
    #expect(layout.p50Ms <= layout.maxMs)

    let virtualList = await SerenaBenchmarks.benchmarkMillionRowVirtualList(samples: 3)
    #expect(virtualList.name == SerenaBenchmarks.millionRowVirtualListName)
    #expect(virtualList.samples == 3)
    #expect(virtualList.minMs <= virtualList.p50Ms)
    #expect(virtualList.p50Ms <= virtualList.maxMs)

    let cold = SerenaBenchmarks.benchmarkColdFirstFrame(samples: 3)
    #expect(cold.name == SerenaBenchmarks.coldFirstFrameName)
    #expect(cold.samples == 3)
    #expect(cold.minMs <= cold.p50Ms)
    #expect(cold.p50Ms <= cold.maxMs)

    let filtered = await SerenaBenchmarks.runAll(samples: 1, filter: "layout")
    #expect(filtered.count == 1)
    #expect(filtered.first?.name == SerenaBenchmarks.layoutSolve1000NodesName)
  }

  @Test("1M-row variable-height List benchmark verifies O(log N) seeks and 0-commit scroll")
  func millionRowVariableListSmoke() async {
    let audit = await SerenaBenchmarks.runMillionRowVariableListAudit(samples: 3)
    #expect(audit.maxRealizedRows > 0)
    #expect(audit.maxRealizedRows <= SerenaBenchmarks.virtualListMaxRealizedRows)
    #expect(audit.result.name == SerenaBenchmarks.millionRowVariableListName)
    #expect(audit.result.samples == 3)
    #expect(audit.result.budgetMs == SerenaBenchmarks.millionRowVariableListBudgetMs)
    #expect(audit.result.minMs <= audit.result.p50Ms)
    #expect(audit.result.p50Ms <= audit.result.p95Ms)
    #expect(audit.result.p95Ms <= audit.result.maxMs)
    #expect(audit.result.residentBytes > 0)

    let clamped = await SerenaBenchmarks.benchmarkMillionRowVariableList(samples: 0)
    #expect(clamped.name == SerenaBenchmarks.millionRowVariableListName)
    #expect(clamped.samples == 1)
  }
}

private struct DecodedAudit: Decodable {
  let blocksDelta: Int64
  let bytesDelta: Int64
  let residentDelta: Int64
  let hasBlockCounter: Bool
  let hasByteCounter: Bool
  let isZeroNetAllocation: Bool
  let cumulativeAllocations: UInt64
  let cumulativeAllocatedBytes: UInt64
  let hasCumulativeCounter: Bool
  let isZeroAllocation: Bool
}

private struct DecodedBench: Decodable {
  let name: String
  let samples: Int
  let minMs: Double
  let p50Ms: Double
  let p95Ms: Double
  let maxMs: Double
  let residentBytes: UInt64
  let budgetMs: Double?
  let passedBudget: Bool
}

private struct DecodedBenchmarkReport: Decodable {
  let residentBytes: UInt64
  let residentMiB: Double
  let allPassed: Bool
  let allocationAudit: DecodedAudit?
  let benchmarks: [DecodedBench]
}

/// Minimal strict RFC 8259 recursive-descent JSON validator (zero Foundation dependency).
internal func validateRFC8259JSON(_ text: String) -> Bool {
  var parser = StrictJSONValidator(bytes: Array(text.utf8))
  parser.skipWhitespace()
  guard parser.parseValue() else {
    return false
  }
  parser.skipWhitespace()
  return parser.cursor == parser.bytes.count
}

private struct StrictJSONValidator {
  let bytes: [UInt8]
  var cursor = 0

  mutating func skipWhitespace() {
    while cursor < bytes.count {
      let b = bytes[cursor]
      if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
        cursor += 1
      } else {
        break
      }
    }
  }

  mutating func parseValue() -> Bool {
    skipWhitespace()
    guard cursor < bytes.count else {
      return false
    }
    switch bytes[cursor] {
    case 0x7B:
      return parseObject()
    case 0x5B:
      return parseArray()
    case 0x22:
      return parseString()
    case 0x74:
      return consumeLiteral("true")
    case 0x66:
      return consumeLiteral("false")
    case 0x6E:
      return consumeLiteral("null")
    case 0x2D, 0x30...0x39:
      return parseNumber()
    default:
      return false
    }
  }

  private mutating func parseObject() -> Bool {
    cursor += 1
    skipWhitespace()
    if cursor < bytes.count && bytes[cursor] == 0x7D {
      cursor += 1
      return true
    }
    while true {
      skipWhitespace()
      guard cursor < bytes.count && bytes[cursor] == 0x22 && parseString() else {
        return false
      }
      skipWhitespace()
      guard cursor < bytes.count && bytes[cursor] == 0x3A else {
        return false
      }
      cursor += 1
      guard parseValue() else {
        return false
      }
      skipWhitespace()
      guard cursor < bytes.count else {
        return false
      }
      if bytes[cursor] == 0x7D {
        cursor += 1
        return true
      }
      guard bytes[cursor] == 0x2C else {
        return false
      }
      cursor += 1
    }
  }

  private mutating func parseArray() -> Bool {
    cursor += 1
    skipWhitespace()
    if cursor < bytes.count && bytes[cursor] == 0x5D {
      cursor += 1
      return true
    }
    while true {
      guard parseValue() else {
        return false
      }
      skipWhitespace()
      guard cursor < bytes.count else {
        return false
      }
      if bytes[cursor] == 0x5D {
        cursor += 1
        return true
      }
      guard bytes[cursor] == 0x2C else {
        return false
      }
      cursor += 1
    }
  }

  private mutating func parseString() -> Bool {
    cursor += 1
    while cursor < bytes.count {
      let b = bytes[cursor]
      if b == 0x22 {
        cursor += 1
        return true
      }
      if b < 0x20 {
        return false
      }
      if b == 0x5C {
        cursor += 1
        guard cursor < bytes.count else {
          return false
        }
        let esc = bytes[cursor]
        cursor += 1
        if esc == 0x75 {
          guard cursor + 4 <= bytes.count else {
            return false
          }
          for _ in 0..<4 {
            guard isHexDigit(bytes[cursor]) else {
              return false
            }
            cursor += 1
          }
        } else if !isSimpleEscape(esc) {
          return false
        }
      } else {
        cursor += 1
      }
    }
    return false
  }

  private mutating func parseNumber() -> Bool {
    if bytes[cursor] == 0x2D {
      cursor += 1
    }
    guard cursor < bytes.count else {
      return false
    }
    if bytes[cursor] == 0x30 {
      cursor += 1
    } else if bytes[cursor] >= 0x31 && bytes[cursor] <= 0x39 {
      while cursor < bytes.count && isDigit(bytes[cursor]) {
        cursor += 1
      }
    } else {
      return false
    }
    if cursor < bytes.count && bytes[cursor] == 0x2E {
      cursor += 1
      guard cursor < bytes.count && isDigit(bytes[cursor]) else {
        return false
      }
      while cursor < bytes.count && isDigit(bytes[cursor]) {
        cursor += 1
      }
    }
    if cursor < bytes.count && (bytes[cursor] == 0x65 || bytes[cursor] == 0x45) {
      cursor += 1
      if cursor < bytes.count && (bytes[cursor] == 0x2B || bytes[cursor] == 0x2D) {
        cursor += 1
      }
      guard cursor < bytes.count && isDigit(bytes[cursor]) else {
        return false
      }
      while cursor < bytes.count && isDigit(bytes[cursor]) {
        cursor += 1
      }
    }
    return true
  }

  private mutating func consumeLiteral(_ literal: StaticString) -> Bool {
    let expected = Array(literal.description.utf8)
    guard cursor + expected.count <= bytes.count else {
      return false
    }
    for offset in 0..<expected.count where bytes[cursor + offset] != expected[offset] {
      return false
    }
    cursor += expected.count
    return true
  }

  private func isDigit(_ b: UInt8) -> Bool {
    b >= 0x30 && b <= 0x39
  }

  private func isHexDigit(_ b: UInt8) -> Bool {
    isDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
  }

  private func isSimpleEscape(_ b: UInt8) -> Bool {
    b == 0x22 || b == 0x5C || b == 0x2F || b == 0x62 || b == 0x66 || b == 0x6E || b == 0x72
      || b == 0x74
  }
}
