import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor @Observable
private final class ToggleResizeModel {
  var isOn = true
  var cachedOn = false
  var sideWidth: Float = 40
  var accented = false
}

private struct ToggleResizeProbeView: View {
  @Bindable var model: ToggleResizeModel
  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .center, spacing: 12) {
          Box().frame(width: 40, height: 24)
            .background(model.accented ? .red : .blue).opacity(model.accented ? 0.3 : 1.0)
            .motion(.easeInOut(duration: 0.4)).id("unrelated-box")
          Spacer()
          Toggle("Patch numbers", isOn: $model.isOn).id("toolbar-switch")
        }.padding(horizontal: 16).frame(height: 44).fillCrossAxis()
        Form {
          Section {
            Toggle("Wallpaper tinting", isOn: $model.isOn).id("form-switch")
            ObservedSubtree(id: "cached-row") {
              Toggle("Cached switch", isOn: $model.cachedOn).id("cached-switch")
            }
          }
        }
      }.flexGrow(1).flexShrink(1)
      Box().frame(width: model.sideWidth, height: 40)
    }.frame(width: .percent(1), height: .percent(1))
  }
}

private struct UserMotionSwitchView: View {
  @Bindable var model: ToggleResizeModel
  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      Box().frame(width: model.sideWidth, height: 40)
      Toggle(isOn: $model.isOn) { Text("User motion").id("user-label") }
        .clipped().id("user-switch").motion(.easeInOut(duration: 0.4))
    }.padding(16)
  }
}

private struct TransactionSwitchView: View {
  @Bindable var model: ToggleResizeModel
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 0) {
        Box().frame(width: model.sideWidth, height: 40)
        Toggle(isOn: $model.isOn) { Text("Plain").id("plain-label") }
          .clipped().id("plain-switch")
      }
      HStack(alignment: .center, spacing: 0) {
        Box().frame(width: model.sideWidth, height: 40)
        ObservedSubtree(id: "tx-cached") {
          Toggle(isOn: $model.cachedOn) { Text("Clipped").id("tx-label") }
            .clipped().id("tx-switch")
        }
      }
      HStack(alignment: .center, spacing: 0) {
        Box().frame(width: model.sideWidth, height: 40)
        Toggle(isOn: $model.isOn) {
          Text("Custom").motion(.linear(duration: 0.6)).id("custom-label")
        }.id("custom-switch")
      }
      HStack(alignment: .center, spacing: 0) {
        Box().frame(width: model.sideWidth, height: 40)
        Toggle(isOn: $model.isOn, motion: .instant) { Text("Instant").id("instant-label") }
          .clipped().id("instant-switch")
      }
    }.padding(16).frame(width: .percent(1), height: .percent(1))
  }
}

