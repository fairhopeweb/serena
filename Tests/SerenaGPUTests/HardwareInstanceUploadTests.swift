import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("Differential GPU instance upload parity")
struct HardwareInstanceUploadTests {
  @Test("WebGPU queue writes", .enabled(if: HardwareTestEnv.isWebGPUAvailableOrRequired))
  func webGPU() throws {
    try verify(.wgpu)
    let gpu = try makeBackend(.wgpu)
    guard case .webGPU(let renderer) = gpu.hardwareRenderer else {
      Issue.record("Expected a WebGPU renderer")
      return
    }
    let pool = renderer.resources
    let scene = [GPUInstance](repeating: .init(rect: .zero), count: 128)
    pool.composites.append(.layerBegin())
    _ = try pool.uploadInstances(scene.span, composites: pool.composites)
    #expect(pool.instanceUpload.instances.count == 129)
    renderer.trimGPUResources(keeping: [], hidden: true)
    #expect(pool.instanceUpload.instances.capacity == 0)
    #expect(pool.composites.capacity == 0)
  }

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test("Metal shared buffer writes", .enabled(if: HardwareTestEnv.isHardwareAvailableOrRequired))
    func metal() throws {
      try verify(.metal)
    }
  #endif

  private func verify(_ preference: GPUBackendPreference) throws {
    var scene = (0..<1024).map { index in
      GPUInstance.roundedRect(
        rect: SIMD4(Float(index % 32 * 4), Float(index / 32 * 4), 4, 4), fill: .white)
    }
    let stride = MemoryLayout<GPUInstance>.stride
    let gpu = try makeBackend(preference)
    var globals = GlobalsUniform(viewport: SIMD2(128, 128))
    try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
    #expect(gpu.lastSubmitTimings.instanceBytesUploaded == scene.count * stride)
    scene[451].fill = SIMD4(1, 0, 0, 1)
    try compare(gpu, globals, scene, expected: stride)
    try gpu.submit(globals: globals, instances: scene.span)
    #expect(gpu.lastSubmitTimings.wasSkipped)
    #expect(gpu.lastSubmitTimings.instanceBytesUploaded == 0)
    globals.splitTime.x = 1
    try gpu.submitWithoutReadback(globals: globals, instances: scene.span)
    #expect(!gpu.lastSubmitTimings.wasSkipped)
    #expect(gpu.lastSubmitTimings.instanceBytesUploaded == 0)
    #expect(gpu.lastFramePlan.stagedBytes == MemoryLayout<GlobalsUniform>.stride)

    scene.swapAt(451, 700)
    try compare(gpu, globals, scene, expected: scene.count * stride)
    globals.viewport.x = 132
    try compare(gpu, globals, scene, expected: scene.count * stride)
    for i in scene.indices { scene[i].rect.x += 2 }
    try compare(gpu, globals, scene, expected: scene.count * stride)
    scene.removeLast(800)
    try compare(gpu, globals, scene, expected: scene.count * stride)
    let recreated = try makeBackend(preference)
    try compare(recreated, globals, scene, expected: scene.count * stride)

    scene.insert(.layerBegin(rect: SIMD4(0, 0, 132, 32), opacity: 0.75), at: 0)
    scene.append(.layerEnd())
    try compare(gpu, globals, scene, expected: (scene.count + 1) * stride, composites: 1)
    scene[10].fill = SIMD4(0, 1, 0, 1)
    try compare(gpu, globals, scene, expected: stride, composites: 1)
  }

  private func makeBackend(_ preference: GPUBackendPreference) throws -> SerenaGPUBackend {
    try SerenaGPUBackend(
      width: 128, height: 128, executionMode: .hardwareOnly, backendPreference: preference)
  }

  private func compare(
    _ gpu: SerenaGPUBackend, _ globals: GlobalsUniform, _ scene: [GPUInstance], expected: Int,
    composites: Int = 0
  ) throws {
    var reference = SerenaRefBackend(
      width: Int(globals.viewport.x), height: Int(globals.viewport.y), clearColor: .zero)
    let diff = try gpu.submitAndVerifyParity(
      against: &reference, globals: globals, instances: scene.span, channelTolerance: 1)
    #expect(diff.mismatchedPixels == 0)
    #expect(gpu.lastSubmitTimings.instanceBytesUploaded == expected)
    #expect(gpu.lastFramePlan.stagedBytes == MemoryLayout<GlobalsUniform>.stride + expected)
    let incremental = gpu.framebuffer
    gpu.invalidateDamage()
    try gpu.submit(globals: globals, instances: scene.span)
    let full = (scene.count + composites) * MemoryLayout<GPUInstance>.stride
    #expect(gpu.lastSubmitTimings.instanceBytesUploaded == full)
    #expect(PixelDiff.compare(incremental, gpu.framebuffer).maxChannelDelta == 0)
  }
}
