#if os(macOS) && SerenaMetal
  internal import IOSurface
  internal import Metal
  import SerenaCore
  import SerenaGPU
  import SerenaMetalInterop
  import SerenaRender
  import SerenaRuntime
  import Synchronization
  import Testing

  @Suite("External Metal texture lifetime")
  struct ExternalMetalResidencyTests {
    private let registry = ExternalTextureRegistry.shared

    @Test("1,000 direct texture swaps, resize churn and close balance all window gauges")
    func residency() throws {
      guard let device = MTLCreateSystemDefaultDevice() else {
        if GPUTestEnvironment.requiresGPU { Issue.record("No Metal adapter") }
        return
      }
      let gpu = try SerenaGPUBackend(
        width: 16, height: 16, executionMode: .hardwareOnly, backendPreference: .metal)
      let owner = try #require(gpu.gpuResourceOwnerID)
      let fence = try #require(device.makeSharedEvent())
      let event = try #require(ExternalMetalEventHandle(retaining: fence))
      #expect(event.unretainedAddress != 0)
      let exposed = try #require(ExternalMetalDeviceHandle())
      #expect(exposed.unretainedAddress != 0)
      for resize in 0..<10 {
        let size = 8 + resize
        let textures = try makeTextures(device, size: size)
        let descriptor = ExternalTextureDescriptor(
          width: size, height: size, pixelFormat: .rgba8Unorm, alphaMode: .straight)
        let id = try registry.register(descriptor: descriptor, textures: textures)
        defer { registry.unregister(id: id) }
        var quad = GPUInstance.image(
          rect: SIMD4(0, 0, 16, 16), uv: SIMD4(0, 0, Float(size), Float(size)), pageIndex: 0)
        quad.bindExternalTexture(id, flags: descriptor.imageFlags)
        let scene = [quad]
        let globals = GlobalsUniform(viewport: SIMD2(Float(16 + resize), 16))
        var prior: ExternalMetalCompletion?
        for tick in 0..<100 {
          let value = UInt64(resize * 100 + tick + 1)
          fence.signaledValue = value
          let completion = try #require(
            registry.publish(id: id, slot: tick % 3, waitEvent: event, waitValue: value))
          if let prior { #expect(prior.event.signaledValue == prior.value) }
          #expect(completion.event.signaledValue < completion.value)
          try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
          #expect(!gpu.lastFramePlan.skippedRedraw)
          let inventory = try #require(gpu.gpuInventory())
          let count = min(3, tick + 1)
          let targets = (16 + resize) * 16 * 12
          #expect(inventory.bytes.textures == UInt64(21 + targets + count * size * size * 4))
          #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == inventory.bytes)
          prior = completion
        }
        registry.unregister(id: id)
        if let prior { #expect(prior.event.signaledValue == prior.value) }
        try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
        let idle = try #require(gpu.gpuInventory())
        #expect(idle.bytes.textures == UInt64(21 + (16 + resize) * 16 * 12))
      }
      gpu.closeGPUResources()
      #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
    }

    @Test("Reject invalid handles, duplicate slots and reuse of the current read slot")
    func validate() throws {
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      let textures = try makeTextures(device, size: 8)
      let descriptor = ExternalTextureDescriptor(width: 8, height: 8, pixelFormat: .rgba8Unorm)
      #expect(ExternalMetalTextureHandle(retaining: device) == nil)
      #expect(ExternalMetalEventHandle(retaining: device) == nil)
      #expect(ExternalIOSurfaceHandle(retaining: device) == nil)
      #expect(throws: ExternalTextureError.incompatibleTexture) {
        try registry.register(descriptor: descriptor, textures: [textures[0], textures[0]])
      }
      let id = try registry.register(descriptor: descriptor, textures: textures)
      defer { registry.unregister(id: id) }
      let ready = try #require(device.makeSharedEvent())
      let event = try #require(ExternalMetalEventHandle(retaining: ready))
      ready.signaledValue = 1
      #expect(registry.publish(id: id, slot: -1, waitEvent: event, waitValue: 1) == nil)
      #expect(registry.texture(id)?.revision == 0)
      let first = try #require(registry.publish(id: id, slot: 0, waitEvent: event, waitValue: 1))
      #expect(registry.publish(id: id, slot: 0, waitEvent: event, waitValue: 1) == nil)
      #expect(registry.publish(id: id, slot: 1, waitEvent: first.event, waitValue: 1) == nil)
      #expect(first.event.signaledValue == 0)
      #expect(registry.texture(id)?.revision == 1)
      let next = try #require(registry.publish(id: id, slot: 1, waitEvent: event, waitValue: 1))
      #expect(registry.texture(id)?.revision == 2)
      #expect(first.event.signaledValue == first.value)
      registry.unregister(id: id)
      #expect(next.event.signaledValue == next.value)
      #expect(registry.publish(id: id, slot: 2, waitEvent: event, waitValue: 1) == nil)
    }

    @Test("Reject aliased IOSurface views and sizes beyond the Metal adapter limit")
    func sharedStorage() throws {
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      let surface = try #require(
        IOSurface(properties: [
          .width: 8, .height: 8, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
        ]))
      let iosurface = try #require(ExternalIOSurfaceHandle(retaining: surface))
      let oversized = ExternalTextureDescriptor(width: 32_768, height: 1, pixelFormat: .bgra8Unorm)
      #expect(throws: ExternalTextureError.invalidDimensions) {
        try registry.register(descriptor: oversized, surfaces: [iosurface])
      }
      let descriptor = ExternalTextureDescriptor(width: 8, height: 8, pixelFormat: .bgra8Unorm)
      let layout = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
      layout.storageMode = .shared
      layout.usage = .shaderRead
      // The surface owns the toll-free bridged backing until both Metal views retain it.
      let backing = unsafe unsafeBitCast(surface, to: IOSurfaceRef.self)
      let textures = try (0..<2).map { _ in
        let view = try #require(
          device.makeTexture(descriptor: layout, iosurface: backing, plane: 0))
        return try #require(ExternalMetalTextureHandle(retaining: view))
      }
      #expect(throws: ExternalTextureError.incompatibleTexture) {
        try registry.register(descriptor: descriptor, textures: textures)
      }
    }

    @Test("A retired slot waits for both command buffers, even after unregister")
    func delayedRead() async throws {
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      let textures = try makeTextures(device, size: 8)
      let d = ExternalTextureDescriptor(width: 8, height: 8, pixelFormat: .rgba8Unorm)
      let id = try registry.register(descriptor: d, textures: [textures[1]])
      defer { registry.unregister(id: id) }
      let gate = try registry.register(descriptor: d, textures: [textures[2]])
      defer { registry.unregister(id: gate) }
      let ready = try #require(device.makeSharedEvent())
      let extraWait = try #require(device.makeSharedEvent())
      defer {
        if ready.signaledValue == 0 { ready.signaledValue = 1 }
        if extraWait.signaledValue == 0 { extraWait.signaledValue = 1 }
      }
      let firstEvent = try #require(ExternalMetalEventHandle(retaining: ready))
      let lastEvent = try #require(ExternalMetalEventHandle(retaining: extraWait))
      let completion = try #require(
        registry.publish(id: id, slot: 0, waitEvent: firstEvent, waitValue: 1))
      _ = try #require(registry.publish(id: gate, slot: 0, waitEvent: lastEvent, waitValue: 1))

      // A trailing provider runs after the renderer has reserved all preceding slots. This
      // handshake makes teardown deterministic even when one window starts much later.
      let reservations = Atomic<Int>(0)
      let marker = try registry.register(descriptor: d) {
        _ = reservations.wrappingAdd(1, ordering: .releasing)
        return nil
      }
      defer { registry.unregister(id: marker) }
      func quad(_ stream: ExternalTextureID, _ x: Float) -> GPUInstance {
        var image = GPUInstance.image(
          rect: SIMD4(x, 0, 8, 8), uv: SIMD4(0, 0, 8, 8), pageIndex: 0)
        image.bindExternalTexture(stream, flags: d.imageFlags)
        return image
      }
      let firstScene = [quad(id, 0), quad(marker, 8)]
      let secondScene = [quad(id, 0), quad(gate, 8), quad(marker, 8)]
      let a = Task { try await Consumer().draw(firstScene) }
      let b = Task { try await Consumer().draw(secondScene) }
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while reservations.load(ordering: .acquiring) < 2 {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(1))
      }
      registry.unregister(id: id)
      #expect(completion.event.signaledValue == 0)
      let timeout = Task {
        try await Task.sleep(for: .seconds(5))
        Issue.record("First consumer did not finish while the second queue was blocked")
        extraWait.signaledValue = 1
      }
      defer { timeout.cancel() }
      ready.signaledValue = 1
      let first = try await a.value
      #expect(completion.event.signaledValue == 0)
      extraWait.signaledValue = 1
      let second = try await b.value
      #expect(first == second && first != .clear)
      #expect(completion.event.signaledValue == completion.value)
    }

    private actor Consumer {
      nonisolated let executor = DedicatedThreadExecutor(name: "serena.external.read")
      nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe executor.asUnownedSerialExecutor()
      }

      func draw(_ scene: [GPUInstance]) throws -> RGBA8Pixel {
        let gpu = try SerenaGPUBackend(
          width: 16, height: 8, executionMode: .hardwareOnly, backendPreference: .metal)
        try gpu.submit(globals: .init(viewport: SIMD2(16, 8)), instances: scene.span)
        return gpu.framebuffer.pixel(x: 4, y: 4)
      }
    }

    private func makeTextures(_ device: any MTLDevice, size: Int) throws
      -> [ExternalMetalTextureHandle]
    {
      let layout = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
      layout.usage = [.shaderRead, .renderTarget]
      layout.storageMode = .shared
      return try (0..<3).map { index in
        let texture = try #require(device.makeTexture(descriptor: layout))
        let bytes = [UInt8](repeating: UInt8(index * 100), count: size * size * 4)
        bytes.withUnsafeBytes { buffer in
          guard let start = buffer.baseAddress else { return }
          unsafe texture.replace(
            region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
            withBytes: start, bytesPerRow: size * 4)
        }
        return try #require(ExternalMetalTextureHandle(retaining: texture))
      }
    }
  }
#endif
