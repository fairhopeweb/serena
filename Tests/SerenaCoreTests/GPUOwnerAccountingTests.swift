import SerenaCore
import Testing

@Suite("Logical GPU gauges")
struct GPUOwnerAccountingTests {
  @Test func overlappingWindowLifetimes() {
    let registry = MemoryRegistry()
    let a = GPUResourceOwner(registry: registry)
    let b = GPUResourceOwner(registry: registry)
    let atlas = GPUMemoryBytes(textures: 1024)
    let vertex = GPUMemoryBytes(buffers: 4096)
    a.allocate(atlas)
    b.allocate(atlas)
    b.allocate(vertex)
    let both = registry.snapshot()
    #expect(both.gpuOwners[a.id] == atlas)
    #expect(both.gpuOwners[b.id] == GPUMemoryBytes(buffers: 4096, textures: 1024))
    #expect(both.logicalGPUBytes == 6144)
    #expect(both.totalAccountedBytes == 0)
    #expect(both.unaccountedBytes() == both.physFootprintBytes)
    a.release(atlas)
    let one = registry.snapshot()
    #expect(one.gpuOwners[a.id] == nil)
    #expect(one.logicalGPUBytes == 5120)
    b.release(vertex)
    b.release(atlas)
    #expect(registry.snapshot().gpuOwners.isEmpty)
    #expect(registry.snapshot().logicalGPUBytes == 0)
  }
}
