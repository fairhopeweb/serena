import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class GeometryTestModel {
  var boxWidth: Float = 120
  var boxHeight: Float = 40
  var tick = 0
}

@AppActor
private final class GeometryRecorder {
  var reportedSizes: [SIMD2<Float>] = []
  var widthChanges: [(old: Float, new: Float)] = []
}

private struct GeometryConvergenceView: View {
  let model: GeometryTestModel
  let recorder: GeometryRecorder

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Box {
        GeometryReader { proxy in
          recorder.reportedSizes.append(proxy.size)
          return Box()
            .frame(width: proxy.size.x * 0.5, height: proxy.size.y * 0.5)
            .background(.srgb(red: 0.2, green: 0.6, blue: 1.0))
            .id("half-child")
        }
        .id("geo-reader")
      }
      .frame(width: model.boxWidth, height: model.boxHeight)
      .id("geo-parent")

      Box()
        .frame(width: model.boxWidth, height: model.boxHeight)
        .onGeometryChange(for: Float.self, of: \.size.x) { oldVal, newVal in
          recorder.widthChanges.append((old: oldVal, new: newVal))
        }
        .id("geo-observed-box")

      Text("tick:\(model.tick)")
    }
    .padding(10)
  }
}

private struct StackingGPUView: View {
  let onBackPress: @AppActor () -> Void
  let onFrontPress: @AppActor () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      // 1. Background behind foreground, non-expanding despite oversized background box.
      Box()
        .frame(width: 80, height: 60)
        .background(Color(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
        .id("bg-fg")
        .background(alignment: .center) {
          Box()
            .frame(width: 140, height: 120)
            .background(Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
            .id("bg-layer")
        }
        .id("bg-host")

      // 2. Overlay in front of foreground at .topTrailing alignment.
      Box()
        .frame(width: 80, height: 60)
        .background(Color(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
        .id("ov-fg")
        .overlay(alignment: .topTrailing) {
          Box()
            .frame(width: 24, height: 24)
            .background(Color(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0))
            .id("ov-badge")
        }
        .id("ov-host")

      // 3. zIndex promotes earlier sibling above later sibling for both paint & hit-testing.
      ZStack {
        Box()
          .frame(width: 70, height: 60)
          .background(Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
          .zIndex(10)
          .onPress { onFrontPress() }
          .id("z-promoted")
        Box()
          .frame(width: 70, height: 60)
          .background(Color(red: 0.0, green: 0.0, blue: 1.0, alpha: 1.0))
          .zIndex(1)
          .onPress { onBackPress() }
          .id("z-lower")
      }
      .frame(width: 70, height: 60)
      .id("z-host")
    }
    .padding(12)
    .background(.black)
  }
}

private struct LayoutModifiersView: View {
  let safeInsets: EdgeInsets

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 0) {
        Box()
          .frame(width: 140, height: 24)
          .fixedSize(horizontal: true, vertical: false)
          .id("fixed-box")
        Box()
          .frame(width: 140, height: 24)
          .id("shrinkable-box")
      }
      .frame(width: 200, height: 24)

      HStack(spacing: 0) {
        Box()
          .frame(width: 220, height: 24)
          .layoutPriority(2)
          .id("prio-high")
        Box()
          .frame(width: 220, height: 24)
          .layoutPriority(1)
          .id("prio-low")
      }
      .frame(width: 300, height: 24)

      Box {
        Box()
          .frame(width: 40, height: 20)
          .id("safe-inner")
      }
      .safeAreaPadding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
      .clipped()
      .id("safe-box")
    }
    .environment(\.safeAreaInsets, safeInsets)
  }
}

private struct UnqualifiedFocusView: View {
  @FocusState var isActive: Bool

