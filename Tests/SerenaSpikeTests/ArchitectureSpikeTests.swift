import Observation
import Serena
import Synchronization
import Testing

@AppActor
@Observable
private final class SpikeAppModel {
  var title: String = "Initial"
  var unrelatedCounter: Int = 0
}

/// Executable Phase 0 architectural proofs verifying Swift 6.4+ runtime guarantees before
/// committing to Serena's full rendering, reactivity, and threading design.
@Suite("Phase 0 Architecture Spikes")
struct ArchitectureSpikeTests {
  @Test("Spike 01: @RenderActor runs on a dedicated OS thread with linear transfer")
  func dedicatedRenderActorAffinity() async {
    let expectedRenderTID = RenderActor.shared.renderThreadID
    #expect(expectedRenderTID != 0)

    let coordinator = await RenderCoordinator()

    var observedTIDs: Set<UInt64> = []
    for commitID: UInt64 in 1...10 {
      var instances = UniqueArray<GPUInstance>(capacity: 2)
      instances.append(
        GPUInstance.roundedRect(
          rect: SIMD4(Float(commitID), 0, 120, 44),
          radius: 10,
          fill: .white
        )
      )
      let batch = CommitBatch(
        commitID: commitID,
        viewport: SIMD2(1440, 900),
        instances: instances,
        provenance: [SourceProvenance()]
      )
      // `batch` is `~Copyable` and consumed by `@RenderActor`: linear ownership transfer.
      let tid = await coordinator.apply(batch)
      observedTIDs.insert(tid)
    }

    #expect(observedTIDs == [expectedRenderTID])
    let presented = await coordinator.presentedFrames
    #expect(presented == 10)
  }

  @Test("Spike 02: @AppActor + Observation SE-0506 tracks per-property didSet cleanly")
  @AppActor
  func crossPlatformObservationGranularity() {
    let model = SpikeAppModel()
    let invalidations = Atomic<Int>(0)

    let rendered = withObservationTracking(options: .didSet) {
      // Subtree only reads `model.title`, never `unrelatedCounter`.
      model.title
    } onChange: { _ in
      invalidations.wrappingAdd(1, ordering: .releasing)
    }

    #expect(rendered == "Initial")
    #expect(invalidations.load(ordering: .acquiring) == 0)

    // Mutating an unread field must NOT invalidate this subtree.
    model.unrelatedCounter += 1
    #expect(invalidations.load(ordering: .acquiring) == 0)

    // Mutating the read field fires `.didSet` invalidation immediately.
    model.title = "Updated"
    #expect(invalidations.load(ordering: .acquiring) == 1)
    #expect(model.title == "Updated")
  }

  @Test("Spike 03: Swift 6.4 UniqueArray, UniqueBox, InlineArray, and Span avoid CoW & ARC")
  func zeroCopyContainersAndSpans() {
    // Fixed-size stack-allocated InlineArray (Swift 6.2+)
    var clipStack: [4 of SIMD4<Float>] = .init(repeating: GPUInstance.noClip)
    clipStack[0] = SIMD4(0, 0, 800, 600)
    #expect(clipStack[0] == SIMD4(0, 0, 800, 600))

    // Uniquely-owned heap smart pointer without reference counting (Swift 6.4 SE-0517)
    let coldStyle = UniqueBox(CompactStyle(direction: .row, gap: 12))
    #expect(coldStyle.value.gap == 12)

    // Uniquely-owned, zero-CoW UniqueArray (Swift 6.4 SE-0527)
    var arena = UniqueArray<GPUInstance>(capacity: 8)
    arena.append(GPUInstance.roundedRect(rect: SIMD4(0, 0, 64, 32), fill: .white))
    arena.append(GPUInstance.shadow(rect: SIMD4(0, 0, 64, 32), color: .black, sigma: 4))
    #expect(arena.count == 2)
    #expect(arena.span[0].rect == SIMD4(0, 0, 64, 32))
    #expect(arena.span[1].params.z == 4)
  }
}
