import SerenaCore
import SerenaRender
import Testing

@testable import SerenaMetal

@Suite("Metal command ownership", .enabled(if: MetalTestEnv.isMetalAvailableOrRequired))
struct MetalResidencyTests {
  @Test func twoPoolsSharingADeviceHaveIndependentGauges() throws {
    let context = try MetalContext()
    let a = try MetalResourcePool(context: context)
    let b = try MetalResourcePool(context: context)
    #expect(a.owner.id != b.owner.id)
    try submitToRing(a)
    let evicted = a.pruneLayerTargets(keeping: [])
    #expect(evicted == [1])
    let held = a.inventory()
    #expect(held.layers.isEmpty)
    #expect(held.inFlightIDs == [1])
    #expect(held.bytes.textures == 21 + 64 * 64 * 8)
    let gauges = MemoryRegistry.shared.snapshot().gpuOwners
    #expect(gauges[a.owner.id] == held.bytes)
    #expect(gauges[b.owner.id] == GPUMemoryBytes(textures: 21))
    a.waitAllInFlight()
    let completed = a.inventory()
    #expect(completed.inFlightIDs.isEmpty)
    #expect(completed.bytes.textures == 21)
    #expect(MemoryRegistry.shared.snapshot().gpuOwners[a.owner.id] == completed.bytes)
  }

  private func submitToRing(_ pool: MetalResourcePool) throws {
    let instances: [GPUInstance] = [
      .layerBegin(rect: SIMD4(0, 0, 24, 24), opacity: 0.5), .layerEnd(),
    ]
    var planner = LayerPlanner()
    let plan = planner.plan(instances: instances.span, viewport: SIMD2(32, 32))
    let target = try pool.ensureLayerTarget(targetID: 1, width: 24, height: 24).texture
    let slot = try pool.uploadInstancesWithSlot(instances.span).slot
    let command = try MetalCommandBuffer(queue: MetalSubmissionQueue(context: pool.context))
    let pass = try command.beginRenderPass(target: target, loadClear: true)
    pass.end()
    try command.commit()
    pool.markSlotInFlight(slot, commandBuffer: command, layerPlan: plan)
  }
}
