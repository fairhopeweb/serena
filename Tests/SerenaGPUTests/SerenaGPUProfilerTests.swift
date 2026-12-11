import SerenaCore
import SerenaGPU
import SerenaRender
import Testing

@Suite("Phase 12 Wave A SerenaGPU Profiler & TimestampQuery")
struct SerenaGPUProfilerTests {
  private static func makeSceneInstances(count: Int, offsetX: Float = 0.0) -> [GPUInstance] {
    var instances: [GPUInstance] = []
    instances.reserveCapacity(count)
    for idx in 0..<count {
      let x = offsetX + Float(idx % 4) * 28.0 + 4.0
      let y = Float(idx / 4) * 28.0 + 4.0
      let color = Color.srgb(
        red: 0.2 + Float(idx % 5) * 0.15,
        green: 0.45,
        blue: 0.85 - Float(idx % 4) * 0.12
      )
      instances.append(
        GPUInstance.roundedRect(
          rect: SIMD4(x, y, 22.0, 22.0),
          radius: 4.0,
          fill: color
        )
      )
    }
    return instances
  }

  @Test("WebGPUAdapterInfo defaults supportsTimestampQueries to false for backwards compatibility")
  func adapterInfoBackwardsCompatibleDefault() {
    let custom = WebGPUAdapterInfo(backendKind: .wgpuNative, name: "Custom Adapter")
    #expect(custom.supportsTimestampQueries == false)
    #expect(WebGPUAdapterInfo.softwareReference.supportsTimestampQueries == false)

    let withTimestamps = WebGPUAdapterInfo(
      backendKind: .wgpuNative,
      name: "Timestamp Adapter",
      supportsTimestampQueries: true
    )
    #expect(withTimestamps.supportsTimestampQueries == true)
  }

  @Test("GPUSubmitTimings sanitizes non-finite durations and negative counters")
  func submitTimingsSanitization() {
    let dirty = GPUSubmitTimings(
      uploadMs: .nan,
      encodeMs: -.infinity,
      submitMs: .infinity,
      readbackMs: -3.5,
      totalGpuMs: -1.0,
      commandBufferCount: -2,
      drawCallCount: -4,
      layerPassCount: -1,
      instanceCount: -9,
      wasSkipped: false
    )
    #expect(dirty == .zero)
  }

  @Test(
    "Real GPU probes supportsTimestampQueries cleanly and records exact GPUSubmitTimings",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func hardwareGPUProbeAndTimings() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 128, height: 128)
    #expect(gpu.isUsingHardwareGPU == true)
    #expect(gpu.lastSubmitTimings == .zero)

    let maybeActiveInfo = gpu.activeAdapterInfo
    let activeInfo = try #require(maybeActiveInfo)
    #expect(activeInfo.supportsTimestampQueries == gpu.adapterInfo.supportsTimestampQueries)
    #expect(!activeInfo.name.isEmpty)

    let instanceCount = 6
    let instances = Self.makeSceneInstances(count: instanceCount)
    let globals = GlobalsUniform(viewport: SIMD2(128, 128))
    try gpu.submit(globals: globals, instances: instances.span)

    let first = gpu.lastSubmitTimings
    #expect(first.wasSkipped == false)
    #expect(first.totalGpuMs > 0.0)
    #expect(first.uploadMs >= 0.0 && first.uploadMs.isFinite)
    #expect(first.encodeMs >= 0.0 && first.encodeMs.isFinite)
    #expect(first.submitMs >= 0.0 && first.submitMs.isFinite)
    #expect(first.readbackMs >= 0.0 && first.readbackMs.isFinite)
    #expect(first.commandBufferCount >= 1)
    #expect(first.drawCallCount >= 1)
    #expect(first.layerPassCount == 0)
    #expect(first.instanceCount == instanceCount)

    // Submitting the exact same scene triggers a steady-state skip with zero GPU commands.
    try gpu.submit(globals: globals, instances: instances.span)
    let skipped = gpu.lastSubmitTimings
    #expect(skipped.wasSkipped == true)
    #expect(skipped.commandBufferCount == 0)
    #expect(skipped.drawCallCount == 0)
    #expect(skipped.layerPassCount == 0)
    #expect(skipped.totalGpuMs == 0.0)

