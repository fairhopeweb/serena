import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Fixtures

@AppActor
@Observable
private final class Phase34RegressionModel {
  var selectedRow: String? = "r1"
  var multiSelected: Set<String> = []
  var splitVisibility: NavigationSplitViewVisibility = .all
  var swipeEvents: [String] = []
  var pickerValue = "alpha"
  var oscillateTick = 0
}

private struct Blocker1FocusScopeView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Suppressed Child") {}
        .id("b1-suppressed")
      Button("Re-enabled Direct") {}
        .focusEffectDisabled(false)
        .id("b1-reenabled-direct")
      Button("Re-enabled Barrier") {}
        .id("b1-reenabled-barrier")
        .padding(8)
        .background(Color.white)
        .padding(4)
        .focusEffectDisabled(false)
      Button("Re-enabled Inner Barrier") {}
        .focusEffectDisabled(false)
        .id("b1-reenabled-inner")
        .padding(8)
        .background(Color.white)
    }
    .focusEffectDisabled(true)
  }
}

private struct Blocker3SplitView: View {
  @Bindable var model: Phase34RegressionModel
  let threeColumn: Bool
  let fixedSidebar: Float?
  let rtl: Bool

  var body: some View {
    Group {
      if threeColumn {
        NavigationSplitView(columnVisibility: $model.splitVisibility, showsHeaderBar: false) {
          sidebarBody
        } content: {
          Text("Content")
            .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
        } detail: {
          Text("Detail")
        }
      } else {
        NavigationSplitView(columnVisibility: $model.splitVisibility, showsHeaderBar: false) {
          sidebarBody
        } detail: {
          Text("Detail")
        }
      }
    }
    .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
  }

  @ViewBuilder
  private var sidebarBody: some View {
    if let fixedSidebar {
      Text("Sidebar").navigationSplitViewColumnWidth(fixedSidebar)
    } else {
      Text("Sidebar").navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
    }
  }
}

private struct Blocker4OscillatingListView: View {
  let controller: ListController
  @Bindable var model: Phase34RegressionModel
  let flipBox: OscillatingHeightBox

  var body: some View {
    List(
      count: 3,
      controller: controller,
      estimatedRowHeight: 44,
      autoMeasureRowHeights: true
    ) { idx in
      let h: Float = idx == 0 ? flipBox.nextHeight() : 48
      Box()
        .frame(height: h)
        .id("osc-row-\(idx)")
    }
    .frame(width: 240, height: 220)
    .id("osc-list")
  }
}

@AppActor
private final class OscillatingHeightBox {
  var toggle = false

  func nextHeight() -> Float {
    toggle.toggle()
    return toggle ? 40 : 96
  }
}

private struct Blocker5StackedSwipeListView: View {
  @Bindable var model: Phase34RegressionModel

  var body: some View {
    List(selection: $model.selectedRow) {
      swipeRow(id: "r1", title: "Row 1")
      swipeRow(id: "r2", title: "Row 2")
      swipeRow(id: "r3", title: "Row 3")
    }
    .swipeActionsContainer()
    .frame(width: 300, height: 180)
    .id("b5-list")
  }

  @AppActor
  private func swipeRow(id: String, title: String) -> some View {
    Text(title)
      .frame(width: 280, height: 40)
      .background(Color.white)
      .tag(id)
      .swipeActions(edge: .trailing, allowsFullSwipe: false) {
        Button("Archive") { model.swipeEvents.append("trailing-\(id)") }
          .id("b5-trail-\(id)")
      }
      .swipeActions(edge: .leading, allowsFullSwipe: false) {
        Button("Pin") { model.swipeEvents.append("leading-\(id)") }
          .id("b5-lead-\(id)")
      }
      .id("b5-row-\(id)")
  }
}

private struct Blocker6DisabledRowsListView: View {
  @Bindable var model: Phase34RegressionModel
  let mode: Int

