import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

private struct RedBoldRow: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("RedBold")
        .foregroundStyle(.red)
        .fontWeight(.bold)
        .id("composite-inner-text")
    }
  }
}

private struct CompositeBadge: View {
  var body: some View {
    Box()
      .frame(width: 40, height: 20)
      .background(.orange)
      .id("composite-badge")
  }
}

@AppActor
@Observable
private final class TapRebuildModel {
  var label: String = "Tap"
  var disableDoubleTap: Bool = false
  var removeDoubleTap: Bool = false
  var doubleTaps: Int = 0
  var otherTaps: Int = 0
}

private struct TapRebuildView: View {
  let model: TapRebuildModel

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      if model.removeDoubleTap {
        Box()
          .frame(width: 60, height: 30)
          .background(.blue)
          .onTapGesture { model.otherTaps += 1 }
          .id("target-a")
      } else {
        Text(model.label)
          .frame(width: 60, height: 30)
          .background(.blue)
          .disabled(model.disableDoubleTap)
          .onTapGesture(count: 2) { model.doubleTaps += 1 }
          .id("target-a")
      }
      Box()
        .frame(width: 60, height: 30)
        .background(.green)
        .onTapGesture { model.otherTaps += 1 }
        .id("target-b")
    }
    .padding(10)
  }
}

private func findDesc(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
  if root.key == key { return root }
  for child in root.children {
    if let match = findDesc(child, key: key) { return match }
  }
  return nil
}

@AppActor
private func sendTap(
  _ host: SerenaAppHost<some View>,
  point: SIMD2<Float>,
  at t: Double
) async throws {
  try await host.dispatch(
    .pointer(PointerEvent(position: point, button: .primary, phase: .down, timestamp: t)),
    at: t
  )
  try await host.dispatch(
    .pointer(PointerEvent(position: point, button: .primary, phase: .up, timestamp: t + 0.01)),
    at: t + 0.01
  )
}

