internal import CSerenaAlloc
internal import SerenaRuntime
private import SerenaUI

@safe
internal enum InspectorProcessMetrics {
  static func residentBytes() -> UInt64 {
    serena_read_process_rss_bytes()
  }
}

internal enum InspectorPerfCodec {
  static let maxRecentLimit = 120

  static func optionalRecentLimit(_ args: [String: JSONValue]) throws -> Int? {
    guard let raw = args["recentLimit"], !raw.isNull else {
      return nil
    }
    guard let value = raw.intValue else {
      throw JSONRPCError.makeInvalidParams("Parameter 'recentLimit' must be an integer")
    }
    let clamped = min(max(value, Int64(0)), Int64(Self.maxRecentLimit))
    return Int(clamped)
  }

  @RenderActor
  static func snapshot(
    on pipeline: RenderPipeline,
    recentLimit: Int?,
    reset: Bool
  ) -> (summary: FrameProfileSummary, recent: [FrameProfileSample]?) {
    let summary = pipeline.profileSummary()
    let recent: [FrameProfileSample]? = recentLimit.map { limit in
      limit > 0 ? pipeline.recentFrameProfiles(limit: limit) : []
    }
    if reset {
      pipeline.resetProfile()
    }
    return (summary, recent)
  }

  static func encodeMetrics(
    summary: FrameProfileSummary,
    residentBytes: UInt64,
    recentSamples: [FrameProfileSample]?
  ) -> JSONValue {
    var payload: [String: JSONValue] = [
      "sampleCount": .int(Int64(summary.sampleCount)),
      "totalFramesRecorded": .int(Int64(clamping: summary.totalFramesRecorded)),
      "p50TotalMs": .double(Self.sanitizeFinite(summary.p50TotalMs)),
      "p95TotalMs": .double(Self.sanitizeFinite(summary.p95TotalMs)),
      "p50LowerMs": .double(Self.sanitizeFinite(summary.p50LowerMs)),
      "p50LayoutMs": .double(Self.sanitizeFinite(summary.p50LayoutMs)),
      "p50EncodeMs": .double(Self.sanitizeFinite(summary.p50EncodeMs)),
      "p50UploadMs": .double(Self.sanitizeFinite(summary.p50UploadMs)),
      "p50GpuSubmitMs": .double(Self.sanitizeFinite(summary.p50GpuSubmitMs)),
      "p50ReadbackMs": .double(Self.sanitizeFinite(summary.p50ReadbackMs)),
      "avgInstances": .double(Self.sanitizeFinite(summary.avgInstances)),
      "avgLayerPasses": .double(Self.sanitizeFinite(summary.avgLayerPasses)),
      "avgCommandBuffers": .double(Self.sanitizeFinite(summary.avgCommandBuffers)),
      "avgDrawCalls": .double(Self.sanitizeFinite(summary.avgDrawCalls)),
      "skippedFrames": .int(Int64(summary.skippedFrames)),
      "adapterName": .string(summary.adapterName),
      "backendKind": .string(summary.backendKind),
      "supportsTimestampQueries": .bool(summary.supportsTimestampQueries),
      "isUsingHardwareGPU": .bool(summary.isUsingHardwareGPU),
      "residentBytes": .int(Int64(clamping: residentBytes)),
    ]
    if let recentSamples {
      payload["recentFrames"] = .array(recentSamples.map(Self.encodeSample))
    }
    return .object(payload)
  }

  static func encodeSample(_ sample: FrameProfileSample) -> JSONValue {
    .object([
      "frameIndex": .int(Int64(clamping: sample.frameIndex)),
      "lowerMs": .double(Self.sanitizeFinite(sample.lowerMs)),
      "layoutMs": .double(Self.sanitizeFinite(sample.layoutMs)),
      "encodeMs": .double(Self.sanitizeFinite(sample.encodeMs)),
      "uploadMs": .double(Self.sanitizeFinite(sample.uploadMs)),
      "gpuSubmitMs": .double(Self.sanitizeFinite(sample.gpuSubmitMs)),
      "readbackMs": .double(Self.sanitizeFinite(sample.readbackMs)),
      "totalFrameMs": .double(Self.sanitizeFinite(sample.totalFrameMs)),
      "instanceCount": .int(Int64(sample.instanceCount)),
      "layerPassCount": .int(Int64(sample.layerPassCount)),
      "commandBufferCount": .int(Int64(sample.commandBufferCount)),
      "drawCallCount": .int(Int64(sample.drawCallCount)),
      "wasSkipped": .bool(sample.wasSkipped),
    ])
  }

  private static func sanitizeFinite(_ value: Double) -> Double {
    guard value.isFinite else { return 0.0 }
    return value == 0.0 ? 0.0 : value
  }
}

extension AppHostInspectorAdapter {
  internal func handlePerfMetrics(_ args: [String: JSONValue]) async throws -> JSONValue {
    let shouldReset = try InspectorAdapterCodec.optionalBool(args, key: "reset", default: false)
    let recentLimit = try InspectorPerfCodec.optionalRecentLimit(args)
    if shouldReset {
      host.session.recordLowerDurationMs(0.0)
    }
    let (summary, recentSamples) = await InspectorPerfCodec.snapshot(
      on: host.pipeline,
      recentLimit: recentLimit,
      reset: shouldReset
    )
    let residentBytes = InspectorProcessMetrics.residentBytes()
    return InspectorPerfCodec.encodeMetrics(
      summary: summary,
      residentBytes: residentBytes,
      recentSamples: recentSamples
    )
  }
}