  var body: some View {
    List(selection: $model.multiSelected) {
      if mode == 0 {
        Text("Row 0").tag("r0").id("b6-r0")
        Text("Row 1 Disabled").tag("r1").disabled(true).id("b6-r1")
        Text("Row 2").tag("r2").id("b6-r2")
        Text("Row 3 Disabled").tag("r3").disabled(true).id("b6-r3")
      } else if mode == 1 {
        Text("Only Disabled").tag("d0").disabled(true).id("b6-d0")
      }
    }
    .frame(width: 240, height: 180)
    .id("b6-list")
  }
}

private struct CleanupTintAndPickerView: View {
  @Bindable var model: Phase34RegressionModel

  var body: some View {
    VStack(spacing: 8) {
      List {
        Text("A").id("c-a")
        Text("B")
          .listRowSeparatorTint(.red)
          .listRowSeparatorTint(nil)
          .id("c-b")
      }
      .frame(width: 220, height: 100)
      .id("c-list")

      Picker("Letters", selection: $model.pickerValue) {
        Text("Alpha").tag("alpha")
        Text("Zebra").tag("zebra")
      }
      .pickerStyle(.menu)
      .id("c-picker")
    }
  }
}

private func findNode(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = findNode(child, key: key) { return match }
  }
  return nil
}

private func findFirstSeparator(_ node: NodeDescriptor) -> NodeDescriptor? {
  if node.role == "separator" { return node }
  for child in node.children {
    if let match = findFirstSeparator(child) { return match }
  }
  return nil
}

// MARK: - Review Blocker Regression Suite

