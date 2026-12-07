import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

@safe
private enum ProfilerTestEnv {
  static var requiresGPU: Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let raw = "SERENA_REQUIRE_GPU".withCString({ unsafe getenv($0) }) else {
        return false
      }
      let value = unsafe String(cString: raw)
      return value == "1" || value == "true" || value == "TRUE"
    #else
      return false
    #endif
  }
}

@Suite("Phase 12 Wave A FrameProfilerRing & Runtime Telemetry")
struct FrameProfilerTests {
  @Test("Empty FrameProfilerRing produces zeroed summary and nil last sample")
  func emptyRingSummary() {
    let ring = FrameProfilerRing(capacity: 120)
    #expect(ring.capacity == 120)
    #expect(ring.isEmpty == true)
    #expect(ring.totalFramesRecorded == 0)
    #expect(ring.last == nil)
    #expect(ring.recent().isEmpty)

    let summary = ring.summary(
      adapterName: "Test GPU",
      backendKind: "wgpu-native",
      supportsTimestampQueries: true,
      isUsingHardwareGPU: true
    )
    #expect(summary.sampleCount == 0)
    #expect(summary.totalFramesRecorded == 0)
    #expect(summary.p50TotalMs == 0.0)
    #expect(summary.p95TotalMs == 0.0)
    #expect(summary.p50LowerMs == 0.0)
    #expect(summary.p50LayoutMs == 0.0)
    #expect(summary.p50EncodeMs == 0.0)
    #expect(summary.p50UploadMs == 0.0)
    #expect(summary.p50GpuSubmitMs == 0.0)
    #expect(summary.p50ReadbackMs == 0.0)
    #expect(summary.avgInstances == 0.0)
    #expect(summary.avgLayerPasses == 0.0)
    #expect(summary.avgCommandBuffers == 0.0)
    #expect(summary.avgDrawCalls == 0.0)
    #expect(summary.skippedFrames == 0)
    #expect(summary.adapterName == "Test GPU")
    #expect(summary.backendKind == "wgpu-native")
    #expect(summary.supportsTimestampQueries == true)
    #expect(summary.isUsingHardwareGPU == true)
  }

  @Test("FrameProfilerRing circularly overwrites past 120 samples with exact chronological order")
  func circularOverwritePastCapacity() {
    var ring = FrameProfilerRing(capacity: 120)
    for idx in 1...250 {
      ring.record(
        FrameProfileSample(
          frameIndex: UInt64(idx),
          lowerMs: 0.25,
          layoutMs: 0.5,
          encodeMs: 1.0,
          uploadMs: 0.2,
          gpuSubmitMs: 0.8,
          readbackMs: 0.1,
          totalFrameMs: Double(idx),
          instanceCount: idx,
          layerPassCount: idx % 3,
          commandBufferCount: 1,
          drawCallCount: 4,
          wasSkipped: idx % 10 == 0
        )
      )
    }

    #expect(ring.count == 120)
    #expect(ring.totalFramesRecorded == 250)
    #expect(ring.last?.frameIndex == 250)

    let all = ring.recent(limit: 200)
    #expect(all.count == 120)
    #expect(all.first?.frameIndex == 131)
    #expect(all.last?.frameIndex == 250)
    for offset in 0..<all.count {
      #expect(all[offset].frameIndex == UInt64(131 + offset))
    }

    let tail = ring.recent(limit: 5)
    #expect(tail.map(\.frameIndex) == [246, 247, 248, 249, 250])
    #expect(ring.recent(limit: 0).isEmpty)
    #expect(ring.recent(limit: -4).isEmpty)

    let summary = ring.summary()
    #expect(summary.sampleCount == 120)
    #expect(summary.totalFramesRecorded == 250)
    // Samples 131...250: 12 multiples of 10 (140, 150, ..., 250).
    #expect(summary.skippedFrames == 12)
    // p50 of 131...250: position = 0.50 * 119 = 59.5 -> 131 + 59.5 = 190.5
    #expect(abs(summary.p50TotalMs - 190.5) < 1e-9)
    // p95 of 131...250: position = 0.95 * 119 = 113.05 -> 131 + 113.05 = 244.05
    #expect(abs(summary.p95TotalMs - 244.05) < 1e-9)
    #expect(abs(summary.avgInstances - 190.5) < 1e-9)
    #expect(abs(summary.avgCommandBuffers - 1.0) < 1e-9)
    #expect(abs(summary.avgDrawCalls - 4.0) < 1e-9)
  }

