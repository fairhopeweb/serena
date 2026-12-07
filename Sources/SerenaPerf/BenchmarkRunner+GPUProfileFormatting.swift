private import SerenaRuntime

extension BenchmarkRunner {
  /// Formats `report` as an aligned GitHub-flavored Markdown GPU profile summary and table.
  public static func formatGPUProfileTable(_ report: GPUProfileReport) -> String {
    let adapter = Self.sanitizeTableCell(report.adapterName)
    let backend = Self.sanitizeTableCell(report.backendKind)
    let coldInit = Self.formatTableMetric(report.coldInitMs, places: 3)
    let preMiB = Self.formatMiB(report.preGPURssBytes)
    let postMiB = Self.formatMiB(report.postGPURssBytes)
    let deltaMiB = Self.formatSignedMiB(report.gpuRssDeltaBytes)
    let finalMiB = Self.formatMiB(report.finalRssBytes)

    var lines = [
      "Adapter: \(adapter) (\(backend), hardware=\(report.isUsingHardwareGPU), "
        + "timestamps=\(report.supportsTimestampQueries))",
      "Cold init + first frame: \(coldInit) ms",
      "Process RSS: pre-GPU \(preMiB) MiB -> post-GPU \(postMiB) MiB "
        + "(delta \(deltaMiB) MiB), final \(finalMiB) MiB",
      "",
    ]

    let headers = [
      "Workload",
      "Frames",
      "p50 (ms)",
      "p95 (ms)",
      "Encode",
      "Upload",
      "Submit",
      "Readback",
      "Inst",
      "Layers",
      "CmdBuf",
      "Draws",
      "RSS (MiB)",
    ]
    let rightAligned = [
      false, true, true, true, true, true, true, true, true, true, true, true, true,
    ]
    let rows = report.workloads.map { Self.gpuProfileTableCells(for: $0) }
    let widths = Self.columnWidths(headers: headers, rows: rows)

    lines.append(Self.formatRow(headers, widths: widths, rightAligned: rightAligned))
    lines.append(Self.formatSeparator(widths: widths, rightAligned: rightAligned))
    for row in rows {
      lines.append(Self.formatRow(row, widths: widths, rightAligned: rightAligned))
    }
    return lines.joined(separator: "\n")
  }

  /// Formats `report` as a pure-Swift RFC 8259 JSON document with zero `Foundation` dependency.
  public static func formatGPUProfileJSON(_ report: GPUProfileReport) -> String {
    var out = ""
    out.reserveCapacity(384 + report.workloads.count * 420)
    out += "{\n"
    out += "  \"adapterName\": \(Self.escapeJSONString(report.adapterName)),\n"
    out += "  \"backendKind\": \(Self.escapeJSONString(report.backendKind)),\n"
    let tsFlag = report.supportsTimestampQueries ? "true" : "false"
    let hwFlag = report.isUsingHardwareGPU ? "true" : "false"
    out += "  \"supportsTimestampQueries\": \(tsFlag),\n"
    out += "  \"isUsingHardwareGPU\": \(hwFlag),\n"
    out += "  \"coldInitMs\": \(Self.formatJSONNumber(report.coldInitMs, places: 3)),\n"
    out += "  \"preGPURssBytes\": \(report.preGPURssBytes),\n"
    out += "  \"postGPURssBytes\": \(report.postGPURssBytes),\n"
    out += "  \"gpuRssDeltaBytes\": \(report.gpuRssDeltaBytes),\n"
    out += "  \"finalRssBytes\": \(report.finalRssBytes),\n"
    out += "  \"workloads\": ["
    if report.workloads.isEmpty {
      out += "]\n"
    } else {
      out += "\n"
      for (index, workload) in report.workloads.enumerated() {
        Self.appendGPUWorkloadJSON(
          workload,
          isLast: index == report.workloads.count - 1,
          into: &out
        )
      }
      out += "  ]\n"
    }
    out += "}"
    return out
  }

