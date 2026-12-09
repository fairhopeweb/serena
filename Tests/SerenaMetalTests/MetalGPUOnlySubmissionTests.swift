import SerenaCore
import SerenaGPU
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite("SerenaMetal GPU-Only Offscreen Submission")
struct MetalGPUOnlySubmissionTests {
  @Test(
    "renderOffscreenGPUOnly runs GPU command buffer with zero readbackMs and lazy readback parity"
  )
  func renderOffscreenGPUOnlyMatchesReadback() throws {
    guard MetalTestEnv.isMetalAvailableOrRequired else { return }

    let width = 160
    let height = 96
    let clear = Color.srgb(red: 0.08, green: 0.10, blue: 0.16).simd
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(12, 12, 64, 48),
        radius: 10,
        fill: Color.srgb(red: 0.85, green: 0.30, blue: 0.25),
        border: Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.6),
        borderWidth: 2
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(88, 24, 56, 52),
        radius: 8,
        fill: Color.srgb(red: 0.22, green: 0.72, blue: 0.48)
      ),
    ]

    let renderer = try MetalRenderer()
    let eagerFB = try renderer.renderOffscreen(
      width: width,
      height: height,
      clearColor: clear,
      globals: globals,
      instances: instances.span
    )
    #expect(renderer.lastSubmitTimings.commandBufferCount == 1)
    #expect(renderer.lastSubmitTimings.drawCallCount >= 1)

    try renderer.renderOffscreenGPUOnly(
      width: width,
      height: height,
      clearColor: clear,
      globals: globals,
      instances: instances.span
    )
    #expect(renderer.lastSubmitTimings.readbackMs == 0.0)
    #expect(renderer.lastSubmitTimings.commandBufferCount == 1)
    #expect(renderer.lastSubmitTimings.drawCallCount >= 1)
    #expect(renderer.lastSubmitTimings.instanceCount == instances.count)

    let lazyFB = try renderer.readbackLastOffscreenTarget()
    #expect(lazyFB != nil)
    if let lazyFB {
      let diff = PixelDiff.compare(eagerFB, lazyFB, channelTolerance: 1)
      #expect(diff.mismatchedPixels == 0)
    }

    // Zero-area viewport clears retained offscreen target safely.
    try renderer.renderOffscreenGPUOnly(
      width: 0,
      height: height,
      clearColor: clear,
      globals: GlobalsUniform(viewport: SIMD2(0, Float(height))),
      instances: instances.span
    )
    #expect(try renderer.readbackLastOffscreenTarget() == nil)
  }

  @Test("SerenaGPUBackend.submitWithoutReadback skips per-frame readback and reads back lazily")
  func gpuBackendSubmitWithoutReadbackAndLazyFramebuffer() throws {
    guard MetalTestEnv.isMetalAvailableOrRequired else { return }

    let width = 128
    let height = 80
    let clear = Color.srgb(red: 0.05, green: 0.07, blue: 0.12).simd
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances: [GPUInstance] = [
      GPUInstance.roundedRect(
        rect: SIMD4(20, 16, 88, 44),
        radius: 6,
        fill: Color.srgb(red: 0.30, green: 0.56, blue: 0.96)
      )
    ]

    var eagerBackend = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clear,
      executionMode: .hardwareOnly,
      backendPreference: .metal
    )
    try eagerBackend.submit(globals: globals, instances: instances.span)
    let expectedFB = eagerBackend.framebuffer

    var gpuOnlyBackend = try SerenaGPUBackend(
      width: width,
      height: height,
      clearColor: clear,
      executionMode: .hardwareOnly,
      backendPreference: .metal
    )
    try gpuOnlyBackend.submitWithoutReadback(globals: globals, instances: instances.span)
    #expect(gpuOnlyBackend.lastSubmitTimings.readbackMs == 0.0)
    #expect(gpuOnlyBackend.lastSubmitTimings.commandBufferCount == 1)

    let lazyFB = gpuOnlyBackend.framebuffer
    #expect(lazyFB.width == width && lazyFB.height == height)
    let diff = PixelDiff.compare(expectedFB, lazyFB, channelTolerance: 1)
    #expect(diff.mismatchedPixels == 0)

    // Zero-area submission reports updated dimensions cleanly.
    let zeroGlobals = GlobalsUniform(viewport: SIMD2(0, Float(height)))
    try gpuOnlyBackend.submitWithoutReadback(globals: zeroGlobals, instances: instances.span)
    #expect(gpuOnlyBackend.framebuffer.width == 0 && gpuOnlyBackend.framebuffer.height == height)
  }
}