  @Test("FrameProfilerRing exact p50/p95 math and stage percentiles")
  func exactPercentileMath() {
    var ring = FrameProfilerRing(capacity: 120)
    for idx in 0...100 {
      let value = Double(idx)
      ring.record(
        FrameProfileSample(
          frameIndex: UInt64(idx + 1),
          lowerMs: value * 0.1,
          layoutMs: value * 0.2,
          encodeMs: value * 0.3,
          uploadMs: value * 0.05,
          gpuSubmitMs: value * 0.25,
          readbackMs: value * 0.1,
          totalFrameMs: value,
          instanceCount: 10,
          layerPassCount: 2,
          commandBufferCount: 1,
          drawCallCount: 5,
          wasSkipped: false
        )
      )
    }

    let summary = ring.summary()
    #expect(summary.sampleCount == 101)
    #expect(summary.totalFramesRecorded == 101)
    #expect(abs(summary.p50TotalMs - 50.0) < 1e-9)
    #expect(abs(summary.p95TotalMs - 95.0) < 1e-9)
    #expect(abs(summary.p50LowerMs - 5.0) < 1e-9)
    #expect(abs(summary.p50LayoutMs - 10.0) < 1e-9)
    #expect(abs(summary.p50EncodeMs - 15.0) < 1e-9)
    #expect(abs(summary.p50UploadMs - 2.5) < 1e-9)
    #expect(abs(summary.p50GpuSubmitMs - 12.5) < 1e-9)
    #expect(abs(summary.p50ReadbackMs - 5.0) < 1e-9)
    #expect(abs(summary.avgInstances - 10.0) < 1e-9)
    #expect(abs(summary.avgLayerPasses - 2.0) < 1e-9)
    #expect(abs(summary.avgCommandBuffers - 1.0) < 1e-9)
    #expect(abs(summary.avgDrawCalls - 5.0) < 1e-9)
  }

  @Test("FrameProfilerRing sanitizes non-finite and negative inputs including post-init mutations")
  func nonFiniteAndNegativeSanitization() {
    var ring = FrameProfilerRing(capacity: 0)
    #expect(ring.capacity == 1)

    var dirty = FrameProfileSample(
      frameIndex: 1,
      lowerMs: .nan,
      layoutMs: -.infinity,
      encodeMs: .infinity,
      uploadMs: -2.0,
      gpuSubmitMs: .nan,
      readbackMs: -1.0,
      totalFrameMs: .infinity,
      instanceCount: -5,
      layerPassCount: -1,
      commandBufferCount: -2,
      drawCallCount: -3,
      wasSkipped: false
    )
    dirty.totalFrameMs = .nan
    dirty.encodeMs = -.infinity
    dirty.instanceCount = -42
    ring.record(dirty)

    let stored = ring.last
    #expect(stored != nil)
    if let stored {
      #expect(stored.lowerMs == 0.0)
      #expect(stored.layoutMs == 0.0)
      #expect(stored.encodeMs == 0.0)
      #expect(stored.uploadMs == 0.0)
      #expect(stored.gpuSubmitMs == 0.0)
      #expect(stored.readbackMs == 0.0)
      #expect(stored.totalFrameMs == 0.0)
      #expect(stored.instanceCount == 0)
      #expect(stored.layerPassCount == 0)
      #expect(stored.commandBufferCount == 0)
      #expect(stored.drawCallCount == 0)
    }

    let summary = ring.summary()
    #expect(summary.p50TotalMs.isFinite && summary.p50TotalMs == 0.0)
    #expect(summary.p95TotalMs.isFinite && summary.p95TotalMs == 0.0)
    #expect(summary.avgInstances == 0.0)

    ring.reset()
    #expect(ring.isEmpty == true)
    #expect(ring.totalFramesRecorded == 0)
    #expect(ring.last == nil)
  }
}

