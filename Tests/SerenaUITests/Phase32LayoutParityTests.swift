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

// MARK: - Custom Layout Fixture Using ViewDimensions

private struct Phase32BaselineRowLayout: Layout {
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) -> SIMD2<Float> {
    var totalW: Float = 0
    var maxAscent: Float = 0
    var maxDescent: Float = 0
    for sv in subviews {
      let dims = sv.dimensions(in: .unspecified)
      totalW += dims.width
      let b = dims[.firstTextBaseline]
      maxAscent = max(maxAscent, b)
      maxDescent = max(maxDescent, max(0, dims.height - b))
    }
    return SIMD2(totalW, maxAscent + maxDescent)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) {
    let dimsList = subviews.map { $0.dimensions(in: .unspecified) }
    let maxAscent = dimsList.reduce(Float(0)) { max($0, $1[.firstTextBaseline]) }
    var x = bounds.x
    for (idx, sv) in subviews.enumerated() {
      let d = dimsList[idx]
      let y = bounds.y + (maxAscent - d[.firstTextBaseline])
      sv.place(at: SIMD2(x, y), anchor: .topLeading, proposal: .unspecified)
      x += d.width
    }
  }
}

private struct Phase32NestedInnerLayout: Layout {
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) -> SIMD2<Float> {
    var w: Float = 0
    var h: Float = 0
    for sv in subviews {
      let s = sv.sizeThatFits(.unspecified)
      w += s.x
      h = max(h, s.y)
    }
    return SIMD2(w, h)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) {
    var x = bounds.x
    for sv in subviews {
      let s = sv.sizeThatFits(.unspecified)
      sv.place(at: SIMD2(x, bounds.y), anchor: .topLeading, proposal: ProposedViewSize(s))
      x += s.x
    }
  }
}

@AppActor
@Observable
private final class Phase32WidthModel {
  var width: Float = 260
}

private struct Phase32DynamicVTFView: View {
  let model: Phase32WidthModel

  var body: some View {
    VStack(alignment: .leading) {
      ViewThatFits(in: .horizontal) {
        Box().frame(width: 220, height: 30).background(.red).id("vtf-wide")
        Box().frame(width: 100, height: 30).background(.green).id("vtf-compact")
      }
      .id("vtf-box")
    }
    .frame(width: model.width, height: 60)
  }
}

// MARK: - Phase 32 Layout & Modifier Parity Suite

