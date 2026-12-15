import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite(
  "SerenaMetal Parity (Gradients, Scale+Rotate Layers & DstIn Masks)",
  .enabled(if: MetalTestEnv.isMetalAvailableOrRequired)
)
struct MetalGradientAndLayerParityTests {
  private static func renderMetalAndRef(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = SIMD4(0.04, 0.05, 0.08, 1.0),
    instances: [GPUInstance]
  ) throws -> (metal: RGBA8Framebuffer, ref: RGBA8Framebuffer, diff: PixelDiff) {
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let renderer = try MetalRenderer()
    let maxDim = renderer.context.adapterInfo.maxTextureDimension2D
    var planner = LayerPlanner(maxTargetDimension: maxDim)
    let plan = planner.plan(
      instances: instances.span,
      viewport: globals.viewport
    )
    let metalFB = try renderer.renderOffscreen(
      width: width,
      height: height,
      clearColor: clearColor,
      globals: globals,
      instances: instances.span,
      layerPlan: plan,
      retainedLayerIDs: MetalParityHelpers.retainedIDs(from: planner),
      keptDraw: .whole(reason: .firstFrame),
      variant: .windfoil,
      pinnedEnabled: true
    )
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clearColor)
    ref.submit(globals: globals, instances: instances.span)
    let diff = PixelDiff.compare(metalFB, ref.framebuffer, channelTolerance: 2)
    return (metalFB, ref.framebuffer, diff)
  }

  @Test("Metal multi-stop angled linear, custom radial, and angular gradients match SerenaRef <= 2")
  func metalMultiStopGradientsParity() throws {
    let red = Color(red: 0.95, green: 0.15, blue: 0.2, alpha: 1.0).simd
    let gold = Color(red: 1.0, green: 0.85, blue: 0.15, alpha: 1.0).simd
    let blue = Color(red: 0.15, green: 0.45, blue: 0.98, alpha: 1.0).simd

    let linRect = SIMD4<Float>(8, 8, 72, 72)
    let p0 = SIMD2<Float>(linRect.x + 0.1 * linRect.z, linRect.y + 0.15 * linRect.w)
    let p1 = SIMD2<Float>(linRect.x + 0.9 * linRect.z, linRect.y + 0.85 * linRect.w)
    let d = p1 - p0
    let k = d / (d.x * d.x + d.y * d.y)
    let center = SIMD2<Float>(linRect.x + linRect.z * 0.5, linRect.y + linRect.w * 0.5)
    let bias = (center.x - p0.x) * k.x + (center.y - p0.y) * k.y - 0.5
    let linUV = SIMD4<Float>(k.x, k.y, 0.0, bias)

    let radRect = SIMD4<Float>(92, 8, 72, 72)
    let radUV = SIMD4<Float>(22, 26, 46, 46)

    let angRect = SIMD4<Float>(176, 8, 72, 72)
    let angUV = SIMD4<Float>(36, 36, -1.0, Float.pi * 0.5)

    let instances: [GPUInstance] = [
      GPUInstance(
        rect: linRect, radii: SIMD4(repeating: 10), fill: red, border: gold,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: linUV
      ),
      GPUInstance(
        rect: linRect, radii: SIMD4(repeating: 10), fill: gold, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: linUV
      ),
      GPUInstance(
        rect: radRect, radii: SIMD4(repeating: 10), fill: red, border: gold,
        params: SIMD4(0.15, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.55), uv: radUV
      ),
      GPUInstance(
        rect: radRect, radii: SIMD4(repeating: 10), fill: gold, border: blue,
        params: SIMD4(2.55, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: radUV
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

    let (_, _, diff) = try Self.renderMetalAndRef(width: 256, height: 88, instances: instances)
    #expect(diff.maxChannelDelta <= 2)
  }

  @Test("Metal simultaneous scale (1.5, 0.75) + rotate (pi/4) layer matches SerenaRef <= 2")
  func metalScaleRotateLayerParity() throws {
    let instances: [GPUInstance] = [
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
        radius: 6,
        fill: Color(red: 0.95, green: 0.35, blue: 0.2, alpha: 1.0)
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(82, 72, 24, 24),
        radius: 4,
        fill: Color(red: 0.2, green: 0.9, blue: 0.85, alpha: 1.0)
      ),
      GPUInstance.layerEnd(),
    ]
    let (metalFB, _, diff) = try Self.renderMetalAndRef(
      width: 200, height: 180, instances: instances
    )
    #expect(diff.maxChannelDelta <= 2)
    // Rotated + scaled corner outside original unrotated rect must be lit!
    #expect(metalFB.pixel(x: 130, y: 120).r > 180)
  }

  @Test("Metal DstIn alpha-masked layer (diamond + rotated mask) matches SerenaRef <= 2")
  func metalDstInMaskParity() throws {
    let red = Color(red: 1.0, green: 0.25, blue: 0.2, alpha: 1.0).simd
    let blue = Color(red: 0.15, green: 0.55, blue: 1.0, alpha: 1.0).simd
    let instances: [GPUInstance] = [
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
      // Rotated mask cutting a green rect.
      GPUInstance.layerBegin(rect: SIMD4(126, 26, 56, 56), opacity: 1.0),
      GPUInstance.roundedRect(
        rect: SIMD4(126, 26, 56, 56),
        fill: Color(red: 0.15, green: 0.92, blue: 0.45, alpha: 1.0)
      ),
      GPUInstance.layerBegin(
        rect: SIMD4(136, 36, 36, 36),
        opacity: 1.0,
        blendMode: .destinationIn,
        rotation: Float.pi * 0.25,
        pivot: SIMD2(154, 54)
      ),
      GPUInstance.roundedRect(rect: SIMD4(136, 36, 36, 36), fill: .white),
      GPUInstance.layerEnd(),
      GPUInstance.layerEnd(),
    ]
    let (metalFB, _, diff) = try Self.renderMetalAndRef(
      width: 196, height: 132, instances: instances
    )
    #expect(diff.maxChannelDelta <= 2)
    #expect(metalFB.pixel(x: 66, y: 66).r > 140)
    #expect(metalFB.pixel(x: 20, y: 20).r < 85)
    #expect(metalFB.pixel(x: 154, y: 54).g > 200)
    #expect(metalFB.pixel(x: 129, y: 29).g < 85)
  }
}
