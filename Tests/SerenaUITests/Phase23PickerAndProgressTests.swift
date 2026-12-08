import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Fixtures

private enum Flavor: String, Hashable, Sendable, CaseIterable {
  case vanilla = "Vanilla"
  case chocolate = "Chocolate"
  case strawberry = "Strawberry"
  case mint = "Mint"
}

private struct CustomPickerStyle: PickerStyle, Equatable {
  func makeBody(configuration: PickerStyleConfiguration) -> some View {
    HStack(spacing: 4) {
      ForEach(Array(configuration.options.enumerated()), id: \.offset) { pair in
        Button("CUSTOM:\(pair.element.textLabel)") {
          pair.element.select()
        }
        .id("custom-pick-\(pair.offset)")
      }
    }
  }
}

private struct CustomProgressStyle: ProgressViewStyle, Equatable {
  func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    let pct = configuration.fractionCompleted.map { Int(($0 * 100.0).rounded()) } ?? -1
    HStack(spacing: 4) {
      Text("PCT:\(pct)").id("custom-prog-text")
      if let label = configuration.label { label }
    }
  }
}

@AppActor
@Observable
private final class PickerAndProgressModel {
  var flavor: Flavor = .vanilla
  var optionalFlavor: Flavor? = nil
  var showMint = false
  var progress: Double = 0.65
  var floatProgress: Float = 0.4
  var showSpinner = true
  var reducedMotion = false
  var buttonStyleVariant = 0
}

private struct DeclarativePickersView: View {
  @Bindable var model: PickerAndProgressModel

  var body: some View {
    let dynamicFlavors: [Flavor] = model.showMint ? [.strawberry, .mint] : [.strawberry]
    return VStack(alignment: .leading, spacing: 8) {
      Picker("Segmented", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Chocolate").disabled(true).tag(Flavor.chocolate)
        ForEach(dynamicFlavors, id: \.self) { f in
          Text(f.rawValue).tag(f)
        }
      }
      .pickerStyle(.segmented)
      .id("p-seg")

      Picker("Radio", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Chocolate").tag(Flavor.chocolate).disabled(true)
        Text("Strawberry").tag(Flavor.strawberry)
      }
      .pickerStyle(.radioGroup)
      .id("p-radio")

      Picker("Tabs", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Strawberry").tag(Flavor.strawberry)
      }
      .pickerStyle(.tabs)
      .id("p-tabs")

      Picker("Inline", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Strawberry").tag(Flavor.strawberry)
      }
      .pickerStyle(.inline)
      .id("p-inline")

      Picker("AutoMenu", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Strawberry").tag(Flavor.strawberry)
      }
      .pickerStyle(.automatic)
      .id("p-auto")

      Picker(selection: $model.optionalFlavor) {
        Text("None").tag(Flavor?.none)
        Text("Vanilla").tag(Flavor.vanilla)
      } label: {
        Text("Optional Flavor")
      }
      .pickerStyle(.segmented)
      .id("p-opt")

      Picker("Custom", selection: $model.flavor) {
        Text("Vanilla").tag(Flavor.vanilla)
        Text("Strawberry").tag(Flavor.strawberry)
      }
      .pickerStyle(CustomPickerStyle())
      .id("p-custom")
    }
    .padding(10)
  }
}

private struct ProgressStylesView: View {
  @Bindable var model: PickerAndProgressModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ProgressView("Upload", value: model.progress, total: 1.0)
        .progressViewStyle(.linear)
        .id("pv-lin-det")
      ProgressView("Ring", value: model.progress, total: 1.0)
        .progressViewStyle(.circular)
        .id("pv-circ-det")
      ProgressView(value: model.floatProgress)
        .id("pv-float")
      ProgressView(value: Double?.none)
        .progressViewStyle(.linear)
        .id("pv-lin-ind")
      if model.showSpinner {
        ProgressView("Spinning")
          .id("pv-circ-ind")
      }
      ProgressView("CustomProg", value: model.progress, total: 1.0)
        .progressViewStyle(CustomProgressStyle())
        .id("pv-custom")
    }
    .padding(10)
    .environment(\.reducedMotion, model.reducedMotion)
  }
}

private struct StyleDependencySubtreeView: View {
  @Bindable var model: PickerAndProgressModel

  var body: some View {
    let style: AnyButtonStyle =
      model.buttonStyleVariant == 0 ? AnyButtonStyle(.bordered) : AnyButtonStyle(.plain)
    VStack(spacing: 8) {
      ObservedSubtree(id: "style-reader") {
        Button("Styled") {}.id("dep-btn")
      }
      .environment(\.buttonStyle, style)
      ObservedSubtree(id: "style-unrelated") {
        Text("Static").id("static-txt")
      }
      .environment(\.buttonStyle, style)
    }
  }
}

