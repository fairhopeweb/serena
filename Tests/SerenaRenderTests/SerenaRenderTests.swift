import SerenaCore
import SerenaRender
import Testing

@Suite("SerenaRender ABI")
struct SerenaRenderTests {
  @Test("GPUInstance matches exact 128-byte WGSL vertex-instance layout")
  func gpuInstanceABILayout() {
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<GPUInstance>.stride == 128)
    #expect(MemoryLayout<GPUInstance>.alignment == 16)

    #expect(MemoryLayout<GPUInstance>.offset(of: \.rect) == 0)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.radii) == 16)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.fill) == 32)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.border) == 48)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.params) == 64)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.uv) == 80)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.clip) == 96)
    #expect(MemoryLayout<GPUInstance>.offset(of: \.fade) == 112)
  }

  @Test("GlobalsUniform matches exact 32-byte WGSL uniform layout")
  func globalsUniformABILayout() {
    #expect(MemoryLayout<GlobalsUniform>.size == 32)
    #expect(MemoryLayout<GlobalsUniform>.stride == 32)
    #expect(MemoryLayout<GlobalsUniform>.offset(of: \.viewport) == 0)
    #expect(MemoryLayout<GlobalsUniform>.offset(of: \.splitTime) == 8)
    #expect(MemoryLayout<GlobalsUniform>.offset(of: \.flags) == 16)
  }

  @Test("Span-based RenderBackend receives zero-copy contiguous instance view")
  func spanBackendSubmission() {
    struct CountingBackend: RenderBackend, ~Copyable {
      var submittedCount = 0
      var lastKind: Float = -1

      mutating func submit(
        globals: GlobalsUniform,
        instances: Span<GPUInstance>
      ) throws(Never) {
        submittedCount += instances.count
        if instances.count > 0 {
          lastKind = instances[0].params.y
        }
      }
    }

    let instances = [
      GPUInstance.roundedRect(rect: SIMD4(0, 0, 100, 40), radius: 8, fill: .white),
      GPUInstance.shadow(rect: SIMD4(0, 0, 100, 40), radius: 8, color: .black, sigma: 6),
    ]
    var backend = CountingBackend()
    backend.submit(
      globals: GlobalsUniform(viewport: SIMD2(1280, 720)),
      instances: instances.span
    )
    #expect(backend.submittedCount == 2)
    #expect(backend.lastKind == PrimitiveKind.rect.shaderValue)
  }
}