extension FrameProfilerTests {
  @Test("End-to-end AppSession -> RenderPipeline profiling on live GPU and resetProfile")
  func endToEndLiveGPUProfiling() async throws {
    let session = await AppSession.start(
      width: 240,
      height: 160,
      clearColor: Color.srgb(red: 0.06, green: 0.08, blue: 0.12),
      preferNativeWebGPU: true
    )
    let pipeline = await session.pipeline
    let usingHardware = await session.isUsingHardwareGPU
    if ProfilerTestEnv.requiresGPU {
      #expect(usingHardware)
    }
    #expect(await session.lastFrameProfile() == nil)

    await session.recordLowerDurationMs(0.75)
    _ = await session.commit(
      root: Self.makeSampleTree(offsetX: 12.0), viewport: SIMD2(240, 160), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)
    let first = try #require(await session.lastFrameProfile())
    #expect(first.frameIndex == 1 && abs(first.lowerMs - 0.75) < 1e-9 && first.layoutMs > 0.0)
    #expect(first.totalFrameMs > 0.0 && first.instanceCount >= 4 && !first.wasSkipped)
    if usingHardware {
      #expect(first.commandBufferCount >= 1 && first.drawCallCount >= 1)
    }

    // Second frame with no new commit: lowerMs and layoutMs reset to 0, GPU skips steady frame.
    _ = try await session.renderAndPresentFrame(at: 1.0 / 120.0)
    let second = try #require(await session.lastFrameProfile())
    #expect(second.frameIndex == 2 && second.lowerMs == 0.0 && second.layoutMs == 0.0)
    #expect(second.wasSkipped && second.instanceCount >= 4)

    // Third frame with explicit lowerMs override and mutated scene resumes rendering.
    _ = await session.commit(
      root: Self.makeSampleTree(offsetX: 28.0),
      viewport: SIMD2(240, 160),
      at: 2.0 / 120.0,
      lowerMs: 0.40
    )
    _ = try await pipeline.renderFrame(at: 2.0 / 120.0)
    let third = try #require(await pipeline.lastFrameProfile)
    #expect(third.frameIndex == 3 && abs(third.lowerMs - 0.40) < 1e-9 && third.layoutMs > 0.0)
    #expect(!third.wasSkipped)

    let summary = await session.profileSummary()
    let adapterInfo = await pipeline.adapterInfo
    #expect(summary.sampleCount == 3 && summary.totalFramesRecorded == 3)
    #expect(summary.p50TotalMs > 0.0 && summary.p95TotalMs >= summary.p50TotalMs)
    #expect(!summary.adapterName.isEmpty && summary.adapterName == adapterInfo.name)
    #expect(
      !summary.backendKind.isEmpty && summary.avgInstances > 0.0 && summary.skippedFrames == 1)
    #expect(summary.supportsTimestampQueries == adapterInfo.supportsTimestampQueries)
    #expect(summary.isUsingHardwareGPU == usingHardware)
    if usingHardware {
      #expect(summary.avgCommandBuffers > 0.0 && summary.avgDrawCalls > 0.0)
    }
    #expect(await pipeline.recentFrameProfiles(limit: 2).map(\.frameIndex) == [2, 3])

