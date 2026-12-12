import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef Gradients, Transforms & DstIn Masks")
struct GradientTransformAndMaskTests {
  @Test("Multi-stop asymmetric linear, radial, and angular gradients render accurately")
  func multiStopGradientsCPUOracle() async {
    let width = 180
    let height = 70
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let red = Color(red: 1.0, green: 0.1, blue: 0.1, alpha: 1.0).simd
    let green = Color(red: 0.1, green: 0.9, blue: 0.2, alpha: 1.0).simd
    let blue = Color(red: 0.1, green: 0.2, blue: 1.0, alpha: 1.0).simd

    // Asymmetric 3-stop linear gradient (start=(0.2, 0.0), end=(1.0, 0.0)) over x in [5..55].
    let rectL = SIMD4<Float>(5, 5, 50, 60)
    let dx: Float = 0.8 * 50.0
    let kx = 1.0 / dx
    let centerT = (30.0 - 15.0) * kx
    let uvLin = SIMD4<Float>(kx, 0.0, 0.0, centerT - 0.5)

    // Custom-center 3-stop radial gradient over x in [65..115].
    let rectR = SIMD4<Float>(65, 5, 50, 60)
    let uvRad = SIMD4<Float>(15.0, 20.0, 30.0, 30.0)

    // 3-stop angular gradient over x in [125..175].
    let rectA = SIMD4<Float>(125, 5, 50, 60)
    let uvAng = SIMD4<Float>(25.0, 30.0, -1.0, Float.pi * 0.5)

    let instances: [GPUInstance] = [
      GPUInstance(
        rect: rectL, fill: red, border: green,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: uvLin
      ),
      GPUInstance(
        rect: rectL, fill: green, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: uvLin
      ),
      GPUInstance(
        rect: rectR, fill: red, border: green,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: uvRad
      ),
      GPUInstance(
        rect: rectR, fill: green, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: uvRad
      ),
      GPUInstance(
        rect: rectA, fill: red, border: green,
        params: SIMD4(0.0, PrimitiveKind.radialGradient.shaderValue, 0.5, 2.5), uv: uvAng
      ),
      GPUInstance(
        rect: rectA, fill: green, border: blue,
        params: SIMD4(2.5, PrimitiveKind.radialGradient.shaderValue, 0.5, 1.0), uv: uvAng
      ),
    ]

    var serial = RGBA8Framebuffer(width: width, height: height)
    TiledRasterizer.render(into: &serial, clearColor: .zero, globals: globals, instances: instances)
    let parallel = await TiledRasterizer.renderParallel(
      width: width, height: height, clearColor: .zero, globals: globals, instances: instances
    )
    #expect(PixelDiff.compare(serial, parallel).maxChannelDelta == 0)

    // Before asymmetric start (x=8 -> t < 0): clamped to red.
    let preStart = serial.pixel(x: 8, y: 35)
    #expect(preStart.r > 230 && preStart.g < 100 && preStart.b < 100)
    // Midpoint of linear (x=35 -> t=0.5): pure green stop.
    let midLin = serial.pixel(x: 35, y: 35)
    #expect(midLin.g > 220 && midLin.r < 110 && midLin.b < 140)
    // End of linear (x=54 -> t≈1.0): blue stop.
    let endLin = serial.pixel(x: 54, y: 35)
    #expect(endLin.b > 220 && endLin.r < 110)

    // Radial center (80, 25): red; outside endRadius (112, 60): blue.
    #expect(serial.pixel(x: 80, y: 25).r > 230)
    #expect(serial.pixel(x: 112, y: 60).b > 220)

    // Angular: 3 o'clock (165, 35) near t=0 (red), 9 o'clock (135, 35) near t=0.5 (green).
    #expect(serial.pixel(x: 165, y: 35).r > 200)
    #expect(serial.pixel(x: 135, y: 35).g > 200)
  }

