internal import SerenaCore
internal import SerenaGPU
internal import SerenaMotion
internal import SerenaPerf
internal import SerenaRender
internal import SerenaRuntime
internal import SerenaUI

private struct ColdGPUInitMeasurement {
  let preRssBytes: UInt64
  let postRssBytes: UInt64
  let coldInitMs: Double
  let adapterInfo: WebGPUAdapterInfo
  let isUsingHardwareGPU: Bool
}

extension SerenaBenchmarks {
  /// Stable GPU profiling workload identifiers executed by `runGPUProfile(frames:filter:)`.
  package static let multiLayerStudioUIName = "multi_layer_studio_ui"
  package static let thousandAnimatedQuadsGPUName = "thousand_animated_quads_gpu"
  package static let variableList1MGPUScrollName = "variable_list_1m_gpu_scroll"

  /// Profiles cold WebGPU initialization, process RSS delta, and 3 canonical GPU workloads at
  /// `800x600`, capturing per-stage `FrameProfileSummary` metrics and adapter capabilities.
  package static func runGPUProfile(
    frames: Int = 60,
    warmup: Int? = nil,
    filter: String? = nil
  ) async -> GPUProfileReport {
    let safeFrames = max(frames, 1)
    let safeWarmup = max(warmup ?? 2, 0)
    let cold = Self.measureColdGPUInit()

    var workloads: [GPUProfileWorkloadReport] = []
    workloads.reserveCapacity(3)

    if Self.matchesFilter(Self.multiLayerStudioUIName, filter: filter) {
      workloads.append(
        await Self.profileMultiLayerStudioUI(frames: safeFrames, warmup: safeWarmup)
      )
    }
    if Self.matchesFilter(Self.thousandAnimatedQuadsGPUName, filter: filter) {
      workloads.append(
        Self.profileThousandAnimatedQuadsGPU(frames: safeFrames, warmup: safeWarmup)
      )
    }
    if Self.matchesFilter(Self.variableList1MGPUScrollName, filter: filter) {
      workloads.append(
        await Self.profileVariableList1MGPUScroll(frames: safeFrames, warmup: safeWarmup)
      )
    }

    let finalRss = AllocationGate.processRSSBytes()
    return GPUProfileReport(
      preGPURssBytes: cold.preRssBytes,
      postGPURssBytes: cold.postRssBytes,
      gpuRssDeltaBytes: AllocationGate.saturatingDelta(
        after: cold.postRssBytes,
        before: cold.preRssBytes
      ),
      coldInitMs: cold.coldInitMs,
      adapterName: cold.adapterInfo.name,
      backendKind: Self.backendKindLabel(cold.adapterInfo.backendKind),
      supportsTimestampQueries: cold.adapterInfo.supportsTimestampQueries,
      isUsingHardwareGPU: cold.isUsingHardwareGPU,
      workloads: workloads,
      finalRssBytes: finalRss
    )
  }
}

extension SerenaBenchmarks {
  private static func measureColdGPUInit() -> ColdGPUInitMeasurement {
    let width = 800
    let height = 600
    let clearColor = Color.srgb(red: 0.07, green: 0.08, blue: 0.11).simd
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let firstFrameInstances = Self.makeColdFrameInstances(count: 64)

    let preRss = AllocationGate.processRSSBytes()
    let clock = ContinuousClock()
    let start = clock.now
    let backend = Self.makeAutomaticGPUBackend(
      width: width,
      height: height,
      clearColor: clearColor
    )
    do {
      try backend.submit(globals: globals, instances: firstFrameInstances.span)
    } catch {
      preconditionFailure("GPU profile cold init first frame failed: \(error)")
    }
    let elapsed = start.duration(to: clock.now)
    let coldInitMs = max(0.0, BenchmarkRunner.durationToMilliseconds(elapsed))
    let adapterInfo = backend.adapterInfo
    let isHardware = backend.isUsingHardwareGPU
    let postRss = AllocationGate.processRSSBytes()

    let bytes = backend.framebuffer.bytes
    if !bytes.isEmpty {
      let mid = bytes.count / 2
      AllocationGate.blackBox(UInt64(bytes[0]) ^ (UInt64(bytes[mid]) << 8))
    }
    return ColdGPUInitMeasurement(
      preRssBytes: preRss,
      postRssBytes: postRss,
      coldInitMs: coldInitMs,
      adapterInfo: adapterInfo,
      isUsingHardwareGPU: isHardware
    )
  }

