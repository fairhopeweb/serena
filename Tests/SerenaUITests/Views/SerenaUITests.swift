import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaText
import SerenaUI
import Testing

@AppActor
@Observable
private final class LightSwitchModel {
  var isOn: Bool = false
  var pressCount: Int = 0
}

private struct LightSwitchView: View {
  let model: LightSwitchModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      Text(model.isOn ? "Lights On" : "Lights Off")
        .font(theme.typography.headline)
        .id("status-label")
      Toggle("Room Light", isOn: Binding(get: { model.isOn }, set: { model.isOn = $0 }))
        .id("light-switch")
        .motion(.snappy)
      Button("Pulse") {
        model.pressCount += 1
      }
      .id("pulse-button")
    }
    .padding(theme.spacing.lg)
    .background(theme.palette.surface)
    .cornerRadius(theme.radii.lg)
    .id("switch-card")
  }
}

@AppActor
@Observable
private final class SplitDashboardModel {
  var titleA: String = "Alpha"
  var countB: Int = 10
}

@AppActor
private final class EvalCounter {
  var a: Int = 0
  var b: Int = 0
}

private struct SplitDashboardView: View {
  let model: SplitDashboardModel
  let counter: EvalCounter

  var body: some View {
    VStack(spacing: 8) {
      ObservedSubtree(id: "paneA") {
        counter.a += 1
        return Text("A: \(model.titleA)").id("label-a")
      }
      ObservedSubtree(id: "paneB") {
        counter.b += 1
        return Text("B: \(model.countB)").id("label-b")
      }
    }
    .padding(12)
  }
}

@AppActor
@Observable
private final class LargeListModel {
  var scrollOffset: Double = 0
  var materializedRows: [Int] = []
}

private struct MillionRowListView: View {
  let model: LargeListModel

  var body: some View {
    List(
      count: 1_000_000,
      estimatedRowHeight: 32,
      overscan: 3,
      scrollOffset: model.scrollOffset
    ) { index in
      model.materializedRows.append(index)
      return HStack(spacing: 8) {
        Text("Row #\(index)")
          .id("row-text-\(index)")
      }
      .padding(horizontal: 12, vertical: 6)
      .background(
        index % 2 == 0
          ? Color.srgb(red: 0.96, green: 0.96, blue: 0.98)
          : Color.srgb(red: 1.0, green: 1.0, blue: 1.0)
      )
      .id("row-\(index)")
    }
    .frame(width: .percent(1.0), height: .points(480))
    .id("million-list")
  }
}

private struct BoxListView: View {
  let model: LargeListModel

  var body: some View {
    List(
      count: 1_000_000,
      estimatedRowHeight: 32,
      overscan: 3,
      scrollOffset: model.scrollOffset
    ) { index in
      Box()
        .background(index % 2 == 0 ? .white : .srgb(red: 0.95, green: 0.95, blue: 0.97))
        .id("box-row-\(index)")
    }
    .frame(width: .percent(1.0), height: .points(480))
    .id("box-million-list")
  }
}

