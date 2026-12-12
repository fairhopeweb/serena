import Observation
import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor
@Observable
private final class ReuseGroupItem: Identifiable {
  let id: Int
  let title: String
  var value: Int

  init(id: Int, title: String, value: Int = 0) {
    self.id = id
    self.title = title
    self.value = value
  }
}

@AppActor
@Observable
private final class ReuseToggleModel {
  var showSecondGroup = true
  var appearCount = 0
  var disappearCount = 0
}

private struct ReuseGroupView: View {
  let groupID: Int
  let items: [ReuseGroupItem]
  let toggle: ReuseToggleModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(items) { item in
        HStack(spacing: 6) {
          Text(item.title)
            .fontSize(12)
          Text("\(item.value)")
            .fontSize(12)
            .id("item-val-\(item.id)")
        }
        .id("item-\(item.id)")
      }
    }
    .onAppear { toggle.appearCount += 1 }
    .onDisappear { toggle.disappearCount += 1 }
    .id("group-\(groupID)")
  }
}

private struct ReuseHierarchyRoot: View {
  let groups: [[ReuseGroupItem]]
  let toggle: ReuseToggleModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: "g0") {
        ReuseGroupView(groupID: 0, items: groups[0], toggle: toggle)
      }
      if toggle.showSecondGroup {
        ObservedSubtree(id: "g1") {
          ReuseGroupView(groupID: 1, items: groups[1], toggle: toggle)
        }
      }
    }
    .frame(width: 400, height: 300)
    .id("reuse-root")
  }
}

private struct ScopedFallbackRoot: View {
  let g0Items: [ReuseGroupItem]
  let toggle: ReuseToggleModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ObservedSubtree(id: "g0") {
        ReuseGroupView(groupID: 0, items: g0Items, toggle: toggle)
      }
      ObservedSubtree(id: "g1") {
        VStack(alignment: .leading, spacing: 4) {
          Color.blue
            .frame(width: toggle.showSecondGroup ? 120 : 40, height: 24)
            .animation(.snappy, value: toggle.showSecondGroup)
            .id("anim-box")
          if toggle.showSecondGroup {
            Text("Badge")
              .onAppear { toggle.appearCount += 1 }
              .onDisappear { toggle.disappearCount += 1 }
              .id("badge")
          }
        }
      }
    }
  }
}

