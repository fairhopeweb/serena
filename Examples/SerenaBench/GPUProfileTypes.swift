private import Observation
internal import SerenaCore
package import SerenaRuntime
internal import SerenaUI

/// Per-workload GPU profiling summary captured over a multi-frame run.
package struct GPUProfileWorkloadReport: Sendable, Equatable {
  /// Stable workload identifier (e.g. `multi_layer_studio_ui`).
  package let name: String
  /// Number of measured frames executed for this workload.
  package let frames: Int
  /// Aggregated rolling frame-stage telemetry and GPU counters.
  package let summary: FrameProfileSummary
  /// Live process RSS in bytes captured immediately after this workload finishes.
  package let residentBytes: UInt64

  package init(
    name: String,
    frames: Int,
    summary: FrameProfileSummary,
    residentBytes: UInt64
  ) {
    self.name = name
    self.frames = max(frames, 0)
    self.summary = summary
    self.residentBytes = residentBytes
  }
}

/// Complete GPU backend profile report including cold init, RSS delta, adapter metadata,
/// and per-workload `FrameProfileSummary` breakdowns.
package struct GPUProfileReport: Sendable, Equatable {
  /// Live process RSS in bytes captured before initializing a WebGPU context.
  package let preGPURssBytes: UInt64
  /// Live process RSS in bytes captured immediately after cold WebGPU init + first frame.
  package let postGPURssBytes: UInt64
  /// Signed RSS delta (`postGPURssBytes - preGPURssBytes`), saturated to `Int64`.
  package let gpuRssDeltaBytes: Int64
  /// Elapsed time in milliseconds for fresh `SerenaGPUBackend(executionMode: .automatic)`
  /// initialization plus submitting the first frame.
  package let coldInitMs: Double
  /// Active GPU adapter name reported by the WebGPU backend (or CPU reference fallback).
  package let adapterName: String
  /// Active backend kind label (`"wgpu-native"`, `"dawn"`, or `"software-reference"`).
  package let backendKind: String
  /// Whether the active adapter exposes GPU timestamp queries.
  package let supportsTimestampQueries: Bool
  /// Whether rendering executed on a real hardware/Vulkan WebGPU device.
  package let isUsingHardwareGPU: Bool
  /// Per-workload frame profiling summaries.
  package let workloads: [GPUProfileWorkloadReport]
  /// Live process RSS in bytes captured at the end of the profiling run.
  package let finalRssBytes: UInt64

  package init(
    preGPURssBytes: UInt64,
    postGPURssBytes: UInt64,
    gpuRssDeltaBytes: Int64,
    coldInitMs: Double,
    adapterName: String,
    backendKind: String,
    supportsTimestampQueries: Bool,
    isUsingHardwareGPU: Bool,
    workloads: [GPUProfileWorkloadReport],
    finalRssBytes: UInt64
  ) {
    self.preGPURssBytes = preGPURssBytes
    self.postGPURssBytes = postGPURssBytes
    self.gpuRssDeltaBytes = gpuRssDeltaBytes
    self.coldInitMs = coldInitMs.isFinite ? max(coldInitMs, 0.0) : 0.0
    self.adapterName = adapterName
    self.backendKind = backendKind
    self.supportsTimestampQueries = supportsTimestampQueries
    self.isUsingHardwareGPU = isUsingHardwareGPU
    self.workloads = workloads
    self.finalRssBytes = finalRssBytes
  }
}

@AppActor
@Observable
internal final class GPUProfileStudioModel {
  var frameTick = 0
}

internal struct GPUProfileStudioView: View {
  let model: GPUProfileStudioModel

  var body: some View {
    let activeCard = model.frameTick % 64
    let shadowColor = Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.28)
    let borderColor = Color.srgb(red: 0.30, green: 0.36, blue: 0.46)
    let highlightBorder = Color.srgb(red: 0.42, green: 0.72, blue: 1.0)
    let labelColor = Color.srgb(red: 0.90, green: 0.93, blue: 0.98)