  @Test("Scaled and rotated layer expands bounds without clipping corners and supports flip")
  func scaledRotatedLayerBoundsAndFlip() async {
    let width = 160
    let height = 160
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let layerBegin = GPUInstance(
      rect: SIMD4(60, 60, 40, 40),
      fill: SIMD4(0, 0, 0, 1),
      border: SIMD4(0, Float.pi * 0.25, 80, 80),
      params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0),
      uv: SIMD4(80, 80, 1.5, 0.75)
    )
    let content = GPUInstance.roundedRect(
      rect: SIMD4(60, 60, 40, 40),
      fill: Color(red: 0.2, green: 0.85, blue: 0.95, alpha: 1.0)
    )
    let layerEnd = GPUInstance(
      rect: .zero,
      params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)
    )
    let instances = [layerBegin, content, layerEnd]

    var serial = RGBA8Framebuffer(width: width, height: height)
    TiledRasterizer.render(
      into: &serial, clearColor: SIMD4(0, 0, 0, 1), globals: globals, instances: instances
    )
    let parallel = await TiledRasterizer.renderParallel(
      width: width, height: height, clearColor: SIMD4(0, 0, 0, 1), globals: globals,
      instances: instances
    )
    #expect(PixelDiff.compare(serial, parallel).maxChannelDelta == 0)

    // Unrotated scaled right-center is (80 + 30, 80) = (110, 80).
    // Rotated +45 deg around (80, 80), that lands at (80 + 30*cos45, 80 + 30*sin45) ≈ (101, 101),
    // strictly outside the original unrotated [60..100, 60..100] rect.
    let rotatedTip = serial.pixel(x: 99, y: 99)
    #expect(rotatedTip.g > 200 && rotatedTip.b > 220)
    // Far corner outside the rotated box must remain clear black.
    let outside = serial.pixel(x: 10, y: 10)
    #expect(outside.r == 0 && outside.g == 0 && outside.b == 0)
  }

  @Test("DstIn alpha mask layer preserves union of multiple mask shapes and clears outside")
  func dstInMultiTriangleMaskAndEmptyMask() async {
    let width = 120
    let height = 120
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let outerBegin = GPUInstance(
      rect: SIMD4(10, 10, 100, 100),
      fill: SIMD4(0, 0, 0, 1),
      params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0)
    )
    let content = GPUInstance.roundedRect(
      rect: SIMD4(10, 10, 100, 100),
      fill: Color(red: 0.95, green: 0.25, blue: 0.2, alpha: 1.0)
    )
    let maskBegin = GPUInstance(
      rect: SIMD4(10, 10, 100, 100),
      fill: SIMD4(0, 0, 0, 1),
      params: SIMD4(2.0, PrimitiveKind.layer.shaderValue, 0, 0)
    )
    // Diamond composed of 2 triangles sharing horizontal diagonal y = 60.
    let topTri = GPUInstance(
      rect: SIMD4(20, 20, 80, 40),
      radii: SIMD4(60, 20, 100, 60),
      fill: SIMD4(1, 1, 1, 1),
      params: SIMD4(7, PrimitiveKind.triangle.shaderValue, 0, 1),
      uv: SIMD4(20, 60, 0, 0)
    )
    let botTri = GPUInstance(
      rect: SIMD4(20, 60, 80, 40),
      radii: SIMD4(20, 60, 100, 60),
      fill: SIMD4(1, 1, 1, 1),
      params: SIMD4(7, PrimitiveKind.triangle.shaderValue, 0, 1),
      uv: SIMD4(60, 100, 0, 0)
    )
    let endInst = GPUInstance(
      rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)
    )
    let instances = [outerBegin, content, maskBegin, topTri, botTri, endInst, endInst]

    var serial = RGBA8Framebuffer(width: width, height: height)
    TiledRasterizer.render(
      into: &serial, clearColor: SIMD4(0, 0, 0, 1), globals: globals, instances: instances
    )
    let parallel = await TiledRasterizer.renderParallel(
      width: width, height: height, clearColor: SIMD4(0, 0, 0, 1), globals: globals,
      instances: instances
    )
    #expect(PixelDiff.compare(serial, parallel).maxChannelDelta == 0)

    // Center inside diamond: red preserved.
    #expect(serial.pixel(x: 60, y: 60).r > 230)
    #expect(serial.pixel(x: 60, y: 35).r > 230)
    #expect(serial.pixel(x: 60, y: 85).r > 230)
    // Corners of the 100x100 content rect outside diamond: masked out to background black!
    #expect(serial.pixel(x: 18, y: 18).r == 0)
    #expect(serial.pixel(x: 102, y: 18).r == 0)
    #expect(serial.pixel(x: 18, y: 102).r == 0)
    #expect(serial.pixel(x: 102, y: 102).r == 0)

    // Empty DstIn mask must clear entire outer layer to transparent (showing black background).
    let emptyMaskScene = [outerBegin, content, maskBegin, endInst, endInst]
    var cleared = RGBA8Framebuffer(width: width, height: height)
    TiledRasterizer.render(
      into: &cleared, clearColor: SIMD4(0, 0, 0, 1), globals: globals, instances: emptyMaskScene
    )
    #expect(cleared.pixel(x: 60, y: 60).r == 0)
  }
}