@Suite("SerenaUI ObservedSubtree O(1) Reuse Regressions")
struct ObservedSubtreeReuseRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(
    "Clean ObservedSubtree reuses tables, lazy semanticTree, keys, rects, and unmount lifecycle"
  )
  @AppActor
  func observedSubtreeReuseAndLifecycleParity() async throws {
    let g0Items = (0..<5).map { ReuseGroupItem(id: $0, title: "Alpha \($0)") }
    let g1Items = (5..<10).map { ReuseGroupItem(id: $0, title: "Beta \($0)") }
    let toggle = ReuseToggleModel()

    let host = await SerenaAppHost.start(
      root: ReuseHierarchyRoot(groups: [g0Items, g1Items], toggle: toggle),
      width: 400,
      height: 300
    )

    _ = await host.commit(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "g0") == 1)
    #expect(host.evaluationCount(forSubtree: "g1") == 1)
    #expect(toggle.appearCount == 2)
    #expect(toggle.disappearCount == 0)
    #expect(host.nodeID(forKey: "item-0") != nil)
    #expect(host.nodeID(forKey: "item-9") != nil)

    // Mutate item 0 in group 0 -> only g0 re-evaluates; g1 hits ObservedSubtree cache.
    g0Items[0].value = 42
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "g0") == 2)
    #expect(host.evaluationCount(forSubtree: "g1") == 1)
    #expect(host.nodeID(forKey: "item-9") != nil)
    #expect(host.layoutRect(forKey: "group-1") != nil)

    // Lazy semanticTree materializes on demand with fresh text for g0 and preserved nodes for g1!
    let tree = host.semanticTree
    #expect(tree.node(forKey: "item-val-0")?.label == "42")
    #expect(tree.node(forKey: "item-val-9")?.label == "0")

    // Unmount g1 -> onDisappear fires once and stale keys & subtree tokens prune cleanly.
    toggle.showSecondGroup = false
    _ = await host.commit(at: 0.032)
    #expect(toggle.disappearCount == 1)
    #expect(host.nodeID(forKey: "group-1") == nil)
    #expect(host.nodeID(forKey: "item-9") == nil)
    #expect(host.semanticTree.node(forKey: "group-1") == nil)

    // GPU-only commitAndRender(readback: false) works cleanly through SerenaAppHost.
    let stats = try await host.commitAndRender(at: 0.048, readback: false)
    #expect(stats.instanceCount > 0)
    let png = try await host.capturePNG()
    #expect(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
  }

  @Test("withAnimation stamps motion onto clean ObservedSubtree without corrupting cached copy")
  @AppActor
  func withAnimationInvalidatesTokenCleanly() async {
    let g0Items = [ReuseGroupItem(id: 0, title: "Animated")]
    let g1Items = [ReuseGroupItem(id: 1, title: "Static")]
    let toggle = ReuseToggleModel()

    let host = await SerenaAppHost.start(
      root: ReuseHierarchyRoot(groups: [g0Items, g1Items], toggle: toggle),
      width: 300,
      height: 200
    )
    _ = await host.commit(at: 0.0)

    withAnimation(.snappy) {
      g0Items[0].value = 1
    }
    let animatedDesc = host.lowerDescriptor()
    #expect(animatedDesc.cacheToken == 0)
    #expect(animatedDesc.motion != nil)

    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "item-val-0")?.label == "1")

    // Subsequent non-animated commit preserves g1 reuse cleanly.
    g0Items[0].value = 2
    _ = await host.commit(at: 0.032)
    #expect(host.evaluationCount(forSubtree: "g1") == 1)
    #expect(host.semanticTree.node(forKey: "item-val-0")?.label == "2")
  }

  @Test("Rejected incremental commit in SerenaAppHost never replays lifecycle or drops animation")
  @AppActor
  func rejectedIncrementalCommitDoesNotDoubleFireSideEffects() async throws {
    let g0Items = [ReuseGroupItem(id: 0, title: "Alpha")]
    let toggle = ReuseToggleModel()

    let host = await SerenaAppHost.start(
      root: ScopedFallbackRoot(g0Items: g0Items, toggle: toggle),
      width: 300,
      height: 200
    )
    _ = await host.commit(at: 0.0)
    // Re-evaluate root while g1 hits cache so only g1's ObservedSubtree tracks toggle.
    g0Items[0].value = 1
    _ = await host.commit(at: 0.004)
    #expect(toggle.appearCount == 2)
    #expect(toggle.disappearCount == 0)
    let commitCountBefore = host.session.commitCount
    let g0EvalsBefore = host.evaluationCount(forSubtree: "g0")

    // Advance RenderPipeline commit ID while keeping anim-box mounted in MotionScene.
    let boxID = try #require(host.nodeID(forKey: "anim-box"))
    let boxRect = try #require(host.layoutRect(forKey: "anim-box"))
    let external = SceneCommit(
      commitID: 777, timestamp: 0.008, viewport: SIMD2(300, 200), scale: 1.0,
      clearColor: .black, animateInsertions: false,
      targets: [SceneTargetNode(id: boxID.motionID, rect: boxRect, fill: .blue)],
      nodes: [], atlasGlyphPages: [], atlasRevision: 0, atlasImagePages: nil,
      outlineStore: nil, hitEntries: []
    )
    _ = await host.session.pipeline.apply(external)

    // Mutate only toggle: g0 stays clean so delta commit is attempted and rejected, g1 animates
    // anim-box width via implicit .animation, and badge unmounts strictly once.
    toggle.showSecondGroup = false
    _ = await host.commit(at: 0.016)

    // Verify fallback executed (commitCount += 2), lifecycle fired once, and animation survived.
    #expect(host.session.commitCount == commitCountBefore + 2)
    #expect(host.evaluationCount(forSubtree: "g0") == g0EvalsBefore)
    #expect(toggle.appearCount == 2)
    #expect(toggle.disappearCount == 1)
    #expect(host.semanticTree.node(forKey: "badge") == nil)

    let stats = try await host.renderFrame(at: 0.032, readback: false)
    #expect(stats.instanceCount > 0)
    #expect(stats.activeAnimations > 0)
  }
}
