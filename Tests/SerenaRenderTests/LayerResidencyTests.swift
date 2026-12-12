import SerenaRender
import Testing

@Suite("Layer backing capacity")
struct LayerResidencyTests {
  @Test func reusedLargerBucketConsumesItsFullCapacity() throws {
    var planner = LayerPlanner(cacheBudgetBytes: 64 * 64 * 8)
    let viewport = SIMD2<Float>(128, 128)
    let wide: [GPUInstance] = [
      .layerBegin(rect: SIMD4(0, 0, 128, 64), opacity: 0.7), .layerEnd(),
    ]
    let first = planner.plan(instances: wide.span, viewport: viewport)
    let id = try #require(first.scopes[0].disposition.targetID)
    let narrower: [GPUInstance] = [
      .layerBegin(
        rect: SIMD4(0, 0, 64, 64), cacheKey: LayerCacheKey(nodeID: 1, signature: 1)),
      .layerEnd(),
    ]
    let reused = planner.plan(instances: narrower.span, viewport: viewport)
    let reusedID = try #require(reused.scopes[0].disposition.targetID)
    #expect(reusedID == id)
    let active = try #require(planner.active[0])
    #expect(active.cacheKey == nil)
    #expect(active.bytes == 128 * 64 * 8)
    _ = planner.plan(instances: Span<GPUInstance>(), viewport: viewport)
    #expect(planner.retainedBytes == 0)
    #expect(planner.spareBytes == 128 * 64 * 8)
    #expect(planner.residentIDs == Set<UInt64>([id]))
    planner.trimIdle()
    #expect(planner.residentIDs.isEmpty)
  }

  @Test func transformedTransientExtentAndSpareBudget() throws {
    let viewport = SIMD2<Float>(128, 128)
    for scale in [Float(1), 2] {
      var planner = LayerPlanner(spareBudgetBytes: 64 * 64 * 8)
      let scene: [GPUInstance] = [
        .layerBegin(
          rect: SIMD4(0, 0, 64, 64), blurSigma: scale == 1 ? 3 : 0,
          scale: SIMD2(repeating: scale)), .layerEnd(),
      ]
      _ = planner.plan(instances: scene.span, viewport: viewport)
      let active = try #require(planner.active[0])
      #expect(active.bytes == 128 * 128 * 8)
      _ = planner.plan(instances: Span<GPUInstance>(), viewport: viewport)
      #expect(planner.residentIDs.isEmpty)
    }
  }
}