@Suite("Toggle Switch Resize & Motion Regressions")
struct ToggleResizeRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @AppActor
  private static func expectSnapped(_ host: SerenaAppHost<ToggleResizeProbeView>, _ keys: [String])
    async throws
  {
    for key in keys {
      for s in ["", ".track", ".knob"] {
        let l = try #require(host.layoutRect(forKey: "\(key)\(s)"))
        let p = try #require(await host.presentedNode(forKey: "\(key)\(s)"))
        #expect(abs(p.rect.x - l.x) < 0.5 && abs(p.rect.y - l.y) < 0.5)
      }
    }
  }

  @Test("Switch snaps on shrink, grow, and cached sibling resize without breaking unrelated motion")
  @AppActor
  func switchResizeAndCachedSiblingMatchesFreshBaseline() async throws {
    let all = ["toolbar-switch", "form-switch", "cached-switch"]
    let model = ToggleResizeModel()
    let host = await SerenaAppHost.start(
      root: ToggleResizeProbeView(model: model), width: 1_000, height: 420, theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    model.cachedOn = true
    _ = try await host.commitAndRender(at: 0.1)
    _ = try await host.renderFrame(at: 1.5)
    for (width, at) in [(640, 1.5), (1_000, 3.0)] {
      if at > 1.5 { _ = try await host.renderFrame(at: at) }
      try await host.dispatch(.resize(width: Float(width), height: 420), at: at)
      #expect(try await host.commitAndRender(at: at).activeAnimations == 0)
      try await Self.expectSnapped(host, all)
      let fresh = ToggleResizeModel()
      fresh.cachedOn = true
      let base = await SerenaAppHost.start(
        root: ToggleResizeProbeView(model: fresh), width: width, height: 420, theme: .light
      )
      _ = try await base.commitAndRender(at: 0.0)
      let diff = PixelDiff.compare(
        try await host.pipeline.captureFramebuffer(),
        try await base.pipeline.captureFramebuffer(), channelTolerance: 0
      )
      #expect(diff.mismatchedPixels == 0)
    }
    let evalBefore = host.evaluationCount(forSubtree: "cached-row")
    let trackBeforeX = try #require(host.layoutRect(forKey: "cached-switch.track")).x
    model.sideWidth = 240
    #expect(try await host.commitAndRender(at: 3.1).activeAnimations == 0)
    #expect(host.evaluationCount(forSubtree: "cached-row") == evalBefore)
    #expect(try #require(host.layoutRect(forKey: "cached-switch.track")).x < trackBeforeX - 150)
    try await Self.expectSnapped(host, all)

    model.accented = true
    try await host.dispatch(.resize(width: 640, height: 420), at: 3.2)
    _ = try await host.commitAndRender(at: 3.2)
    try await Self.expectSnapped(host, all)
    _ = try await host.renderFrame(at: 3.4)
    let boxMid = try #require(await host.presentedNode(forKey: "unrelated-box"))
    #expect(boxMid.opacity > 0.35 && boxMid.opacity < 0.95)
    #expect(boxMid.fill != .blue && boxMid.fill != .red)
  }

  @Test("Switch preserves toggle spring, retarget, and explicit user root motion coupling")
  @AppActor
  func switchToggleAnimationAndUserRootMotion() async throws {
    let model = ToggleResizeModel()
    model.isOn = false
    let host = await SerenaAppHost.start(
      root: UserMotionSwitchView(model: model), width: 480, height: 120, theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    let knob0 = try #require(await host.presentedNode(forKey: "user-switch.knob"))
    let track0 = try #require(await host.presentedNode(forKey: "user-switch.track"))
    #expect(await host.invokeSemanticAction(.press, on: "user-switch"))
    #expect(try await host.commitAndRender(at: 0.1).activeAnimations > 0)
    _ = try await host.renderFrame(at: 0.25)
    let knobMid = try #require(await host.presentedNode(forKey: "user-switch.knob"))
    let trackMid = try #require(await host.presentedNode(forKey: "user-switch.track"))
    #expect(knobMid.offset.x > knob0.offset.x + 1.0 && knobMid.offset.x < 17.5)
    #expect(trackMid.fill != track0.fill)
    #expect(await host.invokeSemanticAction(.press, on: "user-switch"))
    _ = try await host.commitAndRender(at: 0.26)
    _ = try await host.renderFrame(at: 1.5)
    #expect(abs(try #require(await host.presentedNode(forKey: "user-switch.knob")).offset.x) < 0.5)

    model.sideWidth = 140
    _ = try await host.commitAndRender(at: 1.6)
    _ = try await host.renderFrame(at: 1.8)
    let rootM = try #require(await host.presentedNode(forKey: "user-switch"))
    let trackM = try #require(await host.presentedNode(forKey: "user-switch.track"))
    let labelM = try #require(await host.presentedNode(forKey: "user-label"))
    let label0 = try #require(host.layoutRect(forKey: "user-label"))
    let root0Layout = try #require(host.layoutRect(forKey: "user-switch"))
    #expect(abs(trackM.rect.x - rootM.rect.x) < 0.5 && rootM.rect.x > track0.rect.x + 10.0)
    #expect(abs((labelM.rect.x - rootM.rect.x) - (label0.x - root0Layout.x)) < 0.5)
  }

  @Test("withAnimation keeps clipped cached Toggle label aligned and preserves custom label motion")
  @AppActor
  func switchWithAnimationAlignsClippedCachedLabelAndPreservesCustomLabelMotion() async throws {
    let model = ToggleResizeModel()
    let host = await SerenaAppHost.start(
      root: TransactionSwitchView(model: model), width: 600, height: 240, theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    let pairs = [("plain-switch", "plain-label"), ("tx-switch", "tx-label")]
    var initials: [(rootX: Float, labelDelta: Float)] = []
    for (sw, lb) in pairs {
      let r = try #require(await host.presentedNode(forKey: sw))
      let l = try #require(await host.presentedNode(forKey: lb))
      initials.append((r.rect.x, l.rect.x - r.rect.x))
    }
    let custom0 = try #require(await host.presentedNode(forKey: "custom-label"))
    let instant0 = try #require(await host.presentedNode(forKey: "instant-switch"))
    let instantLabel0 = try #require(await host.presentedNode(forKey: "instant-label"))
    let evalBefore = host.evaluationCount(forSubtree: "tx-cached")

    withAnimation(.snappy) {
      model.sideWidth = 200
      model.isOn = false
    }
    _ = try await host.commitAndRender(at: 0.1)
    _ = try await host.renderFrame(at: 0.18)
    #expect(host.evaluationCount(forSubtree: "tx-cached") == evalBefore)
    var snappyProgress: Float = 0
    for (idx, (sw, lb)) in pairs.enumerated() {
      let r = try #require(await host.presentedNode(forKey: sw))
      let t = try #require(await host.presentedNode(forKey: "\(sw).track"))
      let k = try #require(await host.presentedNode(forKey: "\(sw).knob"))
      let l = try #require(await host.presentedNode(forKey: lb))
      snappyProgress = (r.rect.x - initials[idx].rootX) / 160.0
      #expect(r.rect.x > initials[idx].rootX + 15.0 && r.rect.x < initials[idx].rootX + 145.0)
      #expect(abs(t.rect.x - r.rect.x) < 0.5 && abs(k.rect.x - (t.rect.x + 3.0)) < 0.5)
      #expect(abs((l.rect.x - r.rect.x) - initials[idx].labelDelta) < 0.5)
    }
    let customMid = try #require(await host.presentedNode(forKey: "custom-label"))
    let customProgress = (customMid.rect.x - custom0.rect.x) / 160.0
    #expect(customProgress > 0.08 && customProgress < 0.22)
    #expect(customProgress < snappyProgress - 0.15)
    let instR = try #require(await host.presentedNode(forKey: "instant-switch"))
    let instK = try #require(await host.presentedNode(forKey: "instant-switch.knob"))
    let instL = try #require(await host.presentedNode(forKey: "instant-label"))
    #expect(abs(instR.rect.x - (instant0.rect.x + 160.0)) < 0.5 && abs(instK.offset.x) < 0.5)
    #expect(abs(instL.rect.x - (instantLabel0.rect.x + 160.0)) < 0.5)

    _ = try await host.renderFrame(at: 1.5)
    model.sideWidth = 40
    _ = try await host.commitAndRender(at: 1.6)
    for (idx, (sw, lb)) in pairs.enumerated() {
      let r = try #require(await host.presentedNode(forKey: sw))
      let t = try #require(await host.presentedNode(forKey: "\(sw).track"))
      let l = try #require(await host.presentedNode(forKey: lb))
      #expect(abs(r.rect.x - initials[idx].rootX) < 0.5 && abs(t.rect.x - r.rect.x) < 0.5)
      #expect(abs((l.rect.x - r.rect.x) - initials[idx].labelDelta) < 0.5)
    }
  }
}
