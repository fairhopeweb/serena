import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Canvas translucent fill output")
struct CanvasFillRenderingTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("CPU and GPU blend each region once, including shared diagonals and hole boundaries")
  @AppActor
  func translucentFills() async throws {
    let fixtures = CanvasFillFixture.fixtures
    let width = 64 * fixtures.count
    let height = 128
    let scene = Canvas { context, _ in
      let paint = Color.srgb(red: 0, green: 0, blue: 0, alpha: 0.5)
      for (index, fixture) in fixtures.enumerated() {
        for row in 0...1 {
          let origin = SIMD2(Float(index * 64 + 2), Float(row * 64 + 2))
          context.fill(
            fixture.path(origin: origin, scale: 4), with: .color(paint),
            style: FillStyle(eoFill: row == 1)
          )
        }
      }
    }
    .frame(width: Float(width), height: Float(height))
    .id("translucent-fills")
    .accessibilityLabel("Translucent path fills")

    let cpu = await SerenaAppHost.start(
      root: scene, width: width, height: height, preferNativeWebGPU: false, transparent: true
    )
    let gpu = await SerenaAppHost.start(
      root: scene, width: width, height: height, preferNativeWebGPU: true, transparent: true
    )
    _ = try await cpu.commitAndRender(at: 0)
    _ = try await gpu.commitAndRender(at: 0)
    let cpuAdapter = await cpu.pipeline.adapterInfo
    let gpuAdapter = await gpu.pipeline.adapterInfo
    #expect(cpuAdapter.backendKind == .softwareReference)
    if GPUTestEnvironment.requiresGPU {
      #expect(gpuAdapter.backendKind != .softwareReference, "GPU required, got \(gpuAdapter.name)")
    }
    let reference = await cpu.pipeline.framebuffer()
    let rendered = await gpu.pipeline.framebuffer()
    let diff = PixelDiff.compare(reference, rendered, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1)
    for (index, fixture) in fixtures.enumerated() {
      for row in 0...1 {
        check(reference, fixture: fixture, column: index, row: row)
        check(rendered, fixture: fixture, column: index, row: row)
      }
    }
  }

  @Test("A thin fan keeps its diagonal orientation on CPU and GPU", arguments: [false, true])
  @AppActor
  func thinTriangle(preferGPU: Bool) async throws {
    // The last two vertices differ by one Float ULP. Recomputing the diagonal's
    // orientation from the origin loses their difference after multiplying by 600.
    let left = Float(1_800).nextUp
    let path = Path { path in
      path.addLines([SIMD2(0, 0), SIMD2(1_200, 0), SIMD2(left.nextUp, 600), SIMD2(left, 600)])
      path.closeSubpath()
    }
    let scene = Canvas { context, _ in context.fill(path, with: .color(.white)) }
      .frame(width: 1_600, height: 20)
      .id("thin-fan")
      .accessibilityLabel("Thin triangle")
    let host = await SerenaAppHost.start(
      root: scene, width: 1_600, height: 20, preferNativeWebGPU: preferGPU, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    let frame = await host.pipeline.framebuffer()
    #expect(frame.pixel(x: 600, y: 10) == .white)
    #expect(frame.pixel(x: 1_500, y: 10) == .clear)
  }

  @Test("Both halves of thin fractional rectangles share exterior AA", arguments: [false, true])
  @AppActor
  func fractionalRects(preferGPU: Bool) async throws {
    let scene = Canvas { context, _ in
      let paint = Color.srgb(red: 0, green: 0, blue: 0, alpha: 0.5)
      for index in 0...1 {
        let coordinate = 0.25 + Float(index * 4)
        let style = FillStyle(antialiased: index == 0)
        let horizontal = LayoutRect(x: 0, y: coordinate, width: 100, height: 1)
        let vertical = LayoutRect(x: coordinate, y: 8, width: 1, height: 100)
        context.fill(Path(horizontal), with: .color(paint), style: style)
        context.fill(Path(vertical), with: .color(paint), style: style)
      }
    }
    .frame(width: 100, height: 108)
    .id("fractional-rects")
    .accessibilityLabel("Fractional rectangles")
    let host = await SerenaAppHost.start(
      root: scene, width: 100, height: 108, preferNativeWebGPU: preferGPU, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    let frame = await host.pipeline.framebuffer()
    for x in [10, 60, 90] {
      for (y, alpha) in [(0, 96), (1, 32), (4, 128), (5, 0)] {
        #expect(abs(Int(frame.pixel(x: x, y: y).a) - alpha) <= 1)
        #expect(abs(Int(frame.pixel(x: y, y: x + 8).a) - alpha) <= 1)
      }
    }
  }

  @Test("Partial bases, sloped sides and subpixel intervals", arguments: [false, true])
  @AppActor
  func exteriorIntervals(preferGPU: Bool) async throws {
    let scene = Canvas { context, _ in
      let paint = GraphicsContext.Shading.color(.white)
      let ledge = Path { path in
        path.addLines([
          SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 0.75), SIMD2(10, 0.75),
          SIMD2(10, 10), SIMD2(0, 10),
        ])
      }
      context.fill(ledge, with: paint)
      let tilted = Path { path in
        path.addLines([
          SIMD2(0.25, 12), SIMD2(1.25, 12), SIMD2(2.25, 112), SIMD2(1.25, 112),
        ])
      }
      context.fill(tilted, with: paint)
      let strip = Path(LayoutRect(x: 10, y: 12.4375, width: 90, height: 0.125))
      context.fill(strip, with: paint)
    }
    .frame(width: 100, height: 112)
    .id("fractional-strips")
    .accessibilityLabel("Fractional strips")
    let host = await SerenaAppHost.start(
      root: scene, width: 100, height: 112, preferNativeWebGPU: preferGPU, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    let frame = await host.pipeline.framebuffer()
    #expect(frame.pixel(x: 5, y: 0).a == 255)
    for x in [20, 50, 80] {
      #expect(abs(Int(frame.pixel(x: x, y: 0).a) - 191) <= 1)
      #expect(abs(Int(frame.pixel(x: x, y: 12).a) - 32) <= 1)
    }
    for y in 10...14 {
      let expected = (0.75 - (Float(y) + 0.5) / 100) * 255
      #expect(abs(Float(frame.pixel(x: 0, y: y + 12).a) - expected) <= 1)
    }
  }

  @Test("Partial AA changes at the projected x of a skewed ledge", arguments: [false, true])
  @AppActor
  func skewedLedge(preferGPU: Bool) async throws {
    let scene = Canvas { context, _ in
      let path = Path { path in
        path.addLines([
          SIMD2(100, 0), SIMD2(200, 0), SIMD2(100, 4.75), SIMD2(60, 4.75),
          SIMD2(60, 20), SIMD2(0, 20), SIMD2(0, 4.75),
        ])
      }
      context.fill(path, with: .color(.white))
    }
    .frame(width: 200, height: 20)
    .id("skewed-ledge")
    .accessibilityLabel("Skewed ledge")
    let host = await SerenaAppHost.start(
      root: scene, width: 200, height: 20, preferNativeWebGPU: preferGPU, transparent: true
    )
    _ = try await host.commitAndRender(at: 0)
    let frame = await host.pipeline.framebuffer()
    #expect(frame.pixel(x: 59, y: 4).a == 255)
    for x in 60...80 { #expect(abs(Int(frame.pixel(x: x, y: 4).a) - 191) <= 1) }
  }

  private func check(
    _ frame: RGBA8Framebuffer, fixture: CanvasFillFixture, column: Int, row: Int
  ) {
    for y in 0..<64 {
      for x in 0..<64 {
        let p = SIMD2(Float(x) - 1.5, Float(y) - 1.5) / 4
        // The two oblique exterior edges pass through pixel centers and receive half
        // coverage. All other samples, including internal diagonals, are fully on or off.
        let left = fixture.contains(p - SIMD2(0.01, 0), eo: row == 1)
        let right = fixture.contains(p + SIMD2(0.01, 0), eo: row == 1)
        let alpha = (left ? 64 : 0) + (right ? 64 : 0)
        let pixel = frame.pixel(x: column * 64 + x, y: row * 64 + y)
        if abs(Int(pixel.a) - alpha) > 1 || pixel.r != 0 || pixel.g != 0 || pixel.b != 0 {
          Issue.record("\(fixture), row \(row), point \(p): got \(pixel), expected alpha \(alpha)")
          return
        }
      }
    }
  }
}