@Suite("SerenaUI Reactive DSL & Million-Row List")
struct SerenaUITests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("LightSwitchView renders valid PNG, flips via pointer click, and spring-animates knob")
  @AppActor
  func lightSwitchEndToEnd() async throws {
    let model = LightSwitchModel()
    let host = await SerenaAppHost.start(
      root: LightSwitchView(model: model),
      width: 400,
      height: 240,
      theme: .light
    )

    let initialStats = try await host.commitAndRender(at: 0.0, recordTrace: true)
    #expect(initialStats.instanceCount > 0)

    let initialPNG = try await host.capturePNG()
    let initialMeta = try PNGCodec.validate(initialPNG)
    #expect(initialMeta.width == 400)
    #expect(initialMeta.height == 240)

    let switchNodeBefore = try #require(host.semanticTree.node(forKey: "light-switch"))
    #expect(switchNodeBefore.role == .switchControl)
    #expect(!switchNodeBefore.states.contains(.checked))
    #expect(switchNodeBefore.value == "off")

    let knobBefore = try #require(await host.presentedNode(forKey: "light-switch.knob"))
    let switchRect = try #require(host.layoutRect(forKey: "light-switch"))
    let clickPoint = SIMD2<Float>(
      switchRect.x + switchRect.width * 0.5,
      switchRect.y + switchRect.height * 0.5
    )

    try await host.dispatch(
      .pointer(PointerEvent(position: clickPoint, button: .primary, phase: .down, timestamp: 0.2)),
      at: 0.2
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: clickPoint, button: .primary, phase: .up, timestamp: 0.21)),
      at: 0.21
    )
    #expect(model.isOn == true)

    let flipCommitStats = try await host.commitAndRender(at: 0.22, recordTrace: true)
    #expect(flipCommitStats.activeAnimations > 0)

    let switchNodeAfter = try #require(host.semanticTree.node(forKey: "light-switch"))
    #expect(switchNodeAfter.states.contains(.checked))
    #expect(switchNodeAfter.value == "on")

    let midStats = try await host.renderFrame(at: 0.30, recordTrace: true)
    #expect(midStats.activeAnimations > 0)
    let knobMid = try #require(await host.presentedNode(forKey: "light-switch.knob"))

    _ = try await host.renderFrame(at: 1.50, recordTrace: true)
    let knobSettled = try #require(await host.presentedNode(forKey: "light-switch.knob"))

    let knobBeforeX = knobBefore.rect.x + Float(knobBefore.offset.x)
    let knobMidX = knobMid.rect.x + Float(knobMid.offset.x)
    let knobSettledX = knobSettled.rect.x + Float(knobSettled.offset.x)
    #expect(knobSettledX > knobBeforeX + 15.0)
    #expect(knobMidX > knobBeforeX + 1.0)
    #expect(knobMidX < knobSettledX - 0.5)

    let afterPNG = try await host.capturePNG()
    _ = try PNGCodec.validate(afterPNG)
    #expect(afterPNG != initialPNG)

    let traceJSONL = await host.exportTraceJSONL()
    #expect(traceJSONL.contains("\"frames\"") || traceJSONL.contains("\"t\""))

    let invoked = await host.invokeSemanticAction(.press, on: "light-switch")
    #expect(invoked == true)
    #expect(model.isOn == false)
  }

  @Test("SE-0506 Observation granularity skips clean ObservedSubtree siblings")
  @AppActor
  func observationSubtreeGranularity() async throws {
    let model = SplitDashboardModel()
    let counter = EvalCounter()
    let host = await SerenaAppHost.start(
      root: SplitDashboardView(model: model, counter: counter),
      width: 320,
      height: 160
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(counter.a == 1)
    #expect(counter.b == 1)
    #expect(host.subtreeEvaluationCount == 2)
    #expect(host.evaluationCount(forSubtree: "paneA") == 1)
    #expect(host.evaluationCount(forSubtree: "paneB") == 1)
    #expect(host.needsCommit == false)

    // Mutate only property B; Subtree A must NOT re-evaluate.
    model.countB = 42
    #expect(host.needsCommit == true)

    _ = try await host.commitAndRender(at: 0.016)
    #expect(counter.a == 1)
    #expect(counter.b == 2)
    #expect(host.subtreeEvaluationCount == 3)
    #expect(host.evaluationCount(forSubtree: "paneA") == 1)
    #expect(host.evaluationCount(forSubtree: "paneB") == 2)
    #expect(host.semanticTree.node(forKey: "label-a")?.label == "A: Alpha")
    #expect(host.semanticTree.node(forKey: "label-b")?.label == "B: 42")

    // Re-committing with zero changes skips BOTH subtrees.
    _ = try await host.commitAndRender(at: 0.032)
    #expect(counter.a == 1)
    #expect(counter.b == 2)
    #expect(host.subtreeEvaluationCount == 3)

    // Mutate only property A; Subtree B must NOT re-evaluate.
    model.titleA = "Omega"
    _ = try await host.commitAndRender(at: 0.048)
    #expect(counter.a == 2)
    #expect(counter.b == 2)
    #expect(host.semanticTree.node(forKey: "label-a")?.label == "A: Omega")
  }

  @Test("1,000,000-row List realizes <= 40 rows and scrolls to row 500,000 in < 2 ms")
  @AppActor
  func millionRowList() async throws {
    let model = LargeListModel()
    let host = await SerenaAppHost.start(
      root: MillionRowListView(model: model),
      width: 400,
      height: 480
    )

    model.materializedRows.removeAll()
    _ = try await host.commitAndRender(at: 0.0)
    #expect(model.materializedRows.count <= 40)
    #expect(model.materializedRows.contains(0))
    #expect(!model.materializedRows.contains(500_000))

    let listSemantic = try #require(host.semanticTree.node(forKey: "million-list"))
    #expect(listSemantic.role == .list)
    #expect(listSemantic.setSize == 1_000_000)

    // Scroll directly to row 500,000 and verify O(1) view lowering completes in < 2 ms.
    model.materializedRows.removeAll()
    model.scrollOffset = Double(500_000) * 32.0

    #if DEBUG
      let scrollBudget = Duration.milliseconds(50)
    #else
      let scrollBudget = Duration.milliseconds(2)
    #endif

    let clock = ContinuousClock()
    let lowerStart = clock.now
    let descriptor = host.lowerDescriptor()
    let lowerDuration = lowerStart.duration(to: clock.now)
    #expect(lowerDuration < scrollBudget)
    #expect(descriptor.children.count <= 40)
    #expect(model.materializedRows.count <= 40)
    #expect(model.materializedRows.contains(500_000))
    #expect(!model.materializedRows.contains(0))

    // Also prove full lowering + LayoutStore + SemanticTree + SceneCommit stays within budget
    // for a 1,000,000-row List scrolling to row 500,000.
    let layoutModel = LargeListModel()
    let layoutHost = await SerenaAppHost.start(
      root: BoxListView(model: layoutModel),
      width: 400,
      height: 480
    )
    _ = layoutHost.buildSceneCommit(at: 0.0)
    layoutModel.scrollOffset = Double(500_000) * 32.0
    let commitStart = clock.now
    _ = layoutHost.buildSceneCommit(at: 0.016)
    let commitDuration = commitStart.duration(to: clock.now)
    #expect(commitDuration < scrollBudget)

    // Commit and render the text-bearing 1M-row list at row 500,000 and verify crisp output.
    model.materializedRows.removeAll()
    _ = try await host.commitAndRender(at: 0.016)
    #expect(model.materializedRows.count <= 40)
    #expect(model.materializedRows.contains(500_000))

    let row500k = try #require(host.semanticTree.node(forKey: "row-500000"))
    #expect(row500k.role == .listItem)
    #expect(row500k.setIndex == 500_000)
    #expect(row500k.setSize == 1_000_000)
    #expect(abs(row500k.bounds.y) < 0.5)
    #expect(abs(row500k.bounds.height - 32.0) < 0.5)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 400)
    #expect(meta.height == 480)
  }
}
