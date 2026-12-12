import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Observable
private final class Phase32ReviewCounterModel {
  var tick: Int = 0
}

@Observable
private final class Phase32ReviewWidthModel {
  var outerWidth: Float = 160
}

@Observable
private final class Phase32RelFrameModel {
  var align: Alignment = .leading
}

private struct Phase32SameSizeVTFView: View {
  @AppActor
  var body: some View {
    ObservedSubtree(id: "vtf-flip-cached") {
      ViewThatFits(in: .horizontal) {
        Box().frame(width: 140, height: 30)
          .background(.srgb(red: 0.9, green: 0.1, blue: 0.1))
          .id("vtf-flip-red")
        Box().frame(width: 60, height: 30)
          .background(.srgb(red: 0.1, green: 0.2, blue: 0.95))
          .id("vtf-flip-blue")
      }
      .id("vtf-flip-box")
    }
  }
}

private struct Phase32CachedVTFView: View {
  let onWideAppear: @AppActor () -> Void
  let onCompactAppear: @AppActor () -> Void

  @AppActor
  var body: some View {
    ObservedSubtree(id: "vtf-cached") {
      ViewThatFits(in: .horizontal) {
        Box().frame(width: 120, height: 30)
          .background(.srgb(red: 0.9, green: 0.1, blue: 0.1))
          .focusable(true)
          .onAppear(onWideAppear)
          .id("vtf-red")
        Box().frame(width: 60, height: 30)
          .background(.srgb(red: 0.1, green: 0.2, blue: 0.95))
          .focusable(true)
          .onAppear(onCompactAppear)
          .id("vtf-blue")
      }
      .frame(height: .points(30), minWidth: .points(120))
      .id("vtf-box")
    }
  }
}