private enum P23BHelpers {
  static func find(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children {
      if let hit = Self.find(child, key: key) { return hit }
    }
    return nil
  }

  static func findFirstLiveOpacity(_ node: NodeDescriptor) -> Live<Float>? {
    if let live = node.visual.liveOpacity { return live }
    for child in node.children {
      if let found = findFirstLiveOpacity(child) { return found }
    }
    return nil
  }

  static func findFirstLiveOffset(_ node: NodeDescriptor) -> Live<SIMD2<Float>>? {
    if let live = node.visual.liveOffset { return live }
    for child in node.children {
      if let found = findFirstLiveOffset(child) { return found }
    }
    return nil
  }
}

// MARK: - Tests

@Suite("Phase 23A Declarative Picker, ProgressView, & Environment Layout Invariants")
struct Phase23PickerAndProgressTests {
  @Test("Declarative Picker + .tag(_:) supports ForEach, optional tags, & all 6 styles")
  @AppActor
  func declarativePickerTagsAndBuiltInStyles() async throws {
    let model = PickerAndProgressModel()
    let host = await SerenaAppHost.start(
      root: DeclarativePickersView(model: model),
      width: 380,
      height: 620,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    let seg = try #require(host.semanticTree.node(forKey: "p-seg"))
    let segTabs = seg.children.compactMap { host.semanticTree.node(for: $0) }
    #expect(segTabs.map(\.label) == ["Vanilla", "Chocolate", "Strawberry"])
    #expect(segTabs[1].states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.focus, on: segTabs[0].id))
    try await host.dispatch(.key(KeyEvent(code: .arrowRight, timestamp: 0.05)), at: 0.05)
    #expect(model.flavor == .strawberry)

    model.showMint = true
    _ = try await host.commitAndRender(at: 0.1)
    let segUpdated = try #require(host.semanticTree.node(forKey: "p-seg"))
    let segLabelsUpdated = segUpdated.children.compactMap { host.semanticTree.node(for: $0)?.label }
    #expect(segLabelsUpdated == ["Vanilla", "Chocolate", "Strawberry", "Mint"])

    let radio = try #require(host.semanticTree.node(forKey: "p-radio"))
    let radios = radio.children.compactMap { host.semanticTree.node(for: $0) }.filter {
      $0.role == .radio
    }
    #expect(radios.count == 3 && radios[1].states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.press, on: radios[0].id) && model.flavor == .vanilla)

    let tabs = try #require(host.semanticTree.node(forKey: "p-tabs"))
    #expect(tabs.role == .tabList)
    let strawTab = try #require(
      tabs.children.compactMap { host.semanticTree.node(for: $0) }.first {
        $0.label == "Strawberry"
      }
    )
    #expect(await host.invokeSemanticAction(.press, on: strawTab.id) && model.flavor == .strawberry)

    let inline = try #require(host.semanticTree.node(forKey: "p-inline"))
    #expect(inline.role == .list)
    let vanInline = try #require(
      inline.children.compactMap { host.semanticTree.node(for: $0) }.first { $0.label == "Vanilla" }
    )
    #expect(await host.invokeSemanticAction(.press, on: vanInline.id) && model.flavor == .vanilla)
  }

  @Test("Declarative Picker .automatic menu, optional tag bridging, & custom PickerStyle")
  @AppActor
  func declarativePickerMenuOptionalAndCustom() async throws {
    let model = PickerAndProgressModel()
    let host = await SerenaAppHost.start(
      root: DeclarativePickersView(model: model),
      width: 380,
      height: 620,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(host.semanticTree.node(forKey: "p-auto.menu") == nil)
    #expect(await host.invokeSemanticAction(.press, on: "p-auto"))
    _ = try await host.commitAndRender(at: 0.15)
    let menu = try #require(host.semanticTree.node(forKey: "p-auto.menu"))
    let menuStraw = try #require(
      menu.children.compactMap { host.semanticTree.node(for: $0) }.first {
        $0.label == "Strawberry"
      }
    )
    #expect(await host.invokeSemanticAction(.press, on: menuStraw.id))
    #expect(model.flavor == .strawberry)

    let optSeg = try #require(host.semanticTree.node(forKey: "p-opt"))
    #expect(optSeg.label == "Optional Flavor")
    let optVan = try #require(
      optSeg.children.compactMap { host.semanticTree.node(for: $0) }.first { $0.label == "Vanilla" }
    )
    #expect(await host.invokeSemanticAction(.press, on: optVan.id))
    #expect(model.optionalFlavor == .vanilla)

    #expect(await host.invokeSemanticAction(.press, on: "custom-pick-0"))
    #expect(model.flavor == .vanilla)
  }

  @Test("ProgressView supports linear, circular GPU ring, indeterminate pulse, & custom style")
  @AppActor
  func progressViewStylesAndOffActorAnimation() async throws {
    let model = PickerAndProgressModel()
    let host = await SerenaAppHost.start(
      root: ProgressStylesView(model: model),
      width: 340,
      height: 420,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(host.semanticTree.node(forKey: "pv-lin-det")?.value == "65%")
    #expect(host.semanticTree.node(forKey: "pv-circ-det")?.value == "65%")
    #expect(host.semanticTree.node(forKey: "pv-float")?.value == "40%")
    #expect(host.semanticTree.node(forKey: "pv-lin-ind")?.value == "indeterminate")
    #expect(host.semanticTree.node(forKey: "pv-circ-ind")?.value == "indeterminate")
    #expect(host.semanticTree.node(forKey: "custom-prog-text")?.label == "PCT:65")

    // Determinate circular ProgressView renders GPU ring (1 circle track + arc line segments).
    let circDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-circ-det"))
    let ringPrims = circDesc.children[0].visual.canvasPrimitives
    #expect(ringPrims.count > 2)
    if case .circle = ringPrims[0] {
      // Verified background track circle primitive.
    } else {
      Issue.record("Expected leading .circle track primitive for circular determinate ProgressView")
    }

    // Indeterminate ProgressView animates Live<Float> off-@AppActor with zero view re-evaluations.
    let spinDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-circ-ind"))
    let pulseLive = try #require(P23BHelpers.findFirstLiveOpacity(spinDesc))
    let evalsBefore = host.subtreeEvaluationCount
    let initialVersion = pulseLive.version
    for _ in 0..<20 {
      if pulseLive.version > initialVersion { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(pulseLive.version > initialVersion)
    #expect(host.subtreeEvaluationCount == evalsBefore)

    // Unmounting indeterminate ProgressView cancels its pulse task cleanly.
    model.showSpinner = false
    _ = try await host.commitAndRender(at: 0.1)
    let tasksAfterUnmount = host.lifecycleTaskStore.activeTaskCount
    // Only pv-lin-ind remains active.
    #expect(tasksAfterUnmount == 1)

    // reducedMotion resets Live values synchronously and cancels the sweep task cleanly.
    model.reducedMotion = true
    _ = try await host.commitAndRender(at: 0.15)
    for _ in 0..<100 {
      if host.activeLifecycleTaskCount == 0 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(host.activeLifecycleTaskCount == 0)
    let linIndDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-lin-ind"))
    let linLive = try #require(P23BHelpers.findFirstLiveOpacity(linIndDesc))
    let linOffset = try #require(P23BHelpers.findFirstLiveOffset(linIndDesc))
    #expect(abs(linLive.value - 1.0) < 1e-4)
    #expect(linOffset.value == .zero)
  }

  @Test("Releasing SerenaAppHost deallocates host and cancels indeterminate ProgressView task")
  @AppActor
  func indeterminateProgressViewCancelsOnHostDeinit() async throws {
    weak var weakHost: SerenaAppHost<ProgressStylesView>?
    let capturedLive: Live<Float>
    do {
      let model = PickerAndProgressModel()
      let host = await SerenaAppHost.start(
        root: ProgressStylesView(model: model),
        width: 240,
        height: 240,
        theme: .light
      )
      weakHost = host
      _ = try await host.commitAndRender(at: 0.0)
      let spinDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-circ-ind"))
      let live = try #require(P23BHelpers.findFirstLiveOpacity(spinDesc))
      let v0 = live.version
      for _ in 0..<25 {
        if live.version > v0 { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(live.version > v0)
      capturedLive = live
    }
    #expect(weakHost == nil)
    // Allow any in-flight sleep wakeup to observe cancellation, then verify updates cease.
    try await Task.sleep(for: .milliseconds(25))
    let settledVersion = capturedLive.version
    try await Task.sleep(for: .milliseconds(50))
    #expect(capturedLive.version == settledVersion)
  }

  @Test(
    "EnvironmentValues is 1 word, EnvironmentDependency <= 32B, & styles invalidate selectively")
  @AppActor
  func environmentMemoryLayoutAndSelectiveStyleInvalidation() async throws {
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)

    let model = PickerAndProgressModel()
    let host = await SerenaAppHost.start(
      root: StyleDependencySubtreeView(model: model),
      width: 240,
      height: 160,
      theme: .light
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "style-reader") == 1)
    #expect(host.evaluationCount(forSubtree: "style-unrelated") == 1)

    // Mutating buttonStyle invalidates only the subtree that reads buttonStyle.
    model.buttonStyleVariant = 1
    _ = try await host.commitAndRender(at: 0.05)
    #expect(host.evaluationCount(forSubtree: "style-reader") == 2)
    #expect(host.evaluationCount(forSubtree: "style-unrelated") == 1)
  }
}
