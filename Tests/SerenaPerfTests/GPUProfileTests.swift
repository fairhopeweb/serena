import ArgumentParser
import SerenaBench
import SerenaCore
import SerenaRuntime
import Testing

@testable import SerenaPerf

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension SerenaPerfTests {
  @Test("BenchCLIOptions parses --gpu-profile and resolves effective GPU frame counts")
  func gpuProfileCLIFlagParsing() throws {
    let defaultOpts = try BenchCLIOptions.parse([])
    #expect(!defaultOpts.gpuProfile)
    #expect(defaultOpts.effectiveSamples == BenchCLIOptions.defaultSamples)
    #expect(defaultOpts.effectiveGPUProfileFrames == BenchCLIOptions.defaultGPUProfileFrames)

    let profileOnly = try BenchCLIOptions.parse(["--gpu-profile"])
    #expect(profileOnly.gpuProfile)
    #expect(!profileOnly.workload.json)
    #expect(profileOnly.effectiveGPUProfileFrames == 60)

    let profileJSONAndSamples = try BenchCLIOptions.parse([
      "--gpu-profile", "--json", "--samples", "30", "--warmup", "0", "--log-level", "info",
    ])
    #expect(profileJSONAndSamples.gpuProfile)
    #expect(profileJSONAndSamples.workload.json)
    #expect(profileJSONAndSamples.workload.samples == 30)
    #expect(profileJSONAndSamples.workload.warmup == 0)
    #expect(profileJSONAndSamples.logLevel == SerenaLogging.parseLogLevel("info"))
    #expect(profileJSONAndSamples.effectiveGPUProfileFrames == 30)

    let explicitDefaultSamples = try BenchCLIOptions.parse([
      "--samples=7", "--gpu-profile", "--filter", "studio",
    ])
    #expect(explicitDefaultSamples.gpuProfile)
    #expect(explicitDefaultSamples.workload.samples == 7)
    #expect(explicitDefaultSamples.effectiveGPUProfileFrames == 7)
    #expect(explicitDefaultSamples.workload.filter == "studio")

    let implicitSeven = try BenchCLIOptions.parse(["--gpu-profile"])
    let explicitSeven = try BenchCLIOptions.parse([
      "--gpu-profile", "--samples", "7",
    ])
    #expect(implicitSeven != explicitSeven)
    let reordered = try BenchCLIOptions.parse(["--samples=7", "--gpu-profile"])
    #expect(explicitSeven == reordered)

    do {
      _ = try BenchCLIOptions.parse(["--gpu-profile", "--samples", "0"])
      Issue.record("Expected validation failure for --samples 0")
    } catch {
      #expect(BenchCLIOptions.exitCode(for: error) == .validationFailure)
    }

    #expect(BenchCLIOptions.helpMessage().contains("--gpu-profile"))
  }

  @Test("runGPUProfile clamps frames: 0, supports unmatched filter, and saturatingDelta clamps")
  func gpuProfileClampingFilteringAndSaturatingDelta() async {
    let clamped = await SerenaBenchmarks.runGPUProfile(frames: 0)
    #expect(clamped.workloads.count == 3)
    for workload in clamped.workloads {
      #expect(workload.frames == 1)
      #expect(workload.summary.sampleCount == 1)
      #expect(workload.summary.totalFramesRecorded == 1)
    }

    let unmatched = await SerenaBenchmarks.runGPUProfile(frames: 1, filter: "no_such_workload")
    #expect(unmatched.workloads.isEmpty)
    let unmatchedJSON = BenchmarkRunner.formatGPUProfileJSON(unmatched)
    #expect(validateRFC8259JSON(unmatchedJSON))
    #expect(unmatchedJSON.contains("\"workloads\""))

    #expect(AllocationGate.saturatingDelta(after: 100, before: 250) == -150)
    #expect(AllocationGate.saturatingDelta(after: 250, before: 100) == 150)
    #expect(AllocationGate.saturatingDelta(after: 42, before: 42) == 0)
    #expect(AllocationGate.saturatingDelta(after: 0, before: UInt64.max) == Int64.min)
    #expect(
      AllocationGate.saturatingDelta(after: 0, before: UInt64(Int64.max) + 1) == Int64.min
    )
    #expect(AllocationGate.saturatingDelta(after: UInt64.max, before: 0) == Int64.max)
    #expect(
      AllocationGate.saturatingDelta(after: UInt64(Int64.max) + 5, before: 0) == Int64.max
    )
  }

  @Test("SerenaBenchmarks.runGPUProfile(frames: 5) profiles all 3 workloads and emits valid JSON")
  func gpuProfileExecutionAndFormatting() async {
    let report = await SerenaBenchmarks.runGPUProfile(frames: 5)
    #expect(report.preGPURssBytes > 0)
    #expect(report.postGPURssBytes > 0)
    #expect(report.finalRssBytes > 0)
    #expect(report.coldInitMs.isFinite && report.coldInitMs >= 0.0)
    #expect(!report.adapterName.isEmpty)
    #expect(!report.backendKind.isEmpty)
    #expect(report.workloads.count == 3)

    let names = report.workloads.map(\.name)
    #expect(
      names == [
        SerenaBenchmarks.multiLayerStudioUIName,
        SerenaBenchmarks.thousandAnimatedQuadsGPUName,
        SerenaBenchmarks.variableList1MGPUScrollName,
      ]
    )

    for workload in report.workloads {
      #expect(workload.frames == 5)
      #expect(workload.residentBytes > 0)
      #expect(workload.summary.sampleCount == 5)
      #expect(workload.summary.totalFramesRecorded == 5)
      #expect(workload.summary.p50TotalMs >= 0.0)
      #expect(workload.summary.p95TotalMs >= workload.summary.p50TotalMs)
      #expect(workload.summary.avgInstances > 0.0)
      #expect(workload.summary.skippedFrames == 0)
      #expect(!workload.summary.adapterName.isEmpty)
      #expect(!workload.summary.backendKind.isEmpty)
    }

    if let studio = report.workloads.first(where: {
      $0.name == SerenaBenchmarks.multiLayerStudioUIName
    }) {
      #expect(studio.summary.avgInstances >= 64.0)
      #expect(studio.summary.avgLayerPasses >= 1.0)
    }
    if let quads = report.workloads.first(where: {
      $0.name == SerenaBenchmarks.thousandAnimatedQuadsGPUName
    }) {
      #expect(quads.summary.avgInstances >= 2_000.0)
    }

    let table = BenchmarkRunner.formatGPUProfileTable(report)
    #expect(table.contains("Adapter:"))
    #expect(table.contains("Cold init + first frame:"))
    #expect(table.contains("| Workload"))
    #expect(table.contains(SerenaBenchmarks.multiLayerStudioUIName))
    #expect(table.contains(SerenaBenchmarks.thousandAnimatedQuadsGPUName))
    #expect(table.contains(SerenaBenchmarks.variableList1MGPUScrollName))

    let json = BenchmarkRunner.formatGPUProfileJSON(report)
    #expect(validateRFC8259JSON(json))
    #expect(json.contains("\"coldInitMs\""))
    #expect(json.contains("\"preGPURssBytes\""))
    #expect(json.contains("\"postGPURssBytes\""))
    #expect(json.contains("\"gpuRssDeltaBytes\""))
    #expect(json.contains("\"multi_layer_studio_ui\""))
    #expect(json.contains("\"thousand_animated_quads_gpu\""))
    #expect(json.contains("\"variable_list_1m_gpu_scroll\""))
  }

  @Test("GPU profile formatters handle control chars, negative RSS delta, and empty workloads")
  func gpuProfileFormattingEdgeCases() {
    let summary = FrameProfileSummary(
      sampleCount: 1,
      totalFramesRecorded: 1,
      p50TotalMs: .nan,
      p95TotalMs: .infinity,
      p50EncodeMs: 0.25,
      p50UploadMs: 0.05,
      p50GpuSubmitMs: 0.80,
      p50ReadbackMs: 0.10,
      avgInstances: 128.0,
      avgLayerPasses: 1.0,
      avgCommandBuffers: 1.0,
      avgDrawCalls: 3.0,
      skippedFrames: 0,
      adapterName: "Adapter \"X\"|\n\u{0007}",
      backendKind: "wgpu-native",
      supportsTimestampQueries: true,
      isUsingHardwareGPU: true
    )
    let report = GPUProfileReport(
      preGPURssBytes: 32 * 1_048_576,
      postGPURssBytes: 24 * 1_048_576,
      gpuRssDeltaBytes: -8 * 1_048_576,
      coldInitMs: 12.345,
      adapterName: "Adapter \"X\"|\n\u{0007}",
      backendKind: "wgpu-native",
      supportsTimestampQueries: true,
      isUsingHardwareGPU: true,
      workloads: [
        GPUProfileWorkloadReport(
          name: "bad|name\u{0000}",
          frames: 1,
          summary: summary,
          residentBytes: 24 * 1_048_576
        )
      ],
      finalRssBytes: 24 * 1_048_576
    )

    let table = BenchmarkRunner.formatGPUProfileTable(report)
    #expect(table.contains("-8.00 MiB"))
    #expect(table.contains("NaN"))
    #expect(table.contains("Inf"))

    let json = BenchmarkRunner.formatGPUProfileJSON(report)
    #expect(validateRFC8259JSON(json))
    #expect(json.contains("\\\"X\\\""))
    #expect(json.contains("\\u0007"))
    #expect(json.contains("\\u0000"))

    let emptyReport = GPUProfileReport(
      preGPURssBytes: 1_048_576,
      postGPURssBytes: 1_048_576,
      gpuRssDeltaBytes: 0,
      coldInitMs: 0.0,
      adapterName: "SerenaRef",
      backendKind: "software-reference",
      supportsTimestampQueries: false,
      isUsingHardwareGPU: false,
      workloads: [],
      finalRssBytes: 1_048_576
    )
    let emptyJSON = BenchmarkRunner.formatGPUProfileJSON(emptyReport)
    #expect(validateRFC8259JSON(emptyJSON))
    struct DecodedEmptyGPUReport: Decodable {
      let adapterName: String
      let workloads: [String]
    }
    let decodedEmpty = try? JSONDecoder().decode(
      DecodedEmptyGPUReport.self,
      from: Data(emptyJSON.utf8)
    )
    #expect(decodedEmpty?.adapterName == "SerenaRef")
    #expect(decodedEmpty?.workloads.isEmpty == true)
  }
}