@Suite("Phase 22 Wave 22B Review Blocker Regressions")
struct Phase22ReviewRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 1: Inner text-environment modifiers win across composites & EnvironmentScope")
  @AppActor
  func innerWinsTextEnvironmentScoping() async throws {
    let root = VStack(alignment: .leading, spacing: 6) {
      RedBoldRow()
        .padding(4)
        .foregroundStyle(.blue)
        .fontWeight(.light)

      VStack(alignment: .leading, spacing: 2) {
        Text("EnvRed").id("env-red-text")
        Image(systemName: "gear", size: 20).id("env-red-img")
      }
      .environment(\.foregroundStyle, AnyShapeStyle(Color.red))
      .foregroundStyle(.blue)

      VStack(alignment: .leading, spacing: 2) {
        Text("ChainedDirect").id("chained-direct")
      }
      .foregroundStyle(.red)
      .foregroundStyle(.blue)

      VStack(alignment: .leading, spacing: 2) {
        Text("ChainedBarrier").id("chained-barrier")
      }
      .foregroundStyle(.red)
      .padding(4)
      .background(.gray)
      .padding(4)
      .foregroundStyle(.blue)

      Button("DirectBtn") {}
        .foregroundStyle(.yellow)
        .id("direct-btn")
    }

    let host = await SerenaAppHost.start(root: root, width: 320, height: 260)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let compositeText = try #require(findDesc(desc, key: "composite-inner-text")?.text?.1)
    #expect(compositeText.color == .red)
    #expect(compositeText.weight == .bold)

    #expect(findDesc(desc, key: "env-red-text")?.text?.1.color == .red)
    #expect(findDesc(desc, key: "env-red-img")?.visual.image?.tint == .red)
    #expect(findDesc(desc, key: "chained-direct")?.text?.1.color == .red)
    #expect(findDesc(desc, key: "chained-barrier")?.text?.1.color == .red)

    let btnDesc = try #require(findDesc(desc, key: "direct-btn"))
    #expect(btnDesc.children.first?.text?.1.color == .yellow)
  }

  @Test("Blocker 2: .frame(..., alignment:) wraps any view while default .frame stays single-node")
  @AppActor
  func frameAlignmentWrapsAnyViewAndDefaultStaysSingleNode() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      CompositeBadge()
        .frame(maxWidth: .infinity, alignment: .trailing)
        .id("badge-maxw-frame")

      HStack(alignment: .center, spacing: 4) {
        Box().frame(width: 20, height: 10)
        Box().frame(width: 20, height: 10)
      }
      .id("hstack-inner")
      .frame(width: 200, height: 100, alignment: .bottomTrailing)
      .id("hstack-bt-frame")

      Image(systemName: "gear", size: 20)
        .id("img-inner")
        .frame(width: 200, height: 100, alignment: .bottomTrailing)
        .id("img-bt-frame")

      Image(systemName: "star", size: 20)
        .id("img-trailing-inner")
        .frame(maxWidth: .infinity, alignment: .trailing)
        .id("img-trailing-frame")

      Box()
        .frame(width: 80, height: 40)
        .background(.blue)
        .id("single-node-box")
    }
    .frame(width: 300)

    let host = await SerenaAppHost.start(root: root, width: 320, height: 340)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let badgeFrame = try #require(host.layoutRect(forKey: "badge-maxw-frame"))
    let badge = try #require(host.layoutRect(forKey: "composite-badge"))
    #expect(abs(badgeFrame.width - 300) < 0.5)
    #expect(abs((badge.x + badge.width) - (badgeFrame.x + 300)) < 0.5)

    let hsFrame = try #require(host.layoutRect(forKey: "hstack-bt-frame"))
    let hsInner = try #require(host.layoutRect(forKey: "hstack-inner"))
    #expect(abs(hsFrame.width - 200) < 0.5 && abs(hsFrame.height - 100) < 0.5)
    #expect(abs((hsInner.x + hsInner.width) - (hsFrame.x + 200)) < 0.5)
    #expect(abs((hsInner.y + hsInner.height) - (hsFrame.y + 100)) < 0.5)

    let imgFrame = try #require(host.layoutRect(forKey: "img-bt-frame"))
    let imgInner = try #require(host.layoutRect(forKey: "img-inner"))
    #expect(abs(imgInner.x - (imgFrame.x + 180)) < 0.5)
    #expect(abs(imgInner.y - (imgFrame.y + 80)) < 0.5)
    #expect(abs(imgInner.width - 20) < 0.5 && abs(imgInner.height - 20) < 0.5)

    let starFrame = try #require(host.layoutRect(forKey: "img-trailing-frame"))
    let starInner = try #require(host.layoutRect(forKey: "img-trailing-inner"))
    #expect(abs(starFrame.width - 300) < 0.5)
    #expect(abs(starInner.x - (starFrame.x + 280)) < 0.5)

    #expect(findDesc(desc, key: "single-node-box")?.children.isEmpty == true)
  }

  @Test("Blocker 3: PaintedLeafView inserts barrier for .padding/.background, keeps .frame flat")
  @AppActor
  func paintedLeafViewsPreservePaddingAndBackgroundBarriers() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      Color.red
        .id("color-inner")
        .padding(12)
        .background(.blue)
        .id("color-outer")
        .frame(width: 100, height: 80)

      Image(systemName: "gear", size: 20)
        .id("gear-inner")
        .padding(12)
        .background(.blue)
        .id("gear-outer")

      LinearGradient(colors: [.red, .yellow], startPoint: .top, endPoint: .bottom)
        .frame(width: 40, height: 20)
        .id("grad-inner")
        .padding(6)
        .background(.blue)
        .id("grad-outer")

      Color.green
        .frame(width: 50, height: 20)
        .id("flat-color-leaf")
    }

    let host = await SerenaAppHost.start(root: root, width: 240, height: 240)
    _ = await host.commit(at: 0.0)
    let desc = host.lowerDescriptor()

    let colorOuter = try #require(host.layoutRect(forKey: "color-outer"))
    let colorInner = try #require(host.layoutRect(forKey: "color-inner"))
    #expect(abs(colorOuter.width - 100) < 0.5 && abs(colorOuter.height - 80) < 0.5)
    #expect(abs(colorInner.x - (colorOuter.x + 12)) < 0.5)
    #expect(abs(colorInner.y - (colorOuter.y + 12)) < 0.5)
    #expect(abs(colorInner.width - 76) < 0.5 && abs(colorInner.height - 56) < 0.5)
    #expect(findDesc(desc, key: "color-outer")?.visual.background == .blue)
    #expect(findDesc(desc, key: "color-inner")?.visual.background == .red)

    let gearOuter = try #require(host.layoutRect(forKey: "gear-outer"))
    let gearInner = try #require(host.layoutRect(forKey: "gear-inner"))
    #expect(abs(gearOuter.width - 44) < 0.5 && abs(gearOuter.height - 44) < 0.5)
    #expect(abs(gearInner.x - (gearOuter.x + 12)) < 0.5)
    #expect(abs(gearInner.y - (gearOuter.y + 12)) < 0.5)
    #expect(abs(gearInner.width - 20) < 0.5 && abs(gearInner.height - 20) < 0.5)

    let gradOuter = try #require(host.layoutRect(forKey: "grad-outer"))
    let gradInner = try #require(host.layoutRect(forKey: "grad-inner"))
    #expect(abs(gradOuter.width - 52) < 0.5 && abs(gradOuter.height - 32) < 0.5)
    #expect(abs(gradInner.x - (gradOuter.x + 6)) < 0.5)
    #expect(abs(gradInner.y - (gradOuter.y + 6)) < 0.5)
    #expect(findDesc(desc, key: "flat-color-leaf")?.children.isEmpty == true)
  }

  @Test("Blocker 4: Column barriers inside HStack propagate vertical stretch & Divider height")
  @AppActor
  func columnBarriersInsideHStackPropagateVerticalStretchAndDivider() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 8) {
        Text("Hi")
          .frame(maxHeight: .infinity)
          .id("h-stretch-inner")
          .padding(8)
          .background(.blue)
          .id("h-stretch-outer")
        Box().frame(width: 20, height: 20)
      }
      .frame(width: 200, height: 80)

      HStack(alignment: .center, spacing: 8) {
        Box().frame(width: 20, height: 20)
        Divider()
          .id("h-div-leaf")
          .background(.red)
          .id("h-div-bg")
          .padding(4)
          .id("h-div-pad")
        Box().frame(width: 20, height: 20)
      }
      .frame(width: 200, height: 60)
    }

    let host = await SerenaAppHost.start(root: root, width: 240, height: 180)
    _ = await host.commit(at: 0.0)

    let stretchOuter = try #require(host.layoutRect(forKey: "h-stretch-outer"))
    let stretchInner = try #require(host.layoutRect(forKey: "h-stretch-inner"))
    #expect(abs(stretchOuter.height - 80) < 0.5)
    #expect(stretchOuter.width < 120)
    #expect(abs(stretchInner.height - 64) < 0.5)

    let divPad = try #require(host.layoutRect(forKey: "h-div-pad"))
    let divBg = try #require(host.layoutRect(forKey: "h-div-bg"))
    let divLeaf = try #require(host.layoutRect(forKey: "h-div-leaf"))
    #expect(abs(divPad.height - 60) < 0.5)
    #expect(abs(divBg.height - 52) < 0.5 && abs(divBg.width - 1) < 0.5)
    #expect(abs(divLeaf.height - 52) < 0.5 && abs(divLeaf.width - 1) < 0.5)
  }

  @Test("Blocker 6: ZStack with .padding(...) aligns children 1..<count to child 0 content rect")
  @AppActor
  func zStackPaddingAlignsAllLayeredChildren() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topLeading) {
        Box().frame(width: 100, height: 60).background(.blue).id("z-tl-a")
        Box().frame(width: 30, height: 20).background(.red).id("z-tl-b")
      }
      .padding(10)

      ZStack(alignment: .bottomTrailing) {
        Box().frame(width: 100, height: 60).background(.blue).id("z-br-a")
        Box().frame(width: 30, height: 20).background(.red).id("z-br-b")
      }
      .padding(10)
    }

    let host = await SerenaAppHost.start(root: root, width: 200, height: 200)
    _ = await host.commit(at: 0.0)

    let tlA = try #require(host.layoutRect(forKey: "z-tl-a"))
    let tlB = try #require(host.layoutRect(forKey: "z-tl-b"))
    #expect(abs(tlA.x - 10) < 0.5 && abs(tlA.y - 10) < 0.5)
    #expect(abs(tlB.x - tlA.x) < 0.5 && abs(tlB.y - tlA.y) < 0.5)

    let brA = try #require(host.layoutRect(forKey: "z-br-a"))
    let brB = try #require(host.layoutRect(forKey: "z-br-b"))
    #expect(abs(brB.x - (brA.x + 70)) < 0.5)
    #expect(abs(brB.y - (brA.y + 40)) < 0.5)
  }

  @Test("Cleanups: tapTracker survives commit rebuild, clears on blur/other-node, & barriers")
  @AppActor
  func tapTrackerHygieneAndEffectBarriers() async throws {
    let model = TapRebuildModel()
    let host = await SerenaAppHost.start(root: TapRebuildView(model: model), width: 200, height: 80)
    _ = await host.commit(at: 0.0)

    let rectA = try #require(host.layoutRect(forKey: "target-a"))
    let rectB = try #require(host.layoutRect(forKey: "target-b"))
    let ptA = SIMD2(rectA.x + 15, rectA.y + 15)
    let ptB = SIMD2(rectB.x + 15, rectB.y + 15)

    // Surviving a commit() rebuild between taps 1 and 2 fires double-tap.
    try await sendTap(host, point: ptA, at: 1.0)
    model.label = "Updated"
    _ = await host.commit(at: 1.1)
    try await sendTap(host, point: ptA, at: 1.2)
    #expect(model.doubleTaps == 1)

    // Tapping B between two taps on A clears A's partial count (A -> B -> A must not fire).
    try await sendTap(host, point: ptA, at: 2.0)
    try await sendTap(host, point: ptB, at: 2.1)
    try await sendTap(host, point: ptA, at: 2.2)
    #expect(model.doubleTaps == 1 && model.otherTaps == 1)

    // Window blur clears partial tap count.
    try await sendTap(host, point: ptA, at: 3.0)
    try await host.dispatch(.focusChange(false), at: 3.05)
    try await sendTap(host, point: ptA, at: 3.1)
    #expect(model.doubleTaps == 1)

    // Disabling then re-enabling prunes partial tap count.
    try await sendTap(host, point: ptA, at: 4.0)
    model.disableDoubleTap = true
    _ = await host.commit(at: 4.05)
    model.disableDoubleTap = false
    _ = await host.commit(at: 4.1)
    try await sendTap(host, point: ptA, at: 4.15)
    #expect(model.doubleTaps == 1)

    // .clipFade & .backdropBlur insert order barriers after .offset / .shadow.
    let barrierView = Box()
      .frame(width: 40, height: 20)
      .shadow(radius: 4)
      .clipFade(top: 8)
      .offset(x: 5)
      .backdropBlur(3)
      .id("effect-barrier-root")
    let bHost = await SerenaAppHost.start(root: barrierView, width: 120, height: 80)
    _ = await bHost.commit(at: 0.0)
    let bRoot = bHost.lowerDescriptor()
    #expect(bRoot.visual.backdropBlurSigma == 3)
    #expect(bRoot.children.first?.visual.clipFade.x == 8)
    #expect(bRoot.children.first?.children.first?.visual.shadowSigma == 4)
  }
}
