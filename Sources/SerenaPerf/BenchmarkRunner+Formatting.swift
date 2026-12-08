#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension BenchmarkRunner {
  /// Formats `results` as an aligned GitHub-flavored Markdown / ASCII terminal table.
  public static func formatTable(_ results: [BenchmarkResult]) -> String {
    let headers = [
      "Benchmark",
      "Samples",
      "Min (ms)",
      "p50 (ms)",
      "p95 (ms)",
      "Max (ms)",
      "RSS (MiB)",
      "Budget (ms)",
      "Status",
    ]
    let rightAligned = [false, true, true, true, true, true, true, true, false]
    let rows = results.map { tableCells(for: $0) }
    let widths = columnWidths(headers: headers, rows: rows)

    var lines: [String] = []
    lines.reserveCapacity(rows.count + 2)
    lines.append(formatRow(headers, widths: widths, rightAligned: rightAligned))
    lines.append(formatSeparator(widths: widths, rightAligned: rightAligned))
    for row in rows {
      lines.append(formatRow(row, widths: widths, rightAligned: rightAligned))
    }
    return lines.joined(separator: "\n")
  }

  /// Formats `results` as a deterministic RFC 8259 JSON document.
  public static func formatJSON(_ results: [BenchmarkResult]) -> String {
    formatJSON(results, allocationAudit: nil)
  }

  /// Formats `results` and an optional steady-frame `allocationAudit` as a deterministic
  /// RFC 8259 JSON document.
  public static func formatJSON(
    _ results: [BenchmarkResult],
    allocationAudit: AllocationDelta?
  ) -> String {
    let liveRSS = AllocationGate.processRSSBytes()
    let budgetsPassed = results.allSatisfy(\.passedBudget)
    let allocPassed = allocationAudit?.isZeroAllocation ?? true
    let report = BenchmarkJSONReport(
      residentBytes: liveRSS,
      residentMiB: roundJSONNumber(bytesToMiB(liveRSS), places: 2),
      allPassed: budgetsPassed && allocPassed,
      allocationAudit: allocationAudit.map(AllocationAuditJSON.init),
      benchmarks: results.map(BenchmarkJSONItem.init)
    )
    return encodePrettyJSON(report)
  }

  /// Formats a byte count in mebibytes (`MiB`) to two decimal places.
  public static func formatMiB(_ bytes: UInt64) -> String {
    formatDecimal(bytesToMiB(bytes), places: 2)
  }

  /// Formats a finite `Double` with a fixed number of fractional digits.
  public static func formatDecimal(_ value: Double, places: Int) -> String {
    let safePlaces = min(max(places, 0), 9)
    guard value.isFinite else {
      if safePlaces == 0 {
        return "0"
      }
      return "0." + String(repeating: "0", count: safePlaces)
    }
    let scale = powerOfTen(safePlaces)
    let scaledDouble = (abs(value) * Double(scale)).rounded()
    let maxRepresentable = Double(UInt64.max / 2)
    guard scaledDouble.isFinite && scaledDouble < maxRepresentable else {
      return "\(value)"
    }
    let scaled = UInt64(scaledDouble)
    let sign = (value < 0.0 && scaled != 0) ? "-" : ""
    if safePlaces == 0 {
      return "\(sign)\(scaled)"
    }
    let whole = scaled / scale
    let fraction = scaled % scale
    let rawFraction = String(fraction)
    let paddingCount = max(0, safePlaces - rawFraction.count)
    let paddedFraction = String(repeating: "0", count: paddingCount) + rawFraction
    return "\(sign)\(whole).\(paddedFraction)"
  }

  internal static func encodePrettyJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value) else {
      return "{}"
    }
    return String(decoding: data, as: UTF8.self)
  }

  internal static func roundJSONNumber(_ value: Double, places: Int) -> Double {
    guard value.isFinite else {
      return 0.0
    }
    let safePlaces = min(max(places, 0), 9)
    let scale = Double(powerOfTen(safePlaces))
    let scaled = (value * scale).rounded()
    guard scaled.isFinite else {
      return 0.0
    }
    let rounded = scaled / scale
    return rounded == 0.0 ? 0.0 : rounded
  }

  internal static func bytesToMiB(_ bytes: UInt64) -> Double {
    Double(bytes) / 1_048_576.0
  }

  private static func powerOfTen(_ exponent: Int) -> UInt64 {
    var result: UInt64 = 1
    for _ in 0..<exponent {
      result *= 10
    }
    return result
  }

  internal static func formatTableMetric(_ value: Double, places: Int) -> String {
    if value.isNaN {
      return "NaN"
    }
    if !value.isFinite {
      return value > 0.0 ? "Inf" : "-Inf"
    }
    return formatDecimal(value, places: places)
  }

  internal static func sanitizeTableCell(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x0A, 0x0D, 0x00..<0x20:
        out.append(" ")
      case 0x7C:
        out.append("/")
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func tableCells(for result: BenchmarkResult) -> [String] {
    let budgetCell: String
    let statusCell: String
    if let budget = result.budgetMs {
      if budget.isFinite && budget > 0.0 {
        budgetCell = formatDecimal(budget, places: 2)
        statusCell = result.passedBudget ? "PASS" : "FAIL"
      } else {
        budgetCell = "invalid"
        statusCell = "FAIL"
      }
    } else {
      budgetCell = "-"
      statusCell = "-"
    }
    return [
      sanitizeTableCell(result.name),
      "\(result.samples)",
      formatTableMetric(result.minMs, places: 3),
      formatTableMetric(result.p50Ms, places: 3),
      formatTableMetric(result.p95Ms, places: 3),
      formatTableMetric(result.maxMs, places: 3),
      formatMiB(result.residentBytes),
      budgetCell,
      statusCell,
    ]
  }

  internal static func columnWidths(headers: [String], rows: [[String]]) -> [Int] {
    var widths = headers.map(\.count)
    for row in rows {
      for (index, cell) in row.enumerated() where index < widths.count {
        widths[index] = max(widths[index], cell.count)
      }
    }
    return widths
  }

  internal static func formatRow(
    _ cells: [String],
    widths: [Int],
    rightAligned: [Bool]
  ) -> String {
    var parts: [String] = []
    parts.reserveCapacity(cells.count)
    for (index, cell) in cells.enumerated() {
      let width = widths[index]
      let pad = String(repeating: " ", count: max(0, width - cell.count))
      if rightAligned[index] {
        parts.append(pad + cell)
      } else {
        parts.append(cell + pad)
      }
    }
    return "| " + parts.joined(separator: " | ") + " |"
  }

  internal static func formatSeparator(widths: [Int], rightAligned: [Bool]) -> String {
    var parts: [String] = []
    parts.reserveCapacity(widths.count)
    for (index, width) in widths.enumerated() {
      let dashes = String(repeating: "-", count: max(3, width))
      if rightAligned[index] {
        parts.append(String(dashes.dropLast()) + ":")
      } else {
        parts.append(dashes)
      }
    }
    return "| " + parts.joined(separator: " | ") + " |"
  }
}

