import SerenaRender
import Testing

@testable import SerenaMetal

@Suite("Fenced Metal instance updates", .enabled(if: MetalTestEnv.isMetalAvailableOrRequired))
struct MetalInstanceUploadTests {
  @Test("A failed drain invalidates every physical slot")
  func failedDrain() throws {
    let renderer = try MetalRenderer()
    let pool = renderer.resources
    let scene = [GPUInstance](repeating: .init(rect: .zero), count: 64)
    for _ in 0..<3 {
      let slot = try pool.uploadInstancesWithSlot(scene.span).slot
      let command = try MetalCommandBuffer(queue: renderer.submissions)
      try command.commitAndWait()
      pool.markSlotInFlight(slot, commandBuffer: command)
    }
    pool.waitAllInFlight { command in
      try command.waitUntilCompleted()
      throw SerenaGPUError.deviceError("Simulated completion failure")
    }
    for _ in 0..<3 {
      _ = try pool.uploadInstancesWithSlot(scene.span)
      #expect(pool.instanceBytesUploaded == scene.count * MemoryLayout<GPUInstance>.stride)
    }
    pool.composites.append(.layerBegin())
    renderer.trimGPUResources(keeping: [], hidden: true)
    #expect(pool.composites.capacity == 0)
    #expect(pool.uploads.allSatisfy { $0.instances.capacity == 0 })
  }

  @Test("Each physical buffer compares against its own last contents across ring wraps")
  func rotatingBaselines() throws {
    let renderer = try MetalRenderer()
    let pool = renderer.resources
    let stride = MemoryLayout<GPUInstance>.stride
    var scene = [GPUInstance](repeating: .init(rect: .zero), count: 64)
    for frame in 0..<12 {
      if frame == 9 { pool.invalidateInstanceUploads() }
      if frame < 6 { scene[frame].fill.w = 1 }
      let (buffer, slot, _) = try pool.uploadInstancesWithSlot(scene.span)
      #expect(slot == frame % 3)
      let changed = [64, 64, 64, 3, 3, 3, 2, 1, 0, 64, 64, 64][frame]
      #expect(pool.instanceBytesUploaded == stride * changed)
      let expected = scene.withUnsafeBytes { unsafe Array($0) }
      #expect(buffer.readBytes(count: expected.count) == expected)
      let command = try MetalCommandBuffer(queue: renderer.submissions)
      try command.commitAndWait()
      pool.markSlotInFlight(slot, commandBuffer: command)
    }
    pool.waitAllInFlight()
    scene += [GPUInstance](repeating: .init(rect: .zero), count: 512)
    let grown = try pool.uploadInstancesWithSlot(scene.span)
    #expect(pool.instanceBytesUploaded == scene.count * stride)
    let expected = scene.withUnsafeBytes { unsafe Array($0) }
    #expect(grown.buffer.readBytes(count: expected.count) == expected)
  }
}
