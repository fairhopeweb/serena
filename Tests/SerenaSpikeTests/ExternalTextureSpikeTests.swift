#if os(macOS) && SerenaMetal
  import Metal
  import SerenaCore
  import SerenaGPU
  import SerenaMetalInterop
  import SerenaRender
  import SerenaUI
  import Synchronization
  import Testing

  @testable import SerenaRuntime

  /// A producer that cannot use the app actor or the renderer command queue.
  private actor RotatingCube {
    let id: ExternalTextureID
    private let cube: CubeProducer
    private let ready: ExternalMetalEventHandle
    private var releases = [ExternalMetalCompletion?](repeating: nil, count: 3)

    init(device: any MTLDevice) throws {
      let cube = try CubeProducer(device: device)
      self.cube = cube
      ready = try #require(ExternalMetalEventHandle(retaining: cube.ready))
      let slots = try cube.surfaces.map { slot in
        try #require(ExternalIOSurfaceHandle(retaining: slot))
      }
      id = try ExternalTextureRegistry.shared.register(
        descriptor: .init(
          width: CubeProducer.size, height: CubeProducer.size,
          pixelFormat: .bgra8Unorm, alphaMode: .premultiplied, colorSpace: .srgb),
        surfaces: slots)
    }

    func publish(_ tick: UInt64) async throws {
      let slot = Int((tick - 1) % 3)
      try await wait(releases[slot])
      try cube.draw(slot: slot, tick: tick)
      let completion: ExternalMetalCompletion = try #require(
        ExternalTextureRegistry.shared.publish(
          id: id, slot: slot, waitEvent: ready, waitValue: tick))
      releases[slot] = completion
    }

    func drain() async throws {
      for completion in releases { try await wait(completion) }
    }

    private func wait(_ completion: ExternalMetalCompletion?) async throws {
      guard let completion else { return }
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while completion.event.signaledValue < completion.value {
        guard ContinuousClock.now < deadline else { throw CubeProducer.Failure.command }
        try await Task.sleep(for: .microseconds(200))
      }
    }
  }

  @Suite("External texture hardware composition")
  struct ExternalTextureSpikeTests {
    private final class WakeCounter: Sendable {
      let count = Atomic<Int>(0)
    }

    @Test("A fenced 4× MSAA cube scrolls under glass with no app commits")
    @AppActor
    func cube() async throws {
      guard let device = MTLCreateSystemDefaultDevice() else {
        if GPUTestEnvironment.requiresGPU { Issue.record("No Metal adapter") }
        return
      }
      let cube = try RotatingCube(device: device)
      let id = cube.id
      defer { ExternalTextureRegistry.shared.unregister(id: id) }
      try await cube.publish(1)
      let root = ZStack(alignment: .top) {
        Color.black.frame(width: 128, height: 128)
        ScrollView(showsIndicators: false) {
          VStack(spacing: 0) {
            ExternalTextureView(id: id, nearest: true).frame(width: 128, height: 128)
            Color.black.frame(width: 128, height: 128)
          }
        }.id("scroll")
        Color.clear.frame(width: 84, height: 18).glassEffect()
      }
      SerenaGPUBackend.registerAsDefaultPipelineBackend()
      let host = await SerenaAppHost.start(
        root: root, width: 128, height: 128, preferNativeWebGPU: true)
      let pipeline = host.pipeline
      let wakes = WakeCounter()
      await pipeline.setLiveWakeHandler { _ = wakes.count.wrappingAdd(1, ordering: .relaxed) }
      _ = try await host.commitAndRender(at: 0)
      try #require(await pipeline.isUsingHardwareGPU)
      let first = try await pipeline.captureFramebuffer()
      try verifyCenter(first)
      await host.setScrollOffset(forKey: "scroll", offset: SIMD2(0, 16))
      let commit = await pipeline.lastCommitID
      let start = wakes.count.load(ordering: .relaxed)
      try await drive(cube, pipeline)
      let last = try await pipeline.captureFramebuffer()
      #expect(first != last)
      #expect(last.pixel(x: 64, y: 124) == .black)
      #expect(wakes.count.load(ordering: .relaxed) >= start + 119)
      #expect(await pipeline.lastCommitID == commit)
      #expect(await pipeline.renderedCommitID == commit)
      ExternalTextureRegistry.shared.unregister(id: id)
      _ = try await pipeline.renderFrame(at: 1.1)
      try await cube.drain()
      #expect(ExternalTextureRegistry.shared.descriptor(for: id) == nil)
      let closed = try await pipeline.captureFramebuffer()
      #expect(closed.pixel(x: 64, y: 64) == .black)
    }

    @RenderActor
    private func drive(_ cube: RotatingCube, _ pipeline: RenderPipeline) async throws {
      for tick in 2...120 {
        try await cube.publish(UInt64(tick))
        _ = try pipeline.renderFrame(at: Double(tick) / 120, readback: tick == 120)
      }
    }

    private func verifyCenter(_ frame: RGBA8Framebuffer) throws {
      let actual = frame.pixel(x: 64, y: 64)
      // MSAA resolves the uniform front face into premultiplied BGRA (96, 32, 64, 128).
      // The reference is computed from unassociated channels blended over opaque black.
      let alpha = Float(128) / 255
      func channel(_ value: Float) -> Int {
        let linear = RGBA8Framebuffer.srgbToLinear(value / 128) * alpha
        return Int((RGBA8Framebuffer.linearToSRGB(linear) * 255).rounded())
      }
      #expect(abs(Int(actual.r) - channel(64)) <= 1)
      #expect(abs(Int(actual.g) - channel(32)) <= 1)
      #expect(abs(Int(actual.b) - channel(96)) <= 1)
      #expect(actual.a == 255)
    }
  }
#endif