  var body: some View {
    Button("Ping") {}
      .id("unqual-btn")
      .focused($isActive)
  }
}

@Suite("SerenaUI Phase 11 Wave B1 Layout Composition, Geometry & Metal GPU Layering")
struct SerenaUIPhase11LayoutTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Group preserves flat lowering with zero extra layout box and forwards modifiers")
  @AppActor
  func groupFlatLoweringAndModifierPropagation() async throws {
    let root = VStack(spacing: 4) {
      Group {
        Text("First").id("g-1")
        Text("Second").id("g-2")
      }
      Group {
        Text("Third").id("g-3")
        Text("Fourth").id("g-4")
      }
      .foregroundStyle(Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
    }
    .id("group-root")

    let host = await SerenaAppHost.start(root: root, width: 240, height: 140)
    let desc = host.lowerDescriptor()
    // Exactly 4 direct children in VStack — zero extra container boxes emitted by Group!
    #expect(desc.key == "group-root")
    #expect(desc.children.count == 4)
    #expect(desc.children.map(\.key) == ["g-1", "g-2", "g-3", "g-4"])
    #expect(desc.children[2].text?.1.color == Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
    #expect(desc.children[3].text?.1.color == Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
  }

  @Test("GeometryReader converges deterministically and .onGeometryChange deduplicates")
  @AppActor
  func geometryReaderAndOnGeometryChange() async throws {
    let model = GeometryTestModel()
    let recorder = GeometryRecorder()
    let host = await SerenaAppHost.start(
      root: GeometryConvergenceView(model: model, recorder: recorder),
      width: 400,
      height: 300
    )

    // Frame 0: GeometryReader falls back to viewport (400x300), then detects 120x40 mismatch.
    _ = await host.commit(at: 0.0)
    #expect(recorder.reportedSizes == [SIMD2(400, 300)])
    #expect(host.needsCommit == true)
    #expect(recorder.widthChanges.count == 1)
    #expect(recorder.widthChanges[0].old == 120 && recorder.widthChanges[0].new == 120)

    // Frame 1: GeometryReader receives measured 120x40 -> half-child sizes to 60x20 and converges!
    _ = await host.commit(at: 0.016)
    #expect(recorder.reportedSizes == [SIMD2(400, 300), SIMD2(120, 40)])
    #expect(host.needsCommit == false)
    let halfRect = try #require(host.layoutRect(forKey: "half-child"))
    #expect(abs(halfRect.width - 60) < 0.5)
    #expect(abs(halfRect.height - 20) < 0.5)
    // Width did not change -> .onGeometryChange deduplicated!
    #expect(recorder.widthChanges.count == 1)

    // Changing only height (not derived width) + unrelated tick must NOT fire .onGeometryChange!
    model.boxHeight = 80
    model.tick += 1
    _ = await host.commit(at: 0.032)
    #expect(recorder.widthChanges.count == 1)
    // Follow-up commit converges GeometryReader to 120x80.
    _ = await host.commit(at: 0.048)
    let halfAfterHeight = try #require(host.layoutRect(forKey: "half-child"))
    #expect(abs(halfAfterHeight.height - 40) < 0.5)
    #expect(host.needsCommit == false)

    // Changing width fires .onGeometryChange once with exact (old: 120, new: 200).
    model.boxWidth = 200
    _ = await host.commit(at: 0.064)
    #expect(recorder.widthChanges.count == 2)
    #expect(recorder.widthChanges[1].old == 120 && recorder.widthChanges[1].new == 200)
  }

  @Test(".background, .overlay, and .zIndex stacking order and hit-testing on Metal GPU")
  @AppActor
  func backgroundOverlayAndZIndexOnMetalGPU() async throws {
    var frontClicks = 0
    var backClicks = 0
    let host = await SerenaAppHost.start(
      root: StackingGPUView(
        onBackPress: { backClicks += 1 },
        onFrontPress: { frontClicks += 1 }
      ),
      width: 300,
      height: 120,
      theme: .dark,
      preferNativeWebGPU: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    let fb = await host.pipeline.framebuffer()

    // 1. Background host stays non-expanding (80x60) and foreground paints over background.
    let bgHostRect = try #require(host.layoutRect(forKey: "bg-host"))
    #expect(abs(bgHostRect.width - 80) < 0.5 && abs(bgHostRect.height - 60) < 0.5)
    let bgCenterPx = fb.pixel(
      x: Int(bgHostRect.x + bgHostRect.width * 0.5),
      y: Int(bgHostRect.y + bgHostRect.height * 0.5)
    )
    #expect(bgCenterPx.g > 220 && bgCenterPx.r < 30)

    // 2. Overlay host stays 80x60; .topTrailing 24x24 blue badge paints on top at top-right corner.
    let ovHostRect = try #require(host.layoutRect(forKey: "ov-host"))
    let ovBadgeRect = try #require(host.layoutRect(forKey: "ov-badge"))
    #expect(abs(ovHostRect.width - 80) < 0.5 && abs(ovHostRect.height - 60) < 0.5)
    #expect(abs((ovBadgeRect.x + ovBadgeRect.width) - (ovHostRect.x + ovHostRect.width)) < 0.5)
    #expect(abs(ovBadgeRect.y - ovHostRect.y) < 0.5)
    let ovBadgePx = fb.pixel(
      x: Int(ovBadgeRect.x + ovBadgeRect.width * 0.5),
      y: Int(ovBadgeRect.y + ovBadgeRect.height * 0.5)
    )
    let ovBasePx = fb.pixel(x: Int(ovHostRect.x + 12), y: Int(ovHostRect.y + 45))
    #expect(ovBadgePx.b > 220 && ovBadgePx.g < 30)
    #expect(ovBasePx.g > 220 && ovBasePx.b < 30)

    // 3. zIndex(10) sibling paints over zIndex(1) sibling AND wins pick + pointer click!
    let zHostRect = try #require(host.layoutRect(forKey: "z-host"))
    let zCenter = SIMD2(zHostRect.x + zHostRect.width * 0.5, zHostRect.y + zHostRect.height * 0.5)
    let zCenterPx = fb.pixel(x: Int(zCenter.x), y: Int(zCenter.y))
    #expect(zCenterPx.r > 220 && zCenterPx.b < 30)

    let pick = await host.pick(at: zCenter)
    #expect(pick.key == "z-promoted")
    try await host.dispatch(
      .pointer(PointerEvent(position: zCenter, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: zCenter, button: .primary, phase: .up, timestamp: 0.11)),
      at: 0.11
    )
    #expect(frontClicks == 1 && backClicks == 0)
  }

  @Test(".clipped, .fixedSize, .layoutPriority, .safeAreaPadding, and Wave A StylePatch hooks")
  @AppActor
  func layoutModifiersAndWaveAStylePatchHooks() async throws {
    let host = await SerenaAppHost.start(
      root: LayoutModifiersView(
        safeInsets: EdgeInsets(top: 10, leading: 8, bottom: 12, trailing: 8)),
      width: 340,
      height: 180
    )

    _ = await host.commit(at: 0.0)
    let fixedRect = try #require(host.layoutRect(forKey: "fixed-box"))
    let shrinkRect = try #require(host.layoutRect(forKey: "shrinkable-box"))
    #expect(abs(fixedRect.width - 140) < 0.5)
    #expect(abs(shrinkRect.width - 60) < 0.5)

    let prioHigh = try #require(host.layoutRect(forKey: "prio-high"))
    let prioLow = try #require(host.layoutRect(forKey: "prio-low"))
    #expect(abs(prioHigh.width - 220) < 0.5)
    #expect(abs(prioLow.width - 80) < 0.5)

    let safeBox = try #require(host.layoutRect(forKey: "safe-box"))
    let safeInner = try #require(host.layoutRect(forKey: "safe-inner"))
    #expect(abs((safeInner.x - safeBox.x) - 14) < 0.5)
    #expect(abs((safeInner.y - safeBox.y) - 14) < 0.5)

    // Verify flat StylePatch Wave A hooks (zIndex sanitization, stickyPin, canvasPrimitives).
    let pin = StickyPinSpec(
      scrollContainerID: NodeID(99),
      pinTop: 8,
      minContentY: 0,
      maxContentY: 400
    )
    let prim = CanvasPrimitive.circle(center: SIMD2(10, 10), radius: 5, fill: .white)
    let styled: StyledView = Box()
      .clipped()
      .zIndex(.nan)
      .stickyPin(pin)
      .canvasPrimitives([prim])
      .layoutPriority(3)
    #expect(styled.stylePatch.visual.clipToBounds == true)
    #expect(styled.stylePatch.visual.zIndex == 0.0)
    #expect(styled.stylePatch.visual.stickyPin == pin)
    #expect(styled.stylePatch.visual.canvasPrimitives == [prim])
    #expect(styled.stylePatch.layoutPriority == 3)

    // Verify unqualified @FocusState compiles and binds cleanly when only SerenaUI is imported.
    let focusView = UnqualifiedFocusView()
    let focusHost = await SerenaAppHost.start(root: focusView, width: 160, height: 80)
    focusView.isActive = true
    _ = await focusHost.commit(at: 0.0)
    #expect(focusHost.focusedNodeID != nil && focusView.isActive == true)
    try await focusHost.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.1)), at: 0.1)
    #expect(focusHost.focusedNodeID == nil && focusView.isActive == false)
  }
}