@Suite("Phase 34 — Independent Review Blocker Regressions")
struct Phase34ReviewRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Blocker 1: .focusEffectDisabled fast-path propagates & .focusEffectDisabled(false) wins")
  @AppActor
  func focusEffectDisabledFastPathAndReenable() async throws {
    let host = await SerenaAppHost.start(
      root: Blocker1FocusScopeView(), width: 320, height: 220, theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Button inside VStack.focusEffectDisabled(true) must have zero focus ring.
    #expect(await host.invokeSemanticAction(.focus, on: "b1-suppressed") == true)
    _ = try await host.commitAndRender(at: 0.05)
    let suppressed = try #require(findNode(host.lowerDescriptor(), key: "b1-suppressed"))
    #expect(suppressed.visual.focusRingWidth == 0 && suppressed.visual.focusRingColor.alpha == 0)

    // Direct .focusEffectDisabled(false) inside disabled subtree re-enables focus ring.
    #expect(await host.invokeSemanticAction(.focus, on: "b1-reenabled-direct") == true)
    _ = try await host.commitAndRender(at: 0.1)
    let direct = try #require(findNode(host.lowerDescriptor(), key: "b1-reenabled-direct"))
    #expect(direct.visual.focusRingWidth == 2.5 && direct.visual.focusRingColor.alpha > 0)

    // Barrier-wrapped .focusEffectDisabled(false) (outer & inner) re-enables focus ring.
    #expect(await host.invokeSemanticAction(.focus, on: "b1-reenabled-barrier") == true)
    _ = try await host.commitAndRender(at: 0.15)
    let barrier = try #require(findNode(host.lowerDescriptor(), key: "b1-reenabled-barrier"))
    #expect(barrier.visual.focusRingWidth == 2.5 && barrier.visual.focusRingColor.alpha > 0)

    #expect(await host.invokeSemanticAction(.focus, on: "b1-reenabled-inner") == true)
    _ = try await host.commitAndRender(at: 0.2)
    let inner = try #require(findNode(host.lowerDescriptor(), key: "b1-reenabled-inner"))
    #expect(inner.visual.focusRingWidth == 2.5 && inner.visual.focusRingColor.alpha > 0)
  }

  @Test("Blocker 3: NavigationSplitView clamps to narrow viewports, restores widths, & guards edge")
  @AppActor
  func navigationSplitViewNarrowViewportClampRestorationAndGuards() async throws {
    let model = Phase34RegressionModel()
    let host = await SerenaAppHost.start(
      root: Blocker3SplitView(model: model, threeColumn: true, fixedSidebar: nil, rtl: false),
      width: 960, height: 420
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Drag sidebar from 220 to 290, ignoring duplicate .down inside slop and non-finite moves.
    let div0 = try #require(host.layoutRect(forKey: "split.divider.sidebar"))
    let p0 = SIMD2(div0.x + div0.width * 0.5, div0.y + 60)
    try await host.dispatch(
      .pointer(PointerEvent(position: p0, button: .primary, phase: .down, timestamp: 0.1)), at: 0.1
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(p0.x + 2, p0.y), button: .primary, phase: .down, timestamp: 0.11)
      ),
      at: 0.11
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2(.nan, p0.y), button: .primary, phase: .moved, timestamp: 0.12)
      ),
      at: 0.12
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(p0.x + 70, p0.y), button: .primary, phase: .moved, timestamp: 0.13)
      ),
      at: 0.13
    )
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(p0.x + 70, p0.y), button: .primary, phase: .up, timestamp: 0.14)
      ),
      at: 0.14
    )
    _ = try await host.commitAndRender(at: 0.16)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 290) < 0.5)

    // Narrow 3-column below sidebar.min + content.min (300 < 380)
    // and below sidebar.min (120 < 180).
    for narrowW: Float in [300, 120] {
      try await host.dispatch(.resize(width: narrowW, height: 420), at: 0.2)
      _ = try await host.commitAndRender(at: 0.22)
      let sb = try #require(host.layoutRect(forKey: "split.sidebar"))
      let ct = try #require(host.layoutRect(forKey: "split.content"))
      let dt = try #require(host.layoutRect(forKey: "split.detail"))
      #expect(sb.width.isFinite && ct.width.isFinite && dt.width.isFinite)
      #expect(sb.width >= 0 && ct.width >= 0 && dt.width > 0)
      #expect(sb.width + ct.width + dt.width + 2.0 <= narrowW + 0.5)
    }

    // Widen back to 960 -> dragged sidebar width (290) restores exactly!
    try await host.dispatch(.resize(width: 960, height: 420), at: 0.3)
    _ = try await host.commitAndRender(at: 0.32)
    #expect(abs((host.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 290) < 0.5)
  }

  @Test("Blocker 3: 2-column narrow clamp, RTL drag direction, fixed divider, & non-finite spec")
  @AppActor
  func navigationSplitViewTwoColumnRTLFixedAndSanitization() async throws {
    let model = Phase34RegressionModel()
    let twoHost = await SerenaAppHost.start(
      root: Blocker3SplitView(model: model, threeColumn: false, fixedSidebar: nil, rtl: true),
      width: 600, height: 300
    )
    _ = try await twoHost.commitAndRender(at: 0.0)
    try await twoHost.dispatch(.resize(width: 100, height: 300), at: 0.05)
    _ = try await twoHost.commitAndRender(at: 0.08)
    let sb2 = try #require(twoHost.layoutRect(forKey: "split.sidebar"))
    let dt2 = try #require(twoHost.layoutRect(forKey: "split.detail"))
    #expect(sb2.width + dt2.width + 1.0 <= 100.5 && dt2.width > 0)

    try await twoHost.dispatch(.resize(width: 600, height: 300), at: 0.1)
    _ = try await twoHost.commitAndRender(at: 0.12)
    let rtlDiv = try #require(twoHost.layoutRect(forKey: "split.divider.sidebar"))
    let rStart = SIMD2(rtlDiv.x + rtlDiv.width * 0.5, rtlDiv.y + 40)
    try await twoHost.dispatch(
      .pointer(PointerEvent(position: rStart, button: .primary, phase: .down, timestamp: 0.2)),
      at: 0.2
    )
    try await twoHost.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(rStart.x - 40, rStart.y), button: .primary, phase: .moved, timestamp: 0.22
        )
      ),
      at: 0.22
    )
    try await twoHost.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(rStart.x - 40, rStart.y), button: .primary, phase: .up, timestamp: 0.24
        )
      ),
      at: 0.24
    )
    _ = try await twoHost.commitAndRender(at: 0.26)
    #expect(abs((twoHost.layoutRect(forKey: "split.sidebar")?.width ?? 0) - 260) < 1.0)

    // Fixed column omits .colResize hit-slop divider; non-finite SplitColumnWidthSpec sanitizes.
    let fixedHost = await SerenaAppHost.start(
      root: Blocker3SplitView(model: model, threeColumn: false, fixedSidebar: 240, rtl: false),
      width: 600, height: 300
    )
    _ = try await fixedHost.commitAndRender(at: 0.0)
    #expect(fixedHost.layoutRect(forKey: "split.divider.sidebar") == nil)
    let badSpec = SplitColumnWidthSpec(min: .nan, ideal: .infinity, max: -.infinity)
    #expect(badSpec.ideal == 220 && badSpec.min == nil && badSpec.max == nil)
  }

  @Test("Blocker 4: autoMeasureRowHeights stops cleanly on convergence & oscillating heights")
  @AppActor
  func autoMeasureConvergenceAndOscillationCap() async throws {
    let convCtrl = ListController(count: 2, estimatedRowHeight: 44, viewportExtent: 200)
    let convHost = await SerenaAppHost.start(
      root: List(
        count: 2, controller: convCtrl, estimatedRowHeight: 44, autoMeasureRowHeights: true
      ) { idx in
        Box().frame(height: idx == 0 ? 32 : 70)
      }
      .frame(width: 200, height: 200),
      width: 200, height: 200
    )
    _ = await convHost.commit(at: 0.0)
    #expect(convHost.needsCommit == true)
    _ = await convHost.commit(at: 0.016)
    #expect(convHost.needsCommit == false)

    // Intentionally oscillating height halts cleanly after 3 commits (zero infinite loop!).
    let model = Phase34RegressionModel()
    let oscCtrl = ListController(count: 3, estimatedRowHeight: 44, viewportExtent: 220)
    let oscHost = await SerenaAppHost.start(
      root: Blocker4OscillatingListView(
        controller: oscCtrl, model: model, flipBox: OscillatingHeightBox()
      ),
      width: 240, height: 220
    )
    _ = await oscHost.commit(at: 0.0)
    #expect(oscHost.needsCommit == true)
    _ = await oscHost.commit(at: 0.016)
    #expect(oscHost.needsCommit == true)
    _ = await oscHost.commit(at: 0.032)
    #expect(oscHost.needsCommit == false)
  }

  @Test("Blocker 5: List(selection:) with stacked .trailing + .leading .swipeActions")
  @AppActor
  func listSelectionWithStackedTrailingAndLeadingSwipeActions() async throws {
    let model = Phase34RegressionModel()
    let host = await SerenaAppHost.start(
      root: Blocker5StackedSwipeListView(model: model),
      width: 300, height: 180
    )
    _ = try await host.commitAndRender(at: 0.0)

    // (a) Simple primary click on row 2 selects row 2 cleanly!
    let r2 = try #require(host.layoutRect(forKey: "b5-row-r2"))
    let r2Center = SIMD2(r2.x + r2.width * 0.5, r2.y + r2.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: r2Center, button: .primary, phase: .down, timestamp: 0.1)),
      at: 0.1
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: r2Center, button: .primary, phase: .up, timestamp: 0.12)),
      at: 0.12
    )
    #expect(model.selectedRow == "r2")

    // Non-finite scroll delta is ignored cleanly.
    try await host.dispatch(
      .scroll(
        ScrollEvent(position: r2Center, delta: SIMD2(.nan, 0), phase: .changed, isPrecise: true)),
      at: 0.15
    )

    // (b) Trackpad swipe left (delta.x > 0) reveals .trailing action on row 2!
    try await host.dispatch(
      .scroll(
        ScrollEvent(position: r2Center, delta: SIMD2(60, 0), phase: .changed, isPrecise: true)),
      at: 0.2
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: r2Center, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.22
    )
    _ = try await host.commitAndRender(at: 0.24)
    #expect(await host.invokeSemanticAction(.press, on: "b5-trail-r2") == true)
    #expect(model.swipeEvents == ["trailing-r2"])

    // (c) Trackpad swipe right (delta.x < 0) on row 1 bypasses inner .trailing & reveals .leading!
    let r1 = try #require(host.layoutRect(forKey: "b5-row-r1"))
    let r1Center = SIMD2(r1.x + r1.width * 0.5, r1.y + r1.height * 0.5)
    try await host.dispatch(
      .scroll(
        ScrollEvent(position: r1Center, delta: SIMD2(-60, 0), phase: .changed, isPrecise: true)),
      at: 0.3
    )
    try await host.dispatch(
      .scroll(ScrollEvent(position: r1Center, delta: .zero, phase: .ended, isPrecise: true)),
      at: 0.32
    )
    _ = try await host.commitAndRender(at: 0.34)
    #expect(await host.invokeSemanticAction(.press, on: "b5-lead-r1") == true)
    #expect(model.swipeEvents == ["trailing-r2", "leading-r1"])
  }

  @Test("Blocker 6 & Cleanups: Disabled declarative List rows skipped; tint nil & 64-char cap")
  @AppActor
  func disabledRowsSkippedAndCleanups() async throws {
    let model = Phase34RegressionModel()
    let host = await SerenaAppHost.start(
      root: Blocker6DisabledRowsListView(model: model, mode: 0), width: 240, height: 180
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(await host.invokeSemanticAction(.focus, on: "b6-list") == true)
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
    #expect(model.multiSelected == Set(["r0"]))
    try await host.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.12)), at: 0.12)
    #expect(model.multiSelected == Set(["r2"]))
    try await host.dispatch(.key(KeyEvent(code: .end, timestamp: 0.14)), at: 0.14)
    #expect(model.multiSelected == Set(["r2"]))
    try await host.dispatch(
      .key(KeyEvent(code: .a, modifiers: .meta, timestamp: 0.16)), at: 0.16
    )
    #expect(model.multiSelected == Set(["r0", "r2"]))

    // Empty & all-disabled lists never crash on navigation keys.
    for mode in [1, 2] {
      model.multiSelected = []
      let edgeHost = await SerenaAppHost.start(
        root: Blocker6DisabledRowsListView(model: model, mode: mode), width: 240, height: 180
      )
      _ = try await edgeHost.commitAndRender(at: 0.0)
      _ = await edgeHost.invokeSemanticAction(.focus, on: "b6-list")
      try await edgeHost.dispatch(.key(KeyEvent(code: .arrowDown, timestamp: 0.1)), at: 0.1)
      try await edgeHost.dispatch(
        .key(KeyEvent(code: .a, modifiers: .meta, timestamp: 0.12)), at: 0.12
      )
      #expect(model.multiSelected.isEmpty)
    }

    // Cleanup 1 & 3: .listRowSeparatorTint(nil) clears inner .red; 80-char typeahead stays bounded.
    let cleanupHost = await SerenaAppHost.start(
      root: CleanupTintAndPickerView(model: model), width: 260, height: 200, theme: .light
    )
    _ = try await cleanupHost.commitAndRender(at: 0.0)
    let listDesc = try #require(findNode(cleanupHost.lowerDescriptor(), key: "c-list"))
    let sep = try #require(findFirstSeparator(listDesc))
    #expect(sep.visual.background != .red)

    #expect(await cleanupHost.invokeSemanticAction(.focus, on: "c-picker") == true)
    #expect(await cleanupHost.invokeSemanticAction(.press, on: "c-picker") == true)
    _ = try await cleanupHost.commitAndRender(at: 0.05)
    for idx in 0..<80 {
      let t = 0.1 + Double(idx) * 0.005
      try await cleanupHost.dispatch(.key(KeyEvent(code: .x, text: "x", timestamp: t)), at: t)
    }
    try await cleanupHost.dispatch(.key(KeyEvent(code: .z, text: "z", timestamp: 2.0)), at: 2.0)
    try await cleanupHost.dispatch(.key(KeyEvent(code: .enter, timestamp: 2.05)), at: 2.05)
    #expect(model.pickerValue == "zebra")
  }
}