private struct BenchmarkJSONReport: Encodable {
  let residentBytes: UInt64
  let residentMiB: Double
  let allPassed: Bool
  let allocationAudit: AllocationAuditJSON?
  let benchmarks: [BenchmarkJSONItem]
}

private struct AllocationAuditJSON: Encodable {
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

  init(_ audit: AllocationDelta) {
    self.blocksDelta = audit.blocksDelta
    self.bytesDelta = audit.bytesDelta
    self.residentDelta = audit.residentDelta
    self.hasBlockCounter = audit.hasBlockCounter
    self.hasByteCounter = audit.hasByteCounter
    self.isZeroNetAllocation = audit.isZeroNetAllocation
    self.cumulativeAllocations = audit.cumulativeAllocations
    self.cumulativeAllocatedBytes = audit.cumulativeAllocatedBytes
    self.hasCumulativeCounter = audit.hasCumulativeCounter
    self.isZeroAllocation = audit.isZeroAllocation
  }
}

private struct BenchmarkJSONItem: Encodable {
  let name: String
  let samples: Int
  let minMs: Double
  let p50Ms: Double
  let p95Ms: Double
  let maxMs: Double
  let residentBytes: UInt64
  let budgetMs: Double?
  let passedBudget: Bool

  enum CodingKeys: String, CodingKey {
    case name
    case samples
    case minMs
    case p50Ms
    case p95Ms
    case maxMs
    case residentBytes
    case budgetMs
    case passedBudget
  }

  init(_ result: BenchmarkResult) {
    self.name = result.name
    self.samples = result.samples
    self.minMs = BenchmarkRunner.roundJSONNumber(result.minMs, places: 3)
    self.p50Ms = BenchmarkRunner.roundJSONNumber(result.p50Ms, places: 3)
    self.p95Ms = BenchmarkRunner.roundJSONNumber(result.p95Ms, places: 3)
    self.maxMs = BenchmarkRunner.roundJSONNumber(result.maxMs, places: 3)
    self.residentBytes = result.residentBytes
    if let budget = result.budgetMs, budget.isFinite && budget > 0.0 {
      self.budgetMs = BenchmarkRunner.roundJSONNumber(budget, places: 3)
    } else {
      self.budgetMs = nil
    }
    self.passedBudget = result.passedBudget
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(name, forKey: .name)
    try container.encode(samples, forKey: .samples)
    try container.encode(minMs, forKey: .minMs)
    try container.encode(p50Ms, forKey: .p50Ms)
    try container.encode(p95Ms, forKey: .p95Ms)
    try container.encode(maxMs, forKey: .maxMs)
    try container.encode(residentBytes, forKey: .residentBytes)
    if let budgetMs {
      try container.encode(budgetMs, forKey: .budgetMs)
    } else {
      try container.encodeNil(forKey: .budgetMs)
    }
    try container.encode(passedBudget, forKey: .passedBudget)
  }
}
