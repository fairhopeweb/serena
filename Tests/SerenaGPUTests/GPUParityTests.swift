import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@Suite(
  "GPU Parity (Gradients, Scale+Rotate Layers & DstIn Masks)",
  .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired)
)
struct GPUParityTests {
  private static func renderAndCompare(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = SIMD4(0.05, 0.06, 0.08, 1.0),
    instances: [GPUInstance],
    preference: GPUBackendPreference? = nil
  ) throws -> PixelDiff {
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let gpu = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clearColor,
      executionMode: .hardwareOnly,
      backendPreference: preference
    )
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    try gpu.submit(globals: globals, instances: instances.span)
    ref.submit(globals: globals, instances: instances.span)
    return PixelDiff.compare(gpu.framebuffer, ref.framebuffer, channelTolerance: 2)
  }

  private static func makeGradientScene() -> [GPUInstance] {
    let red = Color(red: 0.95, green: 0.15, blue: 0.2, alpha: 1.0).simd
    let gold = Color(red: 1.0, green: 0.85, blue: 0.15, alpha: 1.0).simd
    let blue = Color(red: 0.15, green: 0.45, blue: 0.98, alpha: 1.0).simd
    let purple = Color(red: 0.7, green: 0.2, blue: 0.95, alpha: 1.0).simd

    // 45-degree 3-stop angled linear gradient with asymmetric start=(0.15, 0.1) end=(0.95, 0.9).
    let linRect = SIMD4<Float>(8, 8, 72, 72)
    let p0 = SIMD2<Float>(linRect.x + 0.15 * linRect.z, linRect.y + 0.1 * linRect.w)
    let p1 = SIMD2<Float>(linRect.x + 0.95 * linRect.z, linRect.y + 0.9 * linRect.w)
    let d = p1 - p0
    let k = d / (d.x * d.x + d.y * d.y)
    let center = SIMD2<Float>(linRect.x + linRect.z * 0.5, linRect.y + linRect.w * 0.5)
    let bias = (center.x - p0.x) * k.x + (center.y - p0.y) * k.y - 0.5
    let linUV = SIMD4<Float>(k.x, k.y, 0.0, bias)

    // Custom-center radial gradient with startRadius=8, endRadius=44 -> base=8/44.
    let radRect = SIMD4<Float>(92, 8, 72, 72)
    let radUV = SIMD4<Float>(24, 28, 44, 44)
    let base: Float = 8.0 / 44.0
    let radMid: Float = base + 0.5 * (1.0 - base)

    // 3-stop angular gradient centered at (0.5, 0.5).
    let angRect = SIMD4<Float>(176, 8, 72, 72)
    let angUV = SIMD4<Float>(36, 36, -1.0, Float.pi * 0.5)

    return [
      GPUInstance(
        rect: linRect, radii: SIMD4(repeating: 10), fill: red, border: gold,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: linUV
      ),
      GPUInstance(
        rect: linRect, radii: SIMD4(repeating: 10), fill: gold, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: linUV
      ),
      GPUInstance(
        rect: radRect, radii: SIMD4(repeating: 12), fill: gold, border: red,
        params: SIMD4(base, PrimitiveKind.radialGradient.shaderValue, 0.5, radMid + 2.0), uv: radUV
      ),
      GPUInstance(
        rect: radRect, radii: SIMD4(repeating: 12), fill: red, border: purple,
        params: SIMD4(radMid + 2.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: radUV
      ),
      GPUInstance(
        rect: angRect, radii: SIMD4(repeating: 36), fill: red, border: gold,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: angUV
      ),
      GPUInstance(
        rect: angRect, radii: SIMD4(repeating: 36), fill: gold, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: angUV
      ),
    ]
  }

  private static func makeScaleRotateLayerScene() -> [GPUInstance] {
    [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 200, 180),
        fill: Color(red: 0.08, green: 0.1, blue: 0.14, alpha: 1.0)
      ),
      GPUInstance.layerBegin(
        rect: SIMD4(70, 60, 60, 60),
        opacity: 0.95,
        rotation: Float.pi * 0.25,
        pivot: SIMD2(100, 90),
        scale: SIMD2(1.5, 0.75),
        scalePivot: SIMD2(100, 90)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(70, 60, 60, 60),
        radius: 8,
        fill: Color(red: 0.95, green: 0.35, blue: 0.2, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(82, 72, 24, 24),
        radius: 4,
        fill: Color(red: 0.2, green: 0.9, blue: 0.85, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
    ]
  }

  private static func makeDstInMaskScene() -> [GPUInstance] {
    let red = Color(red: 1.0, green: 0.25, blue: 0.2, alpha: 1.0).simd
    let blue = Color(red: 0.15, green: 0.55, blue: 1.0, alpha: 1.0).simd
    return [
      GPUInstance.roundedRect(
        rect: SIMD4(0, 0, 180, 140),
        fill: Color(red: 0.07, green: 0.09, blue: 0.12, alpha: 1.0)
      ),
      // Outer layer with gradient content + 2-triangle diamond DstIn mask.
      GPUInstance.layerBegin(rect: SIMD4(16, 16, 100, 100), opacity: 1.0),
      GPUInstance(
        rect: SIMD4(16, 16, 100, 100),
        fill: red,
        border: .zero,
        params: SIMD4(0, PrimitiveKind.verticalGradient.shaderValue, 0.5, 1.0),
        uv: blue
      ),
      GPUInstance.layerBegin(
        rect: SIMD4(16, 16, 100, 100), opacity: 1.0, blendMode: .destinationIn),
      GPUInstance(
        rect: SIMD4(24, 24, 84, 42),
        radii: SIMD4(66, 24, 108, 66),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(7, PrimitiveKind.triangle.shaderValue, 0, 1),
        uv: SIMD4(24, 66, 0, 0)
      ),
      GPUInstance(
        rect: SIMD4(24, 66, 84, 42),
        radii: SIMD4(24, 66, 108, 66),
        fill: SIMD4(1, 1, 1, 1),
        params: SIMD4(7, PrimitiveKind.triangle.shaderValue, 0, 1),
        uv: SIMD4(66, 108, 0, 0)
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
      // Second masked layer: circle mask cutting out a solid teal rect.
      GPUInstance.layerBegin(rect: SIMD4(122, 26, 48, 48), opacity: 0.9),
      GPUInstance.roundedRect(
        rect: SIMD4(122, 26, 48, 48),
        fill: Color(red: 0.2, green: 0.95, blue: 0.65, alpha: 1.0)
      ),
      GPUInstance.layerBegin(rect: SIMD4(122, 26, 48, 48), opacity: 1.0, blendMode: .destinationIn),
      GPUInstance.roundedRect(
        rect: SIMD4(126, 30, 40, 40),
        radius: 20,
        fill: .white
      ),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]
  }

  @Test("Multi-stop angled linear, custom radial, and angular gradients match SerenaRef delta <= 2")
  func multiStopGradientsGPUParity() throws {
    let scene = Self.makeGradientScene()
    let diffDefault = try Self.renderAndCompare(width: 256, height: 88, instances: scene)
    #expect(diffDefault.maxChannelDelta <= 2)

    #if BundledWGPU
      let diffWGPU = try Self.renderAndCompare(
        width: 256, height: 88, instances: scene, preference: .wgpu
      )
      #expect(diffWGPU.maxChannelDelta <= 2)
    #endif
  }

  @Test("Scaled (1.5, 0.75) + rotated (pi/4) offscreen layer matches SerenaRef without corner clip")
  func scaleRotateLayerGPUParity() throws {
    let scene = Self.makeScaleRotateLayerScene()
    let globals = GlobalsUniform(viewport: SIMD2(200, 180))
    let clear = SIMD4<Float>(0.05, 0.06, 0.08, 1.0)
    let gpu = try SerenaGPUBackend(
      width: 200, height: 180, clearColor: clear, executionMode: .hardwareOnly
    )
    var ref = SerenaRefBackend(width: 200, height: 180, clearColor: clear)
    try gpu.submit(globals: globals, instances: scene.span)
    ref.submit(globals: globals, instances: scene.span)

    let diff = PixelDiff.compare(gpu.framebuffer, ref.framebuffer, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)

    // Verify rotated+scaled tip at (130, 120) is visible outside unrotated [70..130, 60..120].
    let cornerTip = gpu.framebuffer.pixel(x: 130, y: 120)
    #expect(cornerTip.r > 180)

    #if BundledWGPU
      let diffWGPU = try Self.renderAndCompare(
        width: 200, height: 180, instances: scene, preference: .wgpu
      )
      #expect(diffWGPU.maxChannelDelta <= 2)
    #endif
  }

  @Test("DstIn alpha-masked layers match SerenaRef and reuse targets across steady frames")
  func dstInMaskGPUParityAndZeroSteadyAllocations() throws {
    let scene = Self.makeDstInMaskScene()
    let globals = GlobalsUniform(viewport: SIMD2(180, 140))
    let clear = SIMD4<Float>(0.05, 0.06, 0.08, 1.0)

    let gpu = try SerenaGPUBackend(
      width: 180, height: 140, clearColor: clear, executionMode: .hardwareOnly
    )
    var ref = SerenaRefBackend(width: 180, height: 140, clearColor: clear)
    try gpu.submit(globals: globals, instances: scene.span)
    ref.submit(globals: globals, instances: scene.span)

    let diff = PixelDiff.compare(gpu.framebuffer, ref.framebuffer, channelTolerance: 2)
    #expect(diff.maxChannelDelta <= 2)

    // Diamond center is lit; unmasked corner (22, 22) shows background instead of red.
    #expect(gpu.framebuffer.pixel(x: 66, y: 66).r > 140)
    #expect(gpu.framebuffer.pixel(x: 22, y: 22).r < 85)

    // Steady frame 2: zero target allocations and partial-damage skip!
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.lastFramePlan.layerPlan.targetAllocationsThisFrame == 0)
    #expect(gpu.lastFramePlan.skippedRedraw)

    // Mutate only a non-masked rect added outside -> partial damage still matches SerenaRef!
    var mutated = scene
    mutated.append(
      GPUInstance.roundedRect(
        rect: SIMD4(126, 92, 36, 32), radius: 6,
        fill: Color(red: 1.0, green: 0.9, blue: 0.2, alpha: 1.0)
      )
    )
    try gpu.submit(globals: globals, instances: mutated.span)
    ref.submit(globals: globals, instances: mutated.span)
    let partialDiff = PixelDiff.compare(gpu.framebuffer, ref.framebuffer, channelTolerance: 2)
    #expect(partialDiff.maxChannelDelta <= 2)

    #if BundledWGPU
      let diffWGPU = try Self.renderAndCompare(
        width: 180, height: 140, instances: scene, preference: .wgpu
      )
      #expect(diffWGPU.maxChannelDelta <= 2)
    #endif
  }
}
