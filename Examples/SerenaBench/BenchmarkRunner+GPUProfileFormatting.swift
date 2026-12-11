package import SerenaPerf
internal import SerenaRuntime

extension BenchmarkRunner {
  /// Formats `report` as an aligned GitHub-flavored Markdown GPU profile summary and table.
  package static func formatGPUProfileTable(_ report: GPUProfileReport) -> String {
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

  /// Formats `report` as a deterministic RFC 8259 JSON document.
  package static func formatGPUProfileJSON(_ report: GPUProfileReport) -> String {
    Self.encodePrettyJSON(GPUProfileJSONReport(report))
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
}

private struct GPUProfileJSONReport: Encodable {
  let adapterName: String
  let backendKind: String
  let supportsTimestampQueries: Bool
  let isUsingHardwareGPU: Bool
  let coldInitMs: Double
  let preGPURssBytes: UInt64
  let postGPURssBytes: UInt64
  let gpuRssDeltaBytes: Int64
  let finalRssBytes: UInt64
  let workloads: [GPUProfileWorkloadJSON]

  init(_ report: GPUProfileReport) {
    self.adapterName = report.adapterName
    self.backendKind = report.backendKind
    self.supportsTimestampQueries = report.supportsTimestampQueries
    self.isUsingHardwareGPU = report.isUsingHardwareGPU
    self.coldInitMs = BenchmarkRunner.roundJSONNumber(report.coldInitMs, places: 3)
    self.preGPURssBytes = report.preGPURssBytes
    self.postGPURssBytes = report.postGPURssBytes
    self.gpuRssDeltaBytes = report.gpuRssDeltaBytes
    self.finalRssBytes = report.finalRssBytes
    self.workloads = report.workloads.map(GPUProfileWorkloadJSON.init)
  }
}

private struct GPUProfileWorkloadJSON: Encodable {
  let name: String
  let frames: Int
  let residentBytes: UInt64
  let sampleCount: Int
  let totalFramesRecorded: UInt64
  let p50TotalMs: Double
  let p95TotalMs: Double
  let p50LowerMs: Double
  let p50LayoutMs: Double
  let p50EncodeMs: Double
  let p50UploadMs: Double
  let p50GpuSubmitMs: Double
  let p50ReadbackMs: Double
  let avgInstances: Double
  let avgLayerPasses: Double
  let avgCommandBuffers: Double
  let avgDrawCalls: Double
  let skippedFrames: Int
  let adapterName: String
  let backendKind: String
  let supportsTimestampQueries: Bool
  let isUsingHardwareGPU: Bool

  init(_ workload: GPUProfileWorkloadReport) {
    let s = workload.summary
    self.name = workload.name
    self.frames = workload.frames
    self.residentBytes = workload.residentBytes
    self.sampleCount = s.sampleCount
    self.totalFramesRecorded = s.totalFramesRecorded
    self.p50TotalMs = BenchmarkRunner.roundJSONNumber(s.p50TotalMs, places: 3)
    self.p95TotalMs = BenchmarkRunner.roundJSONNumber(s.p95TotalMs, places: 3)
    self.p50LowerMs = BenchmarkRunner.roundJSONNumber(s.p50LowerMs, places: 3)
    self.p50LayoutMs = BenchmarkRunner.roundJSONNumber(s.p50LayoutMs, places: 3)
    self.p50EncodeMs = BenchmarkRunner.roundJSONNumber(s.p50EncodeMs, places: 3)
    self.p50UploadMs = BenchmarkRunner.roundJSONNumber(s.p50UploadMs, places: 3)
    self.p50GpuSubmitMs = BenchmarkRunner.roundJSONNumber(s.p50GpuSubmitMs, places: 3)
    self.p50ReadbackMs = BenchmarkRunner.roundJSONNumber(s.p50ReadbackMs, places: 3)
    self.avgInstances = BenchmarkRunner.roundJSONNumber(s.avgInstances, places: 2)
    self.avgLayerPasses = BenchmarkRunner.roundJSONNumber(s.avgLayerPasses, places: 2)
    self.avgCommandBuffers = BenchmarkRunner.roundJSONNumber(s.avgCommandBuffers, places: 2)
    self.avgDrawCalls = BenchmarkRunner.roundJSONNumber(s.avgDrawCalls, places: 2)
    self.skippedFrames = s.skippedFrames
    self.adapterName = s.adapterName
    self.backendKind = s.backendKind
    self.supportsTimestampQueries = s.supportsTimestampQueries
    self.isUsingHardwareGPU = s.isUsingHardwareGPU
  }
}