    ZStack {
      VStack(spacing: 8) {
        HStack(spacing: 12) {
          Text("Serena Studio GPU Profile")
            .foregroundStyle(labelColor)
            .fontSize(15)
          Text("Frame \(model.frameTick)")
            .foregroundStyle(Color.srgb(red: 0.62, green: 0.76, blue: 0.96))
            .fontSize(12)
        }
        .padding(horizontal: 12, vertical: 8)
        .background(Color.srgb(red: 0.13, green: 0.16, blue: 0.22))
        .border(borderColor, width: 1.0)
        .cornerRadius(8)

        VStack(spacing: 6) {
          ForEach(0..<8, id: \.self) { row in
            HStack(spacing: 6) {
              ForEach(0..<8, id: \.self) { col in
                let idx = row * 8 + col
                let isActive = idx == activeCard
                let tileFill = Color.srgb(
                  red: isActive ? 0.24 : (0.12 + 0.012 * Float(col)),
                  green: isActive ? 0.34 : (0.14 + 0.012 * Float(row)),
                  blue: isActive ? 0.56 : 0.22
                )
                Box {
                  if col.isMultiple(of: 4) {
                    Text("T\(idx)")
                      .foregroundStyle(labelColor)
                      .fontSize(10)
                  }
                }
                .padding(4)
                .frame(width: 88, height: 54)
                .background(tileFill)
                .cornerRadius(8)
                .border(isActive ? highlightBorder : borderColor, width: 1.0)
                .shadow(color: shadowColor, radius: 4.0, x: 0, y: 2)
              }
            }
          }
        }
      }
      .padding(12)
      .frame(width: 800, height: 600)
      .background(Color.srgb(red: 0.07, green: 0.09, blue: 0.12))

      VStack(spacing: 6) {
        Text("Isolated Blur Layer")
          .foregroundStyle(labelColor)
          .fontSize(13)
        Text("Tick \(model.frameTick)")
          .foregroundStyle(Color.srgb(red: 0.76, green: 0.86, blue: 1.0))
          .fontSize(11)
        Box()
          .frame(width: 140 + Float((model.frameTick % 8) * 6), height: 8)
          .background(Color.srgb(red: 0.35, green: 0.68, blue: 0.98))
          .cornerRadius(4)
      }
      .padding(14)
      .frame(width: 240, height: 96)
      .background(Color.srgb(red: 0.16, green: 0.20, blue: 0.28, alpha: 0.88))
      .cornerRadius(12)
      .border(highlightBorder, width: 1.0)
      .shadow(color: shadowColor, radius: 8.0, x: 0, y: 4)
      .layerIsolation(true)
      .blur(radius: 6.0)
    }
    .frame(width: 800, height: 600)
  }
}

internal struct GPUProfileVariableListView: View {
  let controller: ListController

  var body: some View {
    let textColor = Color.srgb(red: 0.90, green: 0.93, blue: 0.98)
    let borderColor = Color.srgb(red: 0.24, green: 0.28, blue: 0.36)
    List(count: 1_000_000, controller: controller) { index in
      HStack(spacing: 12) {
        Box()
          .frame(width: 12, height: 12)
          .background(
            index.isMultiple(of: 2)
              ? Color.srgb(red: 0.32, green: 0.64, blue: 0.96)
              : Color.srgb(red: 0.48, green: 0.78, blue: 0.54)
          )
          .cornerRadius(4)
        Text("Row #\(index)")
          .foregroundStyle(textColor)
          .fontSize(12)
      }
      .padding(horizontal: 14, vertical: 8)
      .background(
        index.isMultiple(of: 2)
          ? Color.srgb(red: 0.11, green: 0.13, blue: 0.18)
          : Color.srgb(red: 0.14, green: 0.16, blue: 0.22)
      )
      .border(borderColor, width: 1.0)
      .cornerRadius(6)
      .id("gpu-var-row-\(index)")
    }
    .frame(width: 800, height: 600)
    .id("gpu-profile-variable-list")
  }
}