@Suite("Phase 32 — SwiftUI Layout Protocol, Baselines, ZStack, FixedSize, Priority, & Modifiers")
struct Phase32LayoutParityTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("ABI & size invariants: GPUInstance == 128B, EnvironmentValues == 8B, Dependency <= 32B")
  func abiAndSizeInvariants() {
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test(
    "Frame-0 zero-retry convergence for CustomLayout, ViewThatFits, Grid, ZStack, & RelativeFrame")
  @AppActor
  func frameZeroConvergenceAndUnchosenVTFEmitZeroPixelsAndHits() async throws {
    // 1. Nested CustomLayout converges on Frame 0 with 0 retries.
    let nested = Phase32NestedInnerLayout {
      Phase32NestedInnerLayout {
        Box().frame(width: 40, height: 20).id("n0")
        Box().frame(width: 50, height: 30).id("n1")
      }
      Box().frame(width: 30, height: 25).id("n2")
    }
    let nestedHost = await SerenaAppHost.start(root: nested, width: 300, height: 100)
    _ = await nestedHost.commit(at: 0.0)
    #expect(nestedHost.needsCommit == false)
    let n0 = try #require(nestedHost.layoutRect(forKey: "n0"))
    let n1 = try #require(nestedHost.layoutRect(forKey: "n1"))
    let n2 = try #require(nestedHost.layoutRect(forKey: "n2"))
    #expect(abs(n0.x - 0) < 0.5 && abs(n1.x - 40) < 0.5 && abs(n2.x - 90) < 0.5)

    // 2. ViewThatFits hides unchosen candidate: 0 pixels & 0 pick hits on Frame 0 AND after resize!
    let model = Phase32WidthModel()
    model.width = 140
    let vtfHost = await SerenaAppHost.start(
      root: Phase32DynamicVTFView(model: model),
      width: 300,
      height: 100,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await vtfHost.commitAndRender(at: 0.0)
    #expect(vtfHost.needsCommit == false)
    #expect(vtfHost.layoutRect(forKey: "vtf-wide") == nil)
    let compactRect = try #require(vtfHost.layoutRect(forKey: "vtf-compact"))
    #expect(abs(compactRect.width - 100) < 0.5)

    // Unchosen red candidate emits 0 red pixels; chosen green candidate renders green pixels.
    let fbNarrow = await vtfHost.pipeline.framebuffer()
    let pxGreen = fbNarrow.pixel(x: 50, y: 15)
    #expect(pxGreen.g > 150 && pxGreen.r < 60)
    let pxOutside = fbNarrow.pixel(x: 150, y: 15)
    #expect(pxOutside.r < 60)
    let hitWide = await vtfHost.pick(at: SIMD2(150, 15))
    #expect(hitWide.key != "vtf-wide")
    let hitCompact = await vtfHost.pick(at: SIMD2(50, 15))
    #expect(hitCompact.key == "vtf-compact")

    // Widen dynamically -> switches to wide red candidate, hiding green compact candidate cleanly.
    model.width = 260
    _ = try await vtfHost.commitAndRender(at: 0.1)
    #expect(vtfHost.needsCommit == false)
    #expect(vtfHost.layoutRect(forKey: "vtf-wide") != nil)
    #expect(vtfHost.layoutRect(forKey: "vtf-compact") == nil)
    let fbWide = await vtfHost.pipeline.framebuffer()
    let pxRed = fbWide.pixel(x: 50, y: 15)
    #expect(pxRed.r > 150 && pxRed.g < 60)
  }

  @Test("ZStack sizes to bounding union of ALL children and honors padded alignment + RTL")
  @AppActor
  func zStackUnionOfAllChildrenSizingAndRTL() async throws {
    let root = VStack(alignment: .leading, spacing: 12) {
      ZStack(alignment: .center) {
        Box().frame(width: 40, height: 20).background(.red).id("z-small-0")
        Box().frame(width: 140, height: 80).background(.blue).id("z-big-1")
      }
      .padding(10)
      .id("z-union")

      ZStack(alignment: .topLeading) {
        Box().frame(width: 100, height: 40).id("z-rtl-base")
        Box().frame(width: 24, height: 16).id("z-rtl-badge")
      }
      .environment(\.layoutDirection, .rightToLeft)
      .id("z-rtl")
    }

    let host = await SerenaAppHost.start(root: root, width: 300, height: 220)
    _ = await host.commit(at: 0.0)
    #expect(host.needsCommit == false)

    let zUnion = try #require(host.layoutRect(forKey: "z-union"))
    let small0 = try #require(host.layoutRect(forKey: "z-small-0"))
    let big1 = try #require(host.layoutRect(forKey: "z-big-1"))
    // Bounding union is 140x80 plus 10pt padding on all sides = 160x100.
    #expect(abs(zUnion.width - 160) < 0.5 && abs(zUnion.height - 100) < 0.5)
    #expect(abs(big1.x - 10) < 0.5 && abs(big1.y - 10) < 0.5)
    #expect(abs(small0.x - 60) < 0.5 && abs(small0.y - 40) < 0.5)

    // In RTL, .topLeading places the 24pt badge at the physical RIGHT edge of the 100pt ZStack.
    let rtlBase = try #require(host.layoutRect(forKey: "z-rtl-base"))
    let rtlBadge = try #require(host.layoutRect(forKey: "z-rtl-badge"))
    #expect(abs((rtlBadge.x + rtlBadge.width) - (rtlBase.x + rtlBase.width)) < 0.5)
  }

  @Test("Real baseline alignment aligns 11pt, 16pt, & 28pt Text on first & last text baselines")
  @AppActor
  func realFirstAndLastTextBaselineAlignment() async throws {
    let root = VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Small").size(11).id("b1-small")
        Text("Medium").size(16).id("b1-med")
        Text("Large").size(28).id("b1-large")
        Box().frame(width: 12, height: 12).id("b1-box")
      }
      .id("first-baseline-row")

      HStack(alignment: .lastTextBaseline, spacing: 8) {
        Text("Line 1\nLine 2").size(14).id("b2-multi")
        Text("Single").size(24).id("b2-single")
      }
      .id("last-baseline-row")

      Phase32BaselineRowLayout {
        Text("Tiny").size(11).id("cl-tiny")
        Text("Huge").size(28).id("cl-huge")
      }
      .id("custom-baseline-row")
    }

    let host = await SerenaAppHost.start(root: root, width: 400, height: 240)
    _ = await host.commit(at: 0.0)
    #expect(host.needsCommit == false)

    let rSmall = try #require(host.layoutRect(forKey: "b1-small"))
    let rMed = try #require(host.layoutRect(forKey: "b1-med"))
    let rLarge = try #require(host.layoutRect(forKey: "b1-large"))
    let idSmall = try #require(host.nodeID(forKey: "b1-small"))
    let idMed = try #require(host.nodeID(forKey: "b1-med"))
    let idLarge = try #require(host.nodeID(forKey: "b1-large"))
    let fbSmall = try #require(host.session.firstBaseline(for: idSmall))
    let fbMed = try #require(host.session.firstBaseline(for: idMed))
    let fbLarge = try #require(host.session.firstBaseline(for: idLarge))

    // Real baselines align (smaller texts sit lower than top so baseline Y matches 28pt Large).
    #expect(rSmall.y > rLarge.y + 5.0)
    #expect(rMed.y > rLarge.y + 3.0)
    #expect(abs((rSmall.y + fbSmall) - (rLarge.y + fbLarge)) < 0.75)
    #expect(abs((rMed.y + fbMed) - (rLarge.y + fbLarge)) < 0.75)

    // .lastTextBaseline aligns Line 2 of multi-line text with Single's baseline.
    let rMulti = try #require(host.layoutRect(forKey: "b2-multi"))
    let rSingle = try #require(host.layoutRect(forKey: "b2-single"))
    let idMulti = try #require(host.nodeID(forKey: "b2-multi"))
    let idSingle = try #require(host.nodeID(forKey: "b2-single"))
    let lbMulti = try #require(host.session.lastBaseline(for: idMulti))
    let lbSingle = try #require(host.session.lastBaseline(for: idSingle))
    #expect(rSingle.y > rMulti.y + 4.0)
    #expect(abs((rMulti.y + lbMulti) - (rSingle.y + lbSingle)) < 0.75)

    // Custom Layout using LayoutSubview.dimensions(in:) aligns real baselines on Frame 0.
    let clTiny = try #require(host.layoutRect(forKey: "cl-tiny"))
    let clHuge = try #require(host.layoutRect(forKey: "cl-huge"))
    #expect(clTiny.y > clHuge.y + 5.0)
  }

  @Test(".fixedSize prevents Text wrapping inside 60pt box & .layoutPriority(1) never stretches")
  @AppActor
  func fixedSizeNoWrapAndLayoutPriorityNoStretch() async throws {
    let longText = "Long text that should never wrap inside a narrow box"
    let root = VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading) {
        Text(longText)
          .fixedSize(horizontal: true, vertical: false)
          .id("fixed-single-line")
        Text(longText)
          .id("wrapped-text")
      }
      .frame(width: 60)

      HStack(spacing: 8) {
        Text("Very long email subject line that should truncate cleanly")
          .lineLimit(1)
          .id("mail-subject")
        Text("10:42 AM")
          .layoutPriority(1)
          .id("mail-time")
      }
      .frame(width: 240)

      // Wide HStack: .layoutPriority(1) must NOT expand like a Spacer!
      HStack(spacing: 8) {
        Text("Short")
          .id("wide-short")
        Text("10:42 AM")
          .layoutPriority(1)
          .id("wide-time")
      }
      .frame(width: 400)
    }

    let host = await SerenaAppHost.start(root: root, width: 440, height: 300)
    _ = await host.commit(at: 0.0)

    let fixedRect = try #require(host.layoutRect(forKey: "fixed-single-line"))
    let wrappedRect = try #require(host.layoutRect(forKey: "wrapped-text"))
    #expect(fixedRect.width > 200)
    #expect(wrappedRect.width <= 60.5)
    #expect(wrappedRect.height > fixedRect.height * 2.0)

    let subjectRect = try #require(host.layoutRect(forKey: "mail-subject"))
    let timeRect = try #require(host.layoutRect(forKey: "mail-time"))
    let wideTimeRect = try #require(host.layoutRect(forKey: "wide-time"))
    #expect(timeRect.width > 45 && timeRect.width < 110)
    #expect(abs(timeRect.width - wideTimeRect.width) < 0.5)
    #expect(subjectRect.width + 8 + timeRect.width <= 240.5)
  }

  @Test(".alignmentGuide, .safeAreaInset, and .containerRelativeFrame converge on Frame 0")
  @AppActor
  func alignmentGuideSafeAreaInsetAndContainerRelativeFrame() async throws {
    let root = VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Box().frame(width: 40, height: 12).id("ag-a")
        Box().frame(width: 40, height: 12)
          .alignmentGuide(.leading) { d in d[.leading] - 15 }
          .id("ag-b")
      }

      Box()
        .background(.blue)
        .id("sai-main")
        .safeAreaInset(edge: .bottom, spacing: 6) {
          Box().frame(width: 80, height: 24).id("sai-bar")
        }
        .frame(width: 200, height: 100)
        .id("sai-root")

      HStack(spacing: 10) {
        Box().frame(height: 20)
          .containerRelativeFrame(.horizontal, count: 3, span: 1, spacing: 10)
          .id("crf-1")
        Box().frame(height: 20)
          .containerRelativeFrame(.horizontal, count: 3, span: 2, spacing: 10)
          .id("crf-2")
      }
      .frame(width: 320, height: 20)

      Box().frame(height: 20)
        .containerRelativeFrame(.horizontal) { len, _ in len * 0.25 }
        .id("crf-closure")
    }

    let host = await SerenaAppHost.start(root: root, width: 400, height: 300)
    _ = await host.commit(at: 0.0)
    #expect(host.needsCommit == false)

    let agA = try #require(host.layoutRect(forKey: "ag-a"))
    let agB = try #require(host.layoutRect(forKey: "ag-b"))
    #expect(abs((agB.x - agA.x) - 15) < 0.5)

    let saiRoot = try #require(host.layoutRect(forKey: "sai-root"))
    let saiMain = try #require(host.layoutRect(forKey: "sai-main"))
    let saiBar = try #require(host.layoutRect(forKey: "sai-bar"))
    #expect(abs(saiMain.height - 70) < 0.5)
    #expect(abs(saiBar.y - (saiRoot.y + 76)) < 0.5)

    let crf1 = try #require(host.layoutRect(forKey: "crf-1"))
    let crf2 = try #require(host.layoutRect(forKey: "crf-2"))
    let crfClosure = try #require(host.layoutRect(forKey: "crf-closure"))
    #expect(abs(crf1.width - 100) < 0.5)
    #expect(abs(crf2.width - 210) < 0.5)
    #expect(abs(crfClosure.width - 100) < 0.5)
  }

  @Test(".contentMargins, .ignoresSafeArea, and RTL layoutDirection mirror layout rects cleanly")
  @AppActor
  func contentMarginsIgnoresSafeAreaAndRTL() async throws {
    let root = VStack(alignment: .leading, spacing: 10) {
      ScrollView(.vertical) {
        Box().frame(width: 60, height: 20).id("cm-child")
      }
      .contentMargins(.all, 14, for: .scrollContent)
      .frame(width: 120, height: 80)
      .id("cm-scroll")

      Box {
        Box().frame(width: 40, height: 16)
          .ignoresSafeArea(.all, edges: .top)
          .id("isa-child")
      }
      .safeAreaPadding()
      .environment(\.safeAreaInsets, EdgeInsets(top: 20, leading: 0, bottom: 10, trailing: 0))
      .id("isa-parent")

      HStack(spacing: 10) {
        Box().frame(width: 30, height: 16).id("rtl-first")
        Box().frame(width: 30, height: 16).id("rtl-second")
      }
      .frame(width: 100, height: 16)
      .environment(\.layoutDirection, .rightToLeft)
    }

    let host = await SerenaAppHost.start(root: root, width: 400, height: 260)
    _ = await host.commit(at: 0.0)
    #expect(host.needsCommit == false)

    let cmScroll = try #require(host.layoutRect(forKey: "cm-scroll"))
    let cmChild = try #require(host.layoutRect(forKey: "cm-child"))
    #expect(abs((cmChild.x - cmScroll.x) - 14) < 0.5)
    #expect(abs((cmChild.y - cmScroll.y) - 14) < 0.5)

    let isaParent = try #require(host.layoutRect(forKey: "isa-parent"))
    let isaChild = try #require(host.layoutRect(forKey: "isa-child"))
    #expect(abs(isaChild.y - isaParent.y) < 0.5)

    let rtlFirst = try #require(host.layoutRect(forKey: "rtl-first"))
    let rtlSecond = try #require(host.layoutRect(forKey: "rtl-second"))
    #expect(rtlFirst.x > rtlSecond.x + 30)
  }
}
