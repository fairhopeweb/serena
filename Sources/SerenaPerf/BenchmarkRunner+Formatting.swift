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

  /// Formats `results` as a pure-Swift RFC 8259 JSON document with zero `Foundation` dependency.
  public static func formatJSON(_ results: [BenchmarkResult]) -> String {
    formatJSON(results, allocationAudit: nil)
  }

  /// Formats `results` and an optional steady-frame `allocationAudit` as a pure-Swift RFC 8259
  /// JSON document with zero `Foundation` dependency.
  public static func formatJSON(
    _ results: [BenchmarkResult],
    allocationAudit: AllocationDelta?
  ) -> String {
    let liveRSS = AllocationGate.processRSSBytes()
    let budgetsPassed = results.allSatisfy(\.passedBudget)
    let allocPassed = allocationAudit?.isZeroNetAllocation ?? true
    let allPassed = budgetsPassed && allocPassed

    var out = ""
    out.reserveCapacity(256 + results.count * 220)
    out += "{\n"
    out += "  \"residentBytes\": \(liveRSS),\n"
    out += "  \"residentMiB\": \(formatJSONNumber(bytesToMiB(liveRSS), places: 2)),\n"
    out += "  \"allPassed\": \(allPassed ? "true" : "false"),\n"
    if let audit = allocationAudit {
      appendAllocationAuditJSON(audit, into: &out)
    }
    out += "  \"benchmarks\": ["
    if results.isEmpty {
      out += "]\n"
    } else {
      out += "\n"
      for (index, result) in results.enumerated() {
        appendResultJSON(result, isLast: index == results.count - 1, into: &out)
      }
      out += "  ]\n"
    }
    out += "}"
    return out
  }

  /// Formats a byte count in mebibytes (`MiB`) to two decimal places without `Foundation`.
  public static func formatMiB(_ bytes: UInt64) -> String {
    formatDecimal(bytesToMiB(bytes), places: 2)
  }

  /// Formats a finite `Double` with a fixed number of fractional digits without `Foundation`.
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

  /// Escapes `text` as a double-quoted RFC 8259 JSON string literal.
  public static func escapeJSONString(_ text: String) -> String {
    let hexDigits: [Character] = [
      "0", "1", "2", "3", "4", "5", "6", "7",
      "8", "9", "a", "b", "c", "d", "e", "f",
    ]
    var out = "\""
    out.reserveCapacity(text.utf8.count + 2)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22:
        out += "\\\""
      case 0x5C:
        out += "\\\\"
      case 0x08:
        out += "\\b"
      case 0x0C:
        out += "\\f"
      case 0x0A:
        out += "\\n"
      case 0x0D:
        out += "\\r"
      case 0x09:
        out += "\\t"
      case 0x00..<0x20:
        let hi = Int((scalar.value >> 4) & 0xF)
        let lo = Int(scalar.value & 0xF)
        out += "\\u00\(hexDigits[hi])\(hexDigits[lo])"
      case 0x2028:
        out += "\\u2028"
      case 0x2029:
        out += "\\u2029"
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
    return out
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

  internal static func formatJSONNumber(_ value: Double, places: Int) -> String {
    guard value.isFinite else {
      return "0"
    }
    return formatDecimal(value, places: places)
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

  private static func appendAllocationAuditJSON(_ audit: AllocationDelta, into out: inout String) {
    out += "  \"allocationAudit\": {\n"
    out += "    \"blocksDelta\": \(audit.blocksDelta),\n"
    out += "    \"bytesDelta\": \(audit.bytesDelta),\n"
    out += "    \"residentDelta\": \(audit.residentDelta),\n"
    out += "    \"hasBlockCounter\": \(audit.hasBlockCounter ? "true" : "false"),\n"
    out += "    \"hasByteCounter\": \(audit.hasByteCounter ? "true" : "false"),\n"
    out += "    \"isZeroNetAllocation\": \(audit.isZeroNetAllocation ? "true" : "false")\n"
    out += "  },\n"
  }

  private static func appendResultJSON(
    _ result: BenchmarkResult,
    isLast: Bool,
    into out: inout String
  ) {
    out += "    {\n"
    out += "      \"name\": \(escapeJSONString(result.name)),\n"
    out += "      \"samples\": \(result.samples),\n"
    out += "      \"minMs\": \(formatJSONNumber(result.minMs, places: 3)),\n"
    out += "      \"p50Ms\": \(formatJSONNumber(result.p50Ms, places: 3)),\n"
    out += "      \"p95Ms\": \(formatJSONNumber(result.p95Ms, places: 3)),\n"
    out += "      \"maxMs\": \(formatJSONNumber(result.maxMs, places: 3)),\n"
    out += "      \"residentBytes\": \(result.residentBytes),\n"
    if let budget = result.budgetMs, budget.isFinite && budget > 0.0 {
      out += "      \"budgetMs\": \(formatJSONNumber(budget, places: 3)),\n"
    } else {
      out += "      \"budgetMs\": null,\n"
    }
    out += "      \"passedBudget\": \(result.passedBudget ? "true" : "false")\n"
    out += isLast ? "    }\n" : "    },\n"
  }
}