  private static func formatSignedMiB(_ deltaBytes: Int64) -> String {
    let mib = Double(deltaBytes) / 1_048_576.0
    let formatted = Self.formatDecimal(mib, places: 2)
    return deltaBytes > 0 ? "+\(formatted)" : formatted
  }

  private static func gpuProfileTableCells(for workload: GPUProfileWorkloadReport) -> [String] {
    let s = workload.summary
    return [
      Self.sanitizeTableCell(workload.name),
      "\(workload.frames)",
      Self.formatTableMetric(s.p50TotalMs, places: 3),
      Self.formatTableMetric(s.p95TotalMs, places: 3),
      Self.formatTableMetric(s.p50EncodeMs, places: 3),
      Self.formatTableMetric(s.p50UploadMs, places: 3),
      Self.formatTableMetric(s.p50GpuSubmitMs, places: 3),
      Self.formatTableMetric(s.p50ReadbackMs, places: 3),
      Self.formatTableMetric(s.avgInstances, places: 1),
      Self.formatTableMetric(s.avgLayerPasses, places: 1),
      Self.formatTableMetric(s.avgCommandBuffers, places: 1),
      Self.formatTableMetric(s.avgDrawCalls, places: 1),
      Self.formatMiB(workload.residentBytes),
    ]
  }

  private static func appendGPUWorkloadJSON(
    _ workload: GPUProfileWorkloadReport,
    isLast: Bool,
    into out: inout String
  ) {
    let s = workload.summary
    let tsFlag = s.supportsTimestampQueries ? "true" : "false"
    let hwFlag = s.isUsingHardwareGPU ? "true" : "false"
    out += "    {\n"
    out += "      \"name\": \(Self.escapeJSONString(workload.name)),\n"
    out += "      \"frames\": \(workload.frames),\n"
    out += "      \"residentBytes\": \(workload.residentBytes),\n"
    out += "      \"sampleCount\": \(s.sampleCount),\n"
    out += "      \"totalFramesRecorded\": \(s.totalFramesRecorded),\n"
    out += "      \"p50TotalMs\": \(Self.formatJSONNumber(s.p50TotalMs, places: 3)),\n"
    out += "      \"p95TotalMs\": \(Self.formatJSONNumber(s.p95TotalMs, places: 3)),\n"
    out += "      \"p50LowerMs\": \(Self.formatJSONNumber(s.p50LowerMs, places: 3)),\n"
    out += "      \"p50LayoutMs\": \(Self.formatJSONNumber(s.p50LayoutMs, places: 3)),\n"
    out += "      \"p50EncodeMs\": \(Self.formatJSONNumber(s.p50EncodeMs, places: 3)),\n"
    out += "      \"p50UploadMs\": \(Self.formatJSONNumber(s.p50UploadMs, places: 3)),\n"
    out += "      \"p50GpuSubmitMs\": \(Self.formatJSONNumber(s.p50GpuSubmitMs, places: 3)),\n"
    out += "      \"p50ReadbackMs\": \(Self.formatJSONNumber(s.p50ReadbackMs, places: 3)),\n"
    out += "      \"avgInstances\": \(Self.formatJSONNumber(s.avgInstances, places: 2)),\n"
    out += "      \"avgLayerPasses\": \(Self.formatJSONNumber(s.avgLayerPasses, places: 2)),\n"
    out +=
      "      \"avgCommandBuffers\": \(Self.formatJSONNumber(s.avgCommandBuffers, places: 2)),\n"
    out += "      \"avgDrawCalls\": \(Self.formatJSONNumber(s.avgDrawCalls, places: 2)),\n"
    out += "      \"skippedFrames\": \(s.skippedFrames),\n"
    out += "      \"adapterName\": \(Self.escapeJSONString(s.adapterName)),\n"
    out += "      \"backendKind\": \(Self.escapeJSONString(s.backendKind)),\n"
    out += "      \"supportsTimestampQueries\": \(tsFlag),\n"
    out += "      \"isUsingHardwareGPU\": \(hwFlag)\n"
    out += isLast ? "    }\n" : "    },\n"
  }
}
