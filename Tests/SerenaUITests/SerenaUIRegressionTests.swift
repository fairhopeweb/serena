import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class RetirementModel {
  var showSecond: Bool = true
  var firstValue: Int = 1
  var secondValue: Int = 2
}

private struct RetirementView: View {
  let model: RetirementModel

  var body: some View {
    VStack(spacing: 8) {
      ObservedSubtree(id: "first") {
        Text("First: \(model.firstValue)").id("first-text")
      }
      if model.showSecond {
        ObservedSubtree(id: "second") {
          Text("Second: \(model.secondValue)").id("second-text")
        }
      }
    }
    .padding(8)
  }
}

@AppActor
@Observable
private final class DeepTreeModel {
  var outerLabel: String = "Outer"
  var innerLabel: String = "Inner"
  var leafValue: Int = 1
}

private struct DeepNestedView: View {
  let model: DeepTreeModel

  var body: some View {
    ObservedSubtree(id: "outer") {
      VStack(spacing: 4) {
        Text(model.outerLabel)
        ObservedSubtree(id: "inner") {
          VStack(spacing: 4) {
            Text(model.innerLabel)
            ObservedSubtree(id: "grandchild") {
              Text("Leaf: \(model.leafValue)").id("grandchild-leaf")
            }
          }
        }
      }
    }
  }
}

@AppActor
@Observable
private final class BarrierModel {
  var bgClicks: Int = 0
  var cardClicks: Int = 0
  var disabledClicks: Int = 0
  var observedBtnClicks: Int = 0
  var modalClicks: Int = 0
  var showModal: Bool = false
  var cardHovered: Bool = false
}

private struct BarrierView: View {
  let model: BarrierModel

  var body: some View {
    ZStack {
      VStack(spacing: 12) {
        Button("Background") { model.bgClicks += 1 }.alignSelf(.stretch).id("bg-btn")

        VStack(spacing: 8) {
          Button("Disabled Child") { model.disabledClicks += 1 }
            .disabled(true)
            .id("disabled-child-btn")
        }
        .padding(8)
        .onPress { model.cardClicks += 1 }
        .onHover { model.cardHovered = $0 }
        .id("clickable-card")

        VStack {
          Button("Ancestor Disabled") { model.disabledClicks += 1 }
            .id("ancestor-disabled-btn")
        }
        .disabled(true)

        ObservedSubtree(id: "disabled-sub") {
          Button("Observed Btn") { model.observedBtnClicks += 1 }
            .id("observed-disabled-btn")
        }
        .disabled(true)
      }
      .padding(12)

      if model.showModal {
        OverlayView(spec: .floatingHUD, isModal: true) {
          VStack(spacing: 8) {
            Button("Modal OK") { model.modalClicks += 1 }.alignSelf(.stretch).id("modal-ok")
          }
          .padding(16)
          .frame(width: 240, height: 120)
        }
        .id("modal-overlay")
      }
    }
  }
}

@AppActor
@Observable
private final class MultiFieldModel {
  let fieldA = TextFieldController(text: "")
  let fieldB = TextFieldController(text: "B")
  var changeCallsA: Int = 0
  var changeCallsB: Int = 0
  var repeatPressCount: Int = 0
}

private struct MultiFieldView: View {
  let model: MultiFieldModel

  var body: some View {
    VStack(spacing: 8) {
      TextField("Field A", controller: model.fieldA) { _ in model.changeCallsA += 1 }
        .id("field-a")
      TextField("Field B", controller: model.fieldB) { _ in model.changeCallsB += 1 }
        .id("field-b")
      Button("Action") { model.repeatPressCount += 1 }.id("action-btn")
    }
    .padding(12)
  }
}

@AppActor
@Observable
private final class EphemeralNoteModel {
  var mounted: Bool = true
  var text: String = "Init"
}

private struct EphemeralNoteView: View {
  let model: EphemeralNoteModel

  var body: some View {
    VStack {
      if model.mounted {
        TextField("Note", text: Binding(get: { model.text }, set: { model.text = $0 }))
          .id("temp-note")
      }
    }
  }
}