    // Mutating the scene resumes real GPU submission.
    let shifted = Self.makeSceneInstances(count: instanceCount, offsetX: 8.0)
    try gpu.submit(globals: globals, instances: shifted.span)
    let resumed = gpu.lastSubmitTimings
    #expect(resumed.wasSkipped == false)
    #expect(resumed.totalGpuMs > 0.0)
    #expect(resumed.commandBufferCount >= 1)
    #expect(resumed.drawCallCount >= 1)
    #expect(resumed.instanceCount == instanceCount)
  }

  @Test(
    "Real GPU counts rendered isolated layer passes in GPUSubmitTimings",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func hardwareGPUIsolatedLayerPassCount() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 128, height: 128)
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 128, 128),
        fill: Color.srgb(red: 0.1, green: 0.1, blue: 0.15)
      ),
      GPUInstance.layerBegin(
        rect: SIMD4(16, 16, 64, 64),
        opacity: 0.65,
        blurSigma: 2.0
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 20, 48, 48),
        fill: Color.srgb(red: 0.9, green: 0.3, blue: 0.2)
      ),
      GPUInstance.layerEnd(),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(128, 128))
    try gpu.submit(globals: globals, instances: instances.span)

    let timings = gpu.lastSubmitTimings
    #expect(timings.wasSkipped == false)
    #expect(timings.totalGpuMs > 0.0)
    #expect(timings.commandBufferCount == 1)
    #expect(timings.layerPassCount >= 1)
    #expect(timings.drawCallCount >= 3)
    #expect(timings.instanceCount == instances.count)
  }

  @Test("SerenaRef software mode populates honest timings and marks steady-state skip")
  func softwareReferenceHonestTimings() throws {
    let backend = try SerenaGPUBackend(
      width: 96,
      height: 96,
      clearColor: SIMD4(0.05, 0.05, 0.08, 1.0),
      executionMode: .referenceOnly
    )
    #expect(backend.isUsingHardwareGPU == false)
    #expect(backend.adapterInfo.supportsTimestampQueries == false)
    #expect(backend.lastSubmitTimings == .zero)

    let instanceCount = 5
    let instances = Self.makeSceneInstances(count: instanceCount)
    let globals = GlobalsUniform(viewport: SIMD2(96, 96))
    try backend.submit(globals: globals, instances: instances.span)

    let sw = backend.lastSubmitTimings
    #expect(sw.wasSkipped == false)
    #expect(sw.totalGpuMs > 0.0)
    #expect(sw.submitMs > 0.0)
    #expect(sw.uploadMs == 0.0)
    #expect(sw.readbackMs == 0.0)
    #expect(sw.commandBufferCount == 0)
    #expect(sw.drawCallCount >= 1)
    #expect(sw.instanceCount == instanceCount)

    // Steady-state identical submit marks wasSkipped cleanly in SerenaRef mode too.
    try backend.submit(globals: globals, instances: instances.span)
    let skipped = backend.lastSubmitTimings
    #expect(skipped.wasSkipped == true)
    #expect(skipped.totalGpuMs == 0.0)
    #expect(skipped.drawCallCount == 0)

    // Zero-area viewport does not report stale timings.
    try backend.submit(globals: GlobalsUniform(viewport: .zero), instances: instances.span)
    #expect(backend.lastSubmitTimings == .zero)
  }

  @Test("Invalid viewport throw resets lastSubmitTimings to zero without leaking prior timings")
  func invalidViewportResetsTimingsToZero() throws {
    let backend = try SerenaGPUBackend(
      width: 96,
      height: 96,
      clearColor: SIMD4(0.05, 0.05, 0.08, 1.0),
      executionMode: .referenceOnly
    )
    let instances = Self.makeSceneInstances(count: 4)
    try backend.submit(globals: GlobalsUniform(viewport: SIMD2(96, 96)), instances: instances.span)
    #expect(backend.lastSubmitTimings.totalGpuMs > 0.0)
    #expect(backend.lastSubmitTimings.instanceCount == 4)

    var threwNegative = false
    do {
      try backend.submit(
        globals: GlobalsUniform(viewport: SIMD2(-1.0, 96.0)),
        instances: instances.span
      )
    } catch SerenaGPUError.invalidViewport {
      threwNegative = true
    }
    #expect(threwNegative == true)
    #expect(backend.lastSubmitTimings == .zero)

    // Render another valid frame, then verify NaN viewport also clears lastSubmitTimings.
    let shifted = Self.makeSceneInstances(count: 4, offsetX: 6.0)
    try backend.submit(globals: GlobalsUniform(viewport: SIMD2(96, 96)), instances: shifted.span)
    #expect(backend.lastSubmitTimings.totalGpuMs > 0.0)

    var threwNaN = false
    do {
      try backend.submit(
        globals: GlobalsUniform(viewport: SIMD2(.nan, 96.0)),
        instances: shifted.span
      )
    } catch SerenaGPUError.invalidViewport {
      threwNaN = true
    }
    #expect(threwNaN == true)
    #expect(backend.lastSubmitTimings == .zero)
  }

  @Test(
    "Real GPU counts backdrop blur pyramid and composite draws in GPUSubmitTimings",
    .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
  )
  func hardwareGPUBackdropBlurDrawCount() throws {
    let gpu = try HardwareTestEnv.makeHardwareBackend(width: 128, height: 128)
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 128, 128),
        fill: Color.srgb(red: 0.12, green: 0.18, blue: 0.28)
      ),
      GPUInstance.backdropBlur(
        rect: SIMD4(20, 20, 88, 88),
        radii: SIMD4(repeating: 8.0),
        sigma: 6.0
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(24, 24, 80, 80),
        radius: 6.0,
        fill: Color.srgb(red: 0.95, green: 0.45, blue: 0.2, alpha: 0.6)
      ),
    ]
    let globals = GlobalsUniform(viewport: SIMD2(128, 128))
    try gpu.submit(globals: globals, instances: instances.span)

    let timings = gpu.lastSubmitTimings
    #expect(timings.wasSkipped == false)
    #expect(timings.totalGpuMs > 0.0)
    #expect(timings.commandBufferCount == 1)
    // Background draw + dual-filter downsample/upsample passes + backdrop composite + fg + blit.
    #expect(timings.drawCallCount >= 5)
    #expect(timings.instanceCount == instances.count)
  }
}