    await session.resetProfile()
    let cleared = await session.profileSummary()
    #expect(
      cleared.sampleCount == 0 && cleared.totalFramesRecorded == 0 && cleared.p50TotalMs == 0.0)
    #expect(await session.lastFrameProfile() == nil)
    #expect(await pipeline.recentFrameProfiles().isEmpty)
  }

  @Test("End-to-end AppSession profiling on SerenaRef software mode reports honest metrics")
  func endToEndSoftwareReferenceProfiling() async throws {
    let session = await AppSession.start(
      width: 160,
      height: 100,
      clearColor: .black,
      preferNativeWebGPU: false
    )
    _ = await session.commit(
      root: Self.makeSampleTree(offsetX: 6.0),
      viewport: SIMD2(160, 100),
      at: 0.0
    )
    _ = try await session.pipeline.renderFrame(at: 0.0)

    let summary = await session.profileSummary()
    #expect(summary.sampleCount == 1)
    #expect(summary.totalFramesRecorded == 1)
    #expect(summary.p50TotalMs > 0.0)
    #expect(summary.avgInstances > 0.0)
    #expect(summary.avgCommandBuffers == 0.0)
    #expect(summary.avgDrawCalls >= 1.0)
    #expect(summary.isUsingHardwareGPU == false)
    #expect(summary.supportsTimestampQueries == false)
    #expect(summary.backendKind == "software-reference")
    #expect(!summary.adapterName.isEmpty)
  }

  @Test("FrameProfilerRing handles negative capacity, exact-fill wrap, shuffled p50/p95, & NaN")
  func ringEdgeCasesAndDirectPercentileSanitization() {
    let negCapRing = FrameProfilerRing(capacity: -5)
    #expect(negCapRing.capacity == 1)

    var exactRing = FrameProfilerRing(capacity: 4)
    let shuffledTotals = [40.0, 10.0, 30.0, 20.0]
    for (idx, total) in shuffledTotals.enumerated() {
      exactRing.record(
        FrameProfileSample(
          frameIndex: UInt64(idx + 1),
          totalFrameMs: total,
          instanceCount: idx + 1
        )
      )
    }
    #expect(exactRing.count == 4)
    #expect(exactRing.last?.frameIndex == 4)
    #expect(exactRing.recent(limit: 4).map(\.frameIndex) == [1, 2, 3, 4])
    let summary = exactRing.summary()
    // Sorted [10, 20, 30, 40]: p50 at 1.5 -> 25.0; p95 at 2.85 -> 30 + 0.85 * 10 = 38.5.
    #expect(abs(summary.p50TotalMs - 25.0) < 1e-9)
    #expect(abs(summary.p95TotalMs - 38.5) < 1e-9)

    // Direct percentile calls sanitize empty, NaN, infinity, and negative inputs cleanly.
    #expect(FrameProfilerRing.percentile([], fraction: 0.50) == 0.0)
    #expect(FrameProfilerRing.percentile([.nan], fraction: 0.50) == 0.0)
    #expect(FrameProfilerRing.percentile([.infinity, .infinity], fraction: 0.95) == 0.0)
    #expect(FrameProfilerRing.percentile([-.infinity, .nan], fraction: 0.50) == 0.0)
    #expect(abs(FrameProfilerRing.percentile([-5.0, 10.0], fraction: 0.50) - 5.0) < 1e-9)
  }

  @Test("Non-commit active spring animation frame records 0 lower/layout and active GPU draws")
  func nonCommitActiveAnimationProfiling() async throws {
    let session = await AppSession.start(
      width: 240,
      height: 120,
      clearColor: .black,
      preferNativeWebGPU: true
    )
    let pipeline = await session.pipeline
    let usingHardware = await session.isUsingHardwareGPU
    if ProfilerTestEnv.requiresGPU {
      #expect(usingHardware)
    }

    func animatedScene(boxX: Float) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(240), height: .points(120)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 2,
            key: "animatedBox",
            style: CompactStyle(
              position: .absolute,
              insets: PositionInsets(top: 24, left: boxX),
              width: .points(40),
              height: .points(40)
            ),
            visual: NodeVisual(background: Color.srgb(red: 0.2, green: 0.85, blue: 0.45)),
            motion: .spring(.snappy)
          )
        ]
      )
    }

    _ = await session.commit(root: animatedScene(boxX: 10), viewport: SIMD2(240, 120), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    await session.recordLowerDurationMs(0.60)
    _ = await session.commit(
      root: animatedScene(boxX: 160),
      viewport: SIMD2(240, 120),
      at: 1.0 / 120.0
    )
    _ = try await pipeline.renderFrame(at: 1.0 / 120.0)

    // Next frame runs purely on @RenderActor with 0 @AppActor commits while spring is moving.
    _ = try await pipeline.renderFrame(at: 2.0 / 120.0)
    let animSample = try #require(await session.lastFrameProfile())
    #expect(animSample.frameIndex == 3)
    #expect(animSample.lowerMs == 0.0)
    #expect(animSample.layoutMs == 0.0)
    #expect(animSample.wasSkipped == false)
    #expect(animSample.drawCallCount >= 1)
    #expect(animSample.totalFrameMs > 0.0)
  }

  private static func makeSampleTree(offsetX: Float) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column,
        padding: EdgeInsets(top: 10, right: 10, bottom: 10, left: 10),
        gap: 8,
        width: .points(240),
        height: .points(160)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.08, green: 0.10, blue: 0.14)),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            margin: EdgeInsets(top: 0, right: 0, bottom: 0, left: offsetX),
            width: .points(90),
            height: .points(36)
          ),
          visual: NodeVisual(
            background: Color.srgb(red: 0.25, green: 0.55, blue: 0.95),
            cornerRadii: SIMD4(repeating: 6.0)
          )
        ),
        NodeDescriptor(
          id: 3,
          style: CompactStyle(width: .points(140), height: .points(36)),
          visual: NodeVisual(
            background: Color.srgb(red: 0.18, green: 0.78, blue: 0.48),
            cornerRadii: SIMD4(repeating: 6.0)
          )
        ),
        NodeDescriptor(
          id: 4,
          style: CompactStyle(width: .points(180), height: .points(32)),
          visual: NodeVisual(
            background: Color.srgb(red: 0.92, green: 0.46, blue: 0.22),
            cornerRadii: SIMD4(repeating: 4.0)
          )
        ),
      ]
    )
  }
}