  @AppActor
  private static func profileMultiLayerStudioUI(
    frames: Int,
    warmup: Int
  ) async -> GPUProfileWorkloadReport {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let model = GPUProfileStudioModel()
    let host = await SerenaAppHost.start(
      root: GPUProfileStudioView(model: model),
      width: 800,
      height: 600,
      theme: .dark,
      preferNativeWebGPU: true
    )

    let dt = 1.0 / 120.0
    var step = 0
    for _ in 0..<warmup {
      step += 1
      model.frameTick = step
      do {
        _ = try await host.commitAndRender(at: Double(step) * dt)
      } catch {
        preconditionFailure("multi_layer_studio_ui warmup failed: \(error)")
      }
    }
    await host.session.resetProfile()

    var checksum: UInt64 = 0
    for _ in 0..<frames {
      step += 1
      model.frameTick = step
      do {
        let stats = try await host.commitAndRender(at: Double(step) * dt)
        checksum = (checksum &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(stats.instanceCount)
      } catch {
        preconditionFailure("multi_layer_studio_ui frame failed: \(error)")
      }
    }

    AllocationGate.blackBox(checksum)
    let summary = await host.session.profileSummary()
    return GPUProfileWorkloadReport(
      name: Self.multiLayerStudioUIName,
      frames: frames,
      summary: summary,
      residentBytes: AllocationGate.processRSSBytes()
    )
  }

  private static func profileThousandAnimatedQuadsGPU(
    frames: Int,
    warmup: Int
  ) -> GPUProfileWorkloadReport {
    let width = 800
    let height = 600
    let quadCount = 1_000
    let dt = 1.0 / 120.0
    let clearColor = Color.srgb(red: 0.06, green: 0.08, blue: 0.11).simd
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let shadowColor = Color.srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.24)
    let borderColor = Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16)

    let backend = Self.makeAutomaticGPUBackend(
      width: width,
      height: height,
      clearColor: clearColor
    )
    var store = Self.makeGPUProfileQuadStore(quadCount: quadCount)
    let palette = Self.makeQuadPalette(count: quadCount)
    var instances = UniqueArray<GPUInstance>(capacity: quadCount * 2 + 16)
    var ring = FrameProfilerRing(capacity: 120)
    let clock = ContinuousClock()
    var time = 0.0
    var checksum: UInt64 = 0

    for _ in 0..<warmup {
      time += dt
      _ = Self.submitAnimatedQuadsFrame(
        backend: backend,
        store: &store,
        palette: palette,
        time: time,
        frameIndex: 0,
        quadCount: quadCount,
        globals: globals,
        shadowColor: shadowColor,
        borderColor: borderColor,
        clock: clock,
        instances: &instances
      )
    }

    for frameIdx in 0..<frames {
      time += dt
      let sample = Self.submitAnimatedQuadsFrame(
        backend: backend,
        store: &store,
        palette: palette,
        time: time,
        frameIndex: UInt64(frameIdx + 1),
        quadCount: quadCount,
        globals: globals,
        shadowColor: shadowColor,
        borderColor: borderColor,
        clock: clock,
        instances: &instances
      )
      ring.record(sample)
      checksum ^= UInt64(sample.drawCallCount) ^ UInt64(sample.instanceCount)
    }