@Suite("Phase 32 — Reviewer Regression Tests (Caching, Masks, SafeArea, Margins, RelativeFrame)")
struct Phase32ReviewRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 1a: cached ObservedSubtree preserves hidden ViewThatFits candidate across commits")
  @AppActor
  func cachedObservedSubtreePreservesHiddenCustomChildren() async throws {
    let counter = Phase32ReviewCounterModel()
    var wideAppears = 0
    var compactAppears = 0

    let root = VStack(alignment: .leading, spacing: 4) {
      ObservedSubtree(id: "outer-tick") {
        Text("Tick \(counter.tick)").id("tick-text")
      }
      HStack {
        Phase32CachedVTFView(
          onWideAppear: { wideAppears += 1 },
          onCompactAppear: { compactAppears += 1 }
        )
      }
      .frame(width: 160, height: 40)
    }

    let host = await SerenaAppHost.start(root: root, width: 300, height: 120)
    _ = try await host.commitAndRender(at: 0.0)
    let blueID = try #require(host.nodeID(forKey: "vtf-blue"))
    #expect(host.session.isCustomChildHidden(blueID) == true)
    #expect(wideAppears == 1 && compactAppears == 0)

    // Mutate unrelated @Observable outside cached subtree -> cache hits on vtf-cached.
    counter.tick = 1
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.evaluationCount(forSubtree: "vtf-cached") == 1)
    #expect(host.session.isCustomChildHidden(blueID) == true)
    #expect(compactAppears == 0)
    #expect(host.semanticTree.node(for: SemanticNodeID(blueID.rawValue)) == nil)
    #expect(host.semanticTree.node(forKey: "vtf-blue") == nil)
  }

  @Test("Blocker 1b: cached ViewThatFits flips candidate under sibling resize without re-lowering")
  @AppActor
  func cachedViewThatFitsFlipsCandidateWithoutReLowering() async throws {
    let model = Phase32ReviewWidthModel()
    model.outerWidth = 20
    let root = VStack(alignment: .leading, spacing: 0) {
      ObservedSubtree(id: "vtf-width-host") {
        HStack(spacing: 0) {
          Phase32SameSizeVTFView()
          Box().frame(width: model.outerWidth, height: 30)
        }
        .frame(width: 200, height: 40)
      }
    }
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root, width: 200, height: 80, preferNativeWebGPU: false
    )
    _ = try await host.commitAndRender(at: 0.0)
    let evalsBefore = host.evaluationCount(forSubtree: "vtf-flip-cached")
    let redID = try #require(host.nodeID(forKey: "vtf-flip-red"))
    let blueID = try #require(host.nodeID(forKey: "vtf-flip-blue"))
    #expect(host.layoutRect(forKey: "vtf-flip-red") != nil)
    #expect(host.layoutRect(forKey: "vtf-flip-blue") == nil)

    // Grow right sibling 20 -> 100: ViewThatFits flips Red(140) -> Blue(60) while
    // vtf-flip-cached does NOT re-lower (evaluationCount unchanged).
    model.outerWidth = 100
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.evaluationCount(forSubtree: "vtf-flip-cached") == evalsBefore)
    #expect(host.layoutRect(forKey: "vtf-flip-red") == nil)
    let blueRect = try #require(host.layoutRect(forKey: "vtf-flip-blue"))
    #expect(abs(blueRect.width - 60) < 0.5)

    let pick = await host.pipeline.pick(
      at: SIMD2(blueRect.x + 20, blueRect.y + 15)
    )
    #expect(pick.hits.contains { $0.nodeID == blueID })
    #expect(!pick.hits.contains { $0.nodeID == redID })
    let fb = await host.pipeline.framebuffer()
    let px = fb.pixel(x: Int(blueRect.x + 20), y: Int(blueRect.y + 15))
    #expect(Int(px.b) > 180 && Int(px.r) < 80)
  }

  @Test(
    "Blocker 2: containerRelativeFrame sanitizes bad count/span/spacing & invalidates alignment")
  @AppActor
  func containerRelativeFrameSanitizationAndAlignmentUpdate() async throws {
    let model = Phase32RelFrameModel()
    let root = VStack(alignment: .leading, spacing: 8) {
      Box().frame(height: 20)
        .containerRelativeFrame(.horizontal, count: 0, span: -2, spacing: .nan)
        .id("crf-sanitized")
      ObservedSubtree(id: "crf-align-sub") {
        Box().frame(width: 40, height: 20)
          .id("crf-aligned")
          .containerRelativeFrame(
            .horizontal, count: 1, span: 1, spacing: 0, alignment: model.align)
      }
    }
    .frame(width: 200, height: 80)

    let host = await SerenaAppHost.start(root: root, width: 200, height: 80)
    _ = await host.commit(at: 0.0)
    let sanitized = try #require(host.layoutRect(forKey: "crf-sanitized"))
    #expect(abs(sanitized.width - 200) < 0.5)

    let alignedLead = try #require(host.layoutRect(forKey: "crf-aligned"))
    #expect(abs(alignedLead.x) < 0.5)

    model.align = .trailing
    _ = await host.commit(at: 0.02)
    let alignedTrail = try #require(host.layoutRect(forKey: "crf-aligned"))
    #expect(abs(alignedTrail.x - 160) < 0.5)
  }

  @Test("Blocker 3: ViewThatFits with .mask ignores absolute mask wrapper in match & fallback")
  @AppActor
  func viewThatFitsWithMaskIgnoresAbsoluteMaskWrapper() async throws {
    for width in [Float(240), Float(40)] {
      let root = VStack(alignment: .leading) {
        ViewThatFits(in: .horizontal) {
          Box().background(.blue).frame(width: 180, height: 24).id("mask-wide")
          Box().background(.green).frame(width: 70, height: 24).id("mask-compact")
        }
        .mask {
          Box().background(.white).id("mask-shape")
        }
        .id("mask-vtf")
      }
      .frame(width: width, height: 60)

      let host = await SerenaAppHost.start(root: root, width: 260, height: 60)
      _ = try await host.commitAndRender(at: 0.0)
      let maskID = try #require(host.nodeID(forKey: "mask-shape"))
      #expect(host.session.isCustomChildHidden(maskID) == false)

      if width > 200 {
        #expect(host.layoutRect(forKey: "mask-wide") != nil)
        #expect(host.layoutRect(forKey: "mask-compact") == nil)
      } else {
        #expect(host.layoutRect(forKey: "mask-wide") == nil)
        #expect(host.layoutRect(forKey: "mask-compact") != nil)
      }
    }
  }

  @Test("Blocker 7 & Cleanups 5/6: nested ignoresSafeArea, chained contentMargins, ZStack minSize")
  @AppActor
  func nestedIgnoresSafeAreaChainedContentMarginsAndZStackMinSize() async throws {
    let root = VStack(alignment: .leading, spacing: 10) {
      Box {
        Box {
          Box().frame(width: 40, height: 16)
            .ignoresSafeArea(.all, edges: .top)
            .id("nested-isa-inner")
        }
        .ignoresSafeArea(.all, edges: .top)
      }
      .safeAreaPadding()
      .environment(\.safeAreaInsets, EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0))
      .id("nested-isa-parent")

      ScrollView(.vertical) {
        Box().frame(width: 60, height: 120).id("chained-cm-child")
      }
      .contentMargins(.all, 16, for: .scrollContent)
      .contentMargins(.all, 6, for: .scrollIndicators)
      .frame(width: 120, height: 60)
      .id("chained-cm-scroll")

      ZStack(alignment: .bottomTrailing) {
        Box().frame(width: 20, height: 20).id("zmin-child")
      }
      .frame(minWidth: 120, minHeight: 80)
      .id("zmin-stack")
    }

    let host = await SerenaAppHost.start(root: root, width: 260, height: 260)
    _ = await host.commit(at: 0.0)

    let parent = try #require(host.layoutRect(forKey: "nested-isa-parent"))
    let inner = try #require(host.layoutRect(forKey: "nested-isa-inner"))
    #expect(abs(inner.y - parent.y) < 0.5)

    let scroll = try #require(host.layoutRect(forKey: "chained-cm-scroll"))
    let scrollChild = try #require(host.layoutRect(forKey: "chained-cm-child"))
    #expect(abs((scrollChild.x - scroll.x) - 16) < 0.5)
    #expect(abs((scrollChild.y - scroll.y) - 16) < 0.5)

    let zStack = try #require(host.layoutRect(forKey: "zmin-stack"))
    let zChild = try #require(host.layoutRect(forKey: "zmin-child"))
    #expect(abs(zStack.width - 120) < 0.5 && abs(zStack.height - 80) < 0.5)
    #expect(abs((zChild.x + zChild.width) - (zStack.x + zStack.width)) < 0.5)
    #expect(abs((zChild.y + zChild.height) - (zStack.y + zStack.height)) < 0.5)
  }
}