@Suite("SerenaUI Phase 3 Review Regressions")
struct SerenaUIRegressionTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("SubtreeDirtyTracker clears needsCommit after setTheme, resize, and subtree retirement")
  @AppActor
  func dirtyTrackerSlotRetirementAndBounds() async throws {
    let model = RetirementModel()
    let host = await SerenaAppHost.start(
      root: RetirementView(model: model), width: 300, height: 160)

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.needsCommit == false)

    host.setTheme(.dark)
    #expect(host.needsCommit == true)
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.needsCommit == false)

    try await host.dispatch(.resize(width: 360, height: 200), at: 0.1)
    #expect(host.needsCommit == true)
    _ = try await host.commitAndRender(at: 0.15)
    #expect(host.needsCommit == false)

    model.showSecond = false
    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.needsCommit == false)

    model.secondValue = 999
    #expect(host.needsCommit == false)

    model.showSecond = true
    _ = try await host.commitAndRender(at: 0.25)
    #expect(host.needsCommit == false)
    #expect(host.semanticTree.node(forKey: "second-text")?.label == "Second: 999")
  }

  @Test("3-level nested ObservedSubtree retains grandchild across outer cache hits")
  @AppActor
  func threeLevelNestedObservedSubtree() async throws {
    let model = DeepTreeModel()
    let host = await SerenaAppHost.start(
      root: DeepNestedView(model: model), width: 300, height: 160)

    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "outer") == 1)
    #expect(host.evaluationCount(forSubtree: "inner") == 1)
    #expect(host.evaluationCount(forSubtree: "grandchild") == 1)

    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.evaluationCount(forSubtree: "outer") == 1)
    #expect(host.evaluationCount(forSubtree: "grandchild") == 1)

    model.leafValue = 77
    #expect(host.needsCommit == true)
    _ = try await host.commitAndRender(at: 0.04)
    #expect(host.evaluationCount(forSubtree: "grandchild") == 2)
    #expect(host.semanticTree.node(forKey: "grandchild-leaf")?.label == "Leaf: 77")
  }

  @Test("Disabled ancestors, ObservedSubtree.disabled, release-outside, and focusChange(false)")
  @AppActor
  func disabledBarriersAndPointerGuards() async throws {
    let model = BarrierModel()
    let host = await SerenaAppHost.start(root: BarrierView(model: model), width: 400, height: 360)
    _ = try await host.commitAndRender(at: 0.0)

    let obsBtn = try #require(host.semanticTree.node(forKey: "observed-disabled-btn"))
    #expect(obsBtn.states.contains(.disabled))
    #expect(!obsBtn.supportedActions.contains(.press))
    #expect(await host.invokeSemanticAction(.press, on: "observed-disabled-btn") == false)
    #expect(await host.invokeSemanticAction(.press, on: "ancestor-disabled-btn") == false)

    let disRect = try #require(host.layoutRect(forKey: "disabled-child-btn"))
    let disPt = SIMD2<Float>(disRect.x + disRect.width * 0.5, disRect.y + disRect.height * 0.5)
    try await click(host, at: disPt, t: 0.1)
    #expect(model.disabledClicks == 0)
    #expect(model.cardClicks == 0)

    let bgRect = try #require(host.layoutRect(forKey: "bg-btn"))
    let bgPt = SIMD2<Float>(bgRect.x + bgRect.width * 0.5, bgRect.y + bgRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: bgPt, button: .primary, phase: .down)), at: 0.2)
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2(395, 355), button: .primary, phase: .up)), at: 0.21)
    try await click(host, at: bgPt, button: .secondary, t: 0.22)
    #expect(model.bgClicks == 0)

    let cardRect = try #require(host.layoutRect(forKey: "clickable-card"))
    try await host.dispatch(
      .pointer(PointerEvent(position: SIMD2(cardRect.x + 2, cardRect.y + 2), phase: .moved)),
      at: 0.25)
    #expect(model.cardHovered == true)
    try await host.dispatch(.focusChange(false), at: 0.26)
    #expect(model.cardHovered == false)
  }

  @Test("Modal barrier blocks background hits and Escape dismisses modal when unfocused")
  @AppActor
  func modalBarrierAndUnfocusedEscape() async throws {
    let model = BarrierModel()
    model.showModal = true
    let host = await SerenaAppHost.start(root: BarrierView(model: model), width: 400, height: 360)
    _ = try await host.commitAndRender(at: 0.0)

    let bgRect = try #require(host.layoutRect(forKey: "bg-btn"))
    let bgPt = SIMD2<Float>(bgRect.x + bgRect.width * 0.5, bgRect.y + bgRect.height * 0.5)
    #expect(await host.invokeSemanticAction(.press, on: "bg-btn") == false)
    try await click(host, at: bgPt, t: 0.1)
    #expect(model.bgClicks == 0)

    // treeUpdated auto-focused modal-ok and marked needsCommit so its focus ring can re-render.
    let modalOK = try #require(host.nodeID(forKey: "modal-ok"))
    #expect(host.focusedNodeID == SemanticNodeID(modalOK.rawValue))
    #expect(host.needsCommit == true)

    // Blur to focusedNodeID == nil, then confirm Escape still exits the active modal scope.
    #expect(await host.invokeSemanticAction(.blur, on: "modal-ok") == true)
    #expect(host.focusedNodeID == nil)
    try await host.dispatch(.key(KeyEvent(code: .escape, timestamp: 0.15)), at: 0.15)
    #expect(await host.invokeSemanticAction(.press, on: "bg-btn") == true)
    #expect(model.bgClicks == 1)
  }

  @Test("Multi-TextField IME cancels on focus move, onChange gates preedit/arrows, repeat guard")
  @AppActor
  func multiTextFieldIMEAndKeyGuards() async throws {
    let model = MultiFieldModel()
    let host = await SerenaAppHost.start(
      root: MultiFieldView(model: model), width: 320, height: 200)
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.focus, on: "field-a") == true)
    try await host.dispatch(.ime(.preedit("ni", 2..<2)), at: 0.1)
    #expect(model.fieldA.edit.isComposing == true)
    #expect(model.changeCallsA == 0)

    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.15)), at: 0.15)
    #expect(model.fieldA.edit.isComposing == false)
    #expect(model.fieldA.text == "")
    #expect(model.changeCallsA == 0)

    _ = try await host.commitAndRender(at: 0.2)
    #expect(host.needsCommit == false)
    try await host.dispatch(.key(KeyEvent(code: .arrowLeft, timestamp: 0.25)), at: 0.25)
    #expect(model.changeCallsB == 0)
    #expect(host.needsCommit == true)

    #expect(await host.invokeSemanticAction(.blur, on: "field-a") == false)
    let fieldBID = try #require(host.nodeID(forKey: "field-b"))
    #expect(host.focusedNodeID == SemanticNodeID(fieldBID.rawValue))

    #expect(await host.invokeSemanticAction(.focus, on: "action-btn") == true)
    try await host.dispatch(.key(KeyEvent(code: .enter, isRepeat: true, timestamp: 0.3)), at: 0.3)
    try await host.dispatch(.key(KeyEvent(code: .space, isRepeat: true, timestamp: 0.31)), at: 0.31)
    #expect(model.repeatPressCount == 0)
    try await host.dispatch(.key(KeyEvent(code: .enter, timestamp: 0.32)), at: 0.32)
    #expect(model.repeatPressCount == 1)
  }

  @Test("StylePatch auto-assigned, overlay completeness, and List overflow/Double precision")
  @AppActor
  func stylePatchOverlayAndListGuards() async throws {
    let merged = StylePatch(role: .generic, label: "Old").merged(
      with: StylePatch(label: "Go", value: "Ready", checked: true, liveRegion: .polite)
    )
    #expect(merged.label == "Go")
    #expect(merged.value == "Ready")
    #expect(merged.checked == true)
    #expect(merged.liveRegion == .polite)

    let overlayHost = await SerenaAppHost.start(
      root: ObservedSubtree(id: "ov") { Text("Hello") }
        .accessibilityHint("Hint")
        .checked(true)
        .liveRegion(.assertive)
        .fontSize(20)
        .id("ov-text"),
      width: 240,
      height: 100
    )
    _ = try await overlayHost.commitAndRender(at: 0.0)
    let ovNode = try #require(overlayHost.semanticTree.node(forKey: "ov-text"))
    #expect(ovNode.description == "Hint")
    #expect(ovNode.states.contains(.checked))
    #expect(ovNode.liveRegion == .assertive)

    let zeroCtrl = ListController(count: 0, estimatedRowHeight: 0, viewportExtent: 600)
    let nanCtrl = ListController(count: 1_000, estimatedRowHeight: .nan, viewportExtent: 0)
    let hugeCtrl = ListController(
      count: Int.max,
      estimatedRowHeight: 1.0,
      viewportExtent: 600,
      overscan: Int.max,
      initialScrollOffset: Double.greatestFiniteMagnitude
    )
    #expect(zeroCtrl.materializedRange == 0..<0)
    #expect(nanCtrl.materializedRange == 0..<0)
    #expect(hugeCtrl.materializedRange.count >= 0)

    let subpixelOffset = Double(600_000) * 32.0 + 0.5
    let spHost = await SerenaAppHost.start(
      root: List(
        count: 1_000_000,
        estimatedRowHeight: 32,
        overscan: 1,
        scrollOffset: subpixelOffset
      ) { idx in Box().id("sp-row-\(idx)") }
      .frame(width: 300, height: 200),
      width: 300,
      height: 200
    )
    _ = spHost.buildSceneCommit(at: 0.0)
    let row600k = try #require(spHost.layoutRect(forKey: "sp-row-600000"))
    #expect(abs(row600k.y - (-0.5)) < 0.01)
  }

  @Test("root didSet, lowerDescriptor purity, retained edit pruning, ForEach dedup, scrolled pick")
  @AppActor
  func cacheHygieneForEachDedupAndScrolledHitTest() async throws {
    let noteModel = EphemeralNoteModel()
    let noteHost = await SerenaAppHost.start(
      root: EphemeralNoteView(model: noteModel),
      width: 260,
      height: 100
    )
    _ = try await noteHost.commitAndRender(at: 0.0)
    #expect(await noteHost.invokeSemanticAction(.focus, on: "temp-note") == true)
    try await noteHost.dispatch(
      .key(KeyEvent(code: .unknown, text: "!", timestamp: 0.05)), at: 0.05)
    #expect(noteModel.text == "Init!")
    noteModel.mounted = false
    _ = try await noteHost.commitAndRender(at: 0.1)
    noteModel.mounted = true
    _ = try await noteHost.commitAndRender(at: 0.15)
    #expect(await noteHost.invokeSemanticAction(.focus, on: "temp-note") == true)
    try await noteHost.dispatch(.key(KeyEvent(code: .z, modifiers: .meta, timestamp: 0.2)), at: 0.2)
    #expect(noteModel.text == "Init!")

    var clickedRows: [Int] = []
    let scrollHost = await SerenaAppHost.start(
      root: VStack {
        ForEach(["dup", "dup", "dup"], id: \.self) { label in Text(label) }
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { idx in
              Button("Row \(idx)") { clickedRows.append(idx) }
                .frame(width: 200, height: 50)
                .id("scroll-btn-\(idx)")
            }
          }
        }
        .frame(width: 200, height: 100)
        .id("btn-scroller")
      },
      width: 240,
      height: 220
    )

    let preDesc = scrollHost.lowerDescriptor()
    #expect(scrollHost.needsCommit == true)
    #expect(preDesc.children.count == 4)
    #expect(Set(preDesc.children.map(\.id)).count == 4)

    _ = try await scrollHost.commitAndRender(at: 0.0)
    #expect(scrollHost.needsCommit == false)

    let scrollerRect = try #require(scrollHost.layoutRect(forKey: "btn-scroller"))
    let tapPt = SIMD2<Float>(scrollerRect.x + 40, scrollerRect.y + 25)
    try await scrollHost.dispatch(
      .scroll(ScrollEvent(position: tapPt, delta: SIMD2(0, 50), timestamp: 0.1)),
      at: 0.1
    )
    try await click(scrollHost, at: tapPt, t: 0.11)
    #expect(clickedRows == [1])

    let replacementRoot = EphemeralNoteView(model: EphemeralNoteModel())
    noteHost.root = replacementRoot
    #expect(noteHost.needsCommit == true)
  }

  @AppActor
  private func click<V: View>(
    _ host: SerenaAppHost<V>,
    at point: SIMD2<Float>,
    button: PointerButton = .primary,
    t: Double
  ) async throws {
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: button, phase: .down, timestamp: t)),
      at: t
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: point, button: button, phase: .up, timestamp: t + 0.01)),
      at: t + 0.01
    )
  }
}