    AllocationGate.blackBox(checksum)
    let summary = ring.summary(
      adapterInfo: backend.adapterInfo,
      isUsingHardwareGPU: backend.isUsingHardwareGPU
    )
    return GPUProfileWorkloadReport(
      name: Self.thousandAnimatedQuadsGPUName,
      frames: frames,
      summary: summary,
      residentBytes: AllocationGate.processRSSBytes()
    )
  }

  @AppActor
  private static func profileVariableList1MGPUScroll(
    frames: Int,
    warmup: Int
  ) async -> GPUProfileWorkloadReport {
    let rowCount = 1_000_000
    let jumpRows = [
      500_000, 750_000, 250_000, 900_000, 125_000, 625_000, 875_000, 350_000, 999_950, 0,
    ]
    let controller = ListController(
      count: rowCount,
      estimatedRowHeight: 40.0,
      viewportExtent: 600.0
    )
    for sample in 0..<128 {
      let rowIndex =
        sample == 0 ? 0 : (sample == 127 ? rowCount - 1 : (sample * 7_813) % rowCount)
      let rawHeight = 28.0 + Double((sample * 19) % 85)
      controller.reportMeasuredHeight(
        at: rowIndex,
        height: rawHeight == 40.0 ? 44.0 : rawHeight
      )
    }

    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let host = await SerenaAppHost.start(
      root: GPUProfileVariableListView(controller: controller),
      width: 800,
      height: 600,
      theme: .dark,
      preferNativeWebGPU: true
    )

    let dt = 1.0 / 120.0
    var step = 0
    for _ in 0..<warmup {
      step += 1
      let warmupOffset = controller.resolveTargetOffset(rowIndex: step * 1_000, anchor: .top)
      controller.updateScrollOffset(warmupOffset)
      do {
        _ = try await host.commitAndRender(at: Double(step) * dt)
      } catch {
        preconditionFailure("variable_list_1m_gpu_scroll warmup failed: \(error)")
      }
    }
    await host.session.resetProfile()

    var checksum: UInt64 = 0
    for frameIdx in 0..<frames {
      step += 1
      let targetOffset: Double
      if frameIdx.isMultiple(of: 5) {
        let targetRow = jumpRows[(frameIdx / 5) % jumpRows.count]
        let anchor: ScrollAnchor = frameIdx.isMultiple(of: 10) ? .top : .center
        targetOffset = controller.resolveTargetOffset(rowIndex: targetRow, anchor: anchor)
      } else {
        targetOffset = controller.scrollOffset + 24.0
      }
      controller.updateScrollOffset(targetOffset)
      do {
        let stats = try await host.commitAndRender(at: Double(step) * dt)
        checksum = (checksum &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(stats.instanceCount)
      } catch {
        preconditionFailure("variable_list_1m_gpu_scroll frame failed: \(error)")
      }
    }

    AllocationGate.blackBox(checksum)
    let summary = await host.session.profileSummary()
    return GPUProfileWorkloadReport(
      name: Self.variableList1MGPUScrollName,
      frames: frames,
      summary: summary,
      residentBytes: AllocationGate.processRSSBytes()
    )
  }
}

extension SerenaBenchmarks {
  private static func makeAutomaticGPUBackend(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float>
  ) -> SerenaGPUBackend {
    do {
      return try SerenaGPUBackend(
        width: width,
        height: height,
        clearColor: clearColor,
        executionMode: .automatic
      )
    } catch {
      return SerenaGPUBackend(
        width: width,
        height: height,
        clearColor: clearColor,
        preferNativeWebGPU: true
      )
    }
  }

  private static func makeGPUProfileQuadStore(quadCount: Int) -> AnimationStore {
    var store = AnimationStore(capacity: quadCount * 6)
    let curve = MotionCurve.spring(Spring(duration: 6.0, bounce: 0.25))
    for idx in 0..<quadCount {
      let id = MotionNodeID(UInt64(idx + 1))
      let baseX = Double((idx % 40) * 18)
      let baseY = Double((idx / 40) * 20)
      store.set(node: id, property: .x, value: baseX, at: 0.0)
      store.set(node: id, property: .y, value: baseY, at: 0.0)
      store.set(node: id, property: .cornerRadius, value: 4.0, at: 0.0)
      store.set(node: id, property: .opacity, value: 0.45, at: 0.0)

      store.animate(node: id, property: .x, to: baseX + 56.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .y, to: baseY + 48.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .cornerRadius, to: 10.0, curve: curve, at: 0.0)
      store.animate(node: id, property: .opacity, to: 1.0, curve: curve, at: 0.0)
    }
    return store
  }

