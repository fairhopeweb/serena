#if os(macOS) && SerenaMetal
  internal import IOSurface
  internal import Metal

  /// Offscreen Metal producer. Its queue, depth target and MSAA color attachment belong
  /// only to the producer. The resolved planes and ready event cross the renderer boundary.
  final class CubeProducer {
    static let size = 128

    enum Failure: Error { case unavailable, texture, pipeline, command }

    let queue: any MTLCommandQueue
    let ready: any MTLSharedEvent
    let surfaces: [IOSurface]
    private let resolved: [any MTLTexture]
    private let color: any MTLTexture
    private let depth: any MTLTexture
    private let depthState: any MTLDepthStencilState
    private let pipeline: any MTLRenderPipelineState

    init(device: any MTLDevice) throws {
      guard device.supportsTextureSampleCount(4), let queue = device.makeCommandQueue(),
        let ready = device.makeSharedEvent()
      else { throw Failure.unavailable }
      self.queue = queue
      self.ready = ready
      (surfaces, resolved) = try Self.slots(device)
      color = try Self.multisample(device, .bgra8Unorm)
      depth = try Self.multisample(device, .depth32Float)
      let stencil = MTLDepthStencilDescriptor()
      stencil.isDepthWriteEnabled = true
      stencil.depthCompareFunction = .less
      guard let test = device.makeDepthStencilState(descriptor: stencil) else {
        throw Failure.pipeline
      }
      depthState = test
      let library = try device.makeLibrary(source: Self.shader, options: nil)
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.rasterSampleCount = 4
      descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
      descriptor.depthAttachmentPixelFormat = .depth32Float
      descriptor.vertexFunction = library.makeFunction(name: "cubeVertex")
      descriptor.fragmentFunction = library.makeFunction(name: "cubeFragment")
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func slots(
      _ device: any MTLDevice
    ) throws -> ([IOSurface], [any MTLTexture]) {
      var surfaces: [IOSurface] = []
      var textures: [any MTLTexture] = []
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
      descriptor.usage = [.renderTarget, .shaderRead]
      descriptor.storageMode = .shared
      for _ in 0..<3 {
        guard
          let surface = IOSurface(properties: [
            .width: size, .height: size, .bytesPerElement: 4, .pixelFormat: 0x4247_5241,
          ])
        else { throw Failure.texture }
        // IOSurface is toll-free bridged to IOSurfaceRef. The slot array owns both objects.
        let ref = unsafe unsafeBitCast(surface, to: IOSurfaceRef.self)
        guard let output = device.makeTexture(descriptor: descriptor, iosurface: ref, plane: 0)
        else { throw Failure.texture }
        surfaces.append(surface)
        textures.append(output)
      }
      return (surfaces, textures)
    }

    private static func multisample(
      _ device: any MTLDevice, _ format: MTLPixelFormat
    ) throws -> any MTLTexture {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: size, height: size, mipmapped: false)
      descriptor.usage = .renderTarget
      descriptor.textureType = .type2DMultisample
      descriptor.storageMode = .private
      descriptor.sampleCount = 4
      guard let target = device.makeTexture(descriptor: descriptor) else { throw Failure.texture }
      return target
    }

    func draw(
      slot: Int, tick: UInt64, onCompleted: (@Sendable (Double) -> Void)? = nil
    ) throws {
      guard resolved.indices.contains(slot), let buffer = queue.makeCommandBuffer() else {
        throw Failure.command
      }
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = color
      pass.colorAttachments[0].resolveTexture = resolved[slot]
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .multisampleResolve
      pass.depthAttachment.texture = depth
      pass.depthAttachment.loadAction = .clear
      pass.depthAttachment.clearDepth = 1
      pass.depthAttachment.storeAction = .dontCare
      guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
        throw Failure.command
      }
      encoder.setRenderPipelineState(pipeline)
      encoder.setDepthStencilState(depthState)
      encoder.drawPrimitives(
        type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: 1,
        baseInstance: Int(tick % 240))
      encoder.endEncoding()
      buffer.encodeSignalEvent(ready, value: tick)
      if let onCompleted {
        buffer.addCompletedHandler { result in
          let duration = result.gpuEndTime - result.gpuStartTime
          onCompleted(result.status == .completed ? duration : -1)
        }
      }
      buffer.commit()
    }

    private static let shader = """
      #include <metal_stdlib>
      using namespace metal;

      struct Vertex { float4 position [[position]]; float3 tint; };

      vertex Vertex cubeVertex(uint id [[vertex_id]], uint tick [[instance_id]]) {
        constexpr uint corners[] = { 0, 1, 2, 1, 3, 2 };
        uint face = id / 6, corner = corners[id % 6];
        float3 v = float3((corner & 1) ? 1 : -1, (corner & 2) ? 1 : -1, (face & 1) ? 1 : -1);
        if (face >= 4) v = v.yzx;
        else if (face >= 2) v = v.zxy;
        float a = 0.026179939 * float(tick), s = sin(a), c = cos(a);
        v.xz = float2(c * v.x + s * v.z, -s * v.x + c * v.z);
        v.yz = float2(0.96 * v.y - 0.28 * v.z, 0.28 * v.y + 0.96 * v.z);
        float z = 4.0 + v.z;
        float3 tint = float3(128, 64, 192);
        if (face != 0) tint = float3(32 + 32 * face, 200, 64);
        return { float4(1.9 * v.xy, z - 2.0, z), tint / 255.0 };
      }

      fragment float4 cubeFragment(Vertex v [[stage_in]]) {
        constexpr float alpha = 128.0 / 255.0;
        return float4(v.tint * alpha, alpha);
      }
      """
  }
#endif