  private static func encodeAnimatedQuads(
    store: inout AnimationStore,
    palette: [Color],
    time: Double,
    quadCount: Int,
    shadowColor: Color,
    borderColor: Color,
    into instances: inout UniqueArray<GPUInstance>
  ) {
    _ = store.tick(at: time)
    store.clearSettledEvents()
    instances.removeAll()
    for idx in 0..<quadCount {
      let id = MotionNodeID(UInt64(idx + 1))
      let x = Float(store.value(node: id, property: .x) ?? 0.0)
      let y = Float(store.value(node: id, property: .y) ?? 0.0)
      let radius = Float(store.value(node: id, property: .cornerRadius) ?? 6.0)
      let opacity = Float(store.value(node: id, property: .opacity) ?? 1.0)
      let rect = SIMD4<Float>(x, y, 28.0, 20.0)
      let shadowRect = SIMD4<Float>(x, y + 2.0, 28.0, 20.0)
      let fill = palette[idx].scaledOpacity(by: opacity)

      instances.append(
        GPUInstance.shadow(rect: shadowRect, radius: radius, color: shadowColor, sigma: 4.0)
      )
      instances.append(
        GPUInstance.roundedRect(
          rect: rect,
          radius: radius,
          fill: fill,
          border: borderColor,
          borderWidth: 1.0
        )
      )
    }
  }

  private static func submitAnimatedQuadsFrame(
    backend: SerenaGPUBackend,
    store: inout AnimationStore,
    palette: [Color],
    time: Double,
    frameIndex: UInt64,
    quadCount: Int,
    globals: GlobalsUniform,
    shadowColor: Color,
    borderColor: Color,
    clock: ContinuousClock,
    instances: inout UniqueArray<GPUInstance>
  ) -> FrameProfileSample {
    let frameStart = clock.now
    Self.encodeAnimatedQuads(
      store: &store,
      palette: palette,
      time: time,
      quadCount: quadCount,
      shadowColor: shadowColor,
      borderColor: borderColor,
      into: &instances
    )
    let encodeElapsed = frameStart.duration(to: clock.now)
    let encodeMs = max(0.0, BenchmarkRunner.durationToMilliseconds(encodeElapsed))
    do {
      try backend.submit(globals: globals, instances: instances.span)
    } catch {
      preconditionFailure("thousand_animated_quads_gpu submit failed: \(error)")
    }
    let totalElapsed = frameStart.duration(to: clock.now)
    let totalMs = max(0.0, BenchmarkRunner.durationToMilliseconds(totalElapsed))
    let gpu = backend.lastSubmitTimings
    return FrameProfileSample(
      frameIndex: frameIndex,
      encodeMs: encodeMs + gpu.encodeMs,
      uploadMs: gpu.uploadMs,
      gpuSubmitMs: gpu.submitMs,
      readbackMs: gpu.readbackMs,
      totalFrameMs: totalMs,
      instanceCount: instances.count,
      layerPassCount: gpu.layerPassCount,
      commandBufferCount: gpu.commandBufferCount,
      drawCallCount: gpu.drawCallCount,
      wasSkipped: gpu.wasSkipped
    )
  }

  private static func backendKindLabel(_ kind: WebGPUBackendKind) -> String {
    switch kind {
    case .dawn: return "dawn"
    case .wgpuNative: return "wgpu-native"
    case .softwareReference: return "software-reference"
    case .metalNative: return "metal-native"
    }
  }
}
