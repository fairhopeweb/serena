import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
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

  static func findFirstLoopNode(_ node: NodeDescriptor) -> NodeDescriptor? {
    if !node.loopSpecs.isEmpty { return node }
    for child in node.children {
      if let found = findFirstLoopNode(child) { return found }
    }
    return nil
  }

  static func collectLoopSpecs(_ node: NodeDescriptor) -> [LoopSpec] {
    var result = node.loopSpecs
    for child in node.children {
      result.append(contentsOf: collectLoopSpecs(child))
    }
    return result
  }
}

// MARK: - Tests

@Suite("Phase 23A Declarative Picker, ProgressView, & Environment Layout Invariants")
struct Phase23PickerAndProgressTests {
  init() { ensureTestGPUBackendRegistered() }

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

    // Indeterminate ProgressView registers render-thread LoopSpecs with zero Task.sleep tasks
    // and animates deterministically on @RenderActor with zero view re-evaluations.
    #expect(host.activeLifecycleTaskCount == 0)
    let spinDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-circ-ind"))
    let spinLoopNode = try #require(P23BHelpers.findFirstLoopNode(spinDesc))
    #expect(spinLoopNode.loopSpecs.contains(where: { $0.property == .opacity }))

    let linIndDescBefore = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-lin-ind"))
    let linLoopNode = try #require(P23BHelpers.findFirstLoopNode(linIndDescBefore))
    #expect(linLoopNode.loopSpecs.contains(where: { $0.property == .offsetX }))
    #expect(linLoopNode.loopSpecs.contains(where: { $0.property == .opacity }))

    #expect(await host.hasActiveAnimations)
    let evalsBefore = host.subtreeEvaluationCount
    let spinOp0 = try #require(
      await host.session.pipeline.presentedNode(for: spinLoopNode.id)
    ).opacity
    let linOffset0 = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    ).offset.x
    _ = try await host.renderFrame(at: 0.7)
    let spinOpMid = try #require(
      await host.session.pipeline.presentedNode(for: spinLoopNode.id)
    ).opacity
    _ = try await host.renderFrame(at: 1.0)
    let linOffsetMid = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    ).offset.x
    #expect(abs(spinOp0 - 0.45) < 0.05 && abs(spinOpMid - 1.0) < 0.05)
    #expect(abs(linOffset0) < 0.5 && abs(linOffsetMid - 104.0) < 1.0)
    #expect(host.subtreeEvaluationCount == evalsBefore)

    // Unmounting indeterminate circular ProgressView removes its loop while keeping linear active.
    model.showSpinner = false
    _ = try await host.commitAndRender(at: 1.1)
    #expect(host.activeLifecycleTaskCount == 0)
    #expect(await host.hasActiveAnimations)

    // reducedMotion registers zero loops and holds indeterminate indicators static at rest.
    model.reducedMotion = true
    _ = try await host.commitAndRender(at: 1.2)
    #expect(host.activeLifecycleTaskCount == 0)
    #expect(await !host.hasActiveAnimations)
    let linIndDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-lin-ind"))
    #expect(P23BHelpers.collectLoopSpecs(linIndDesc).isEmpty)
    let linPresented = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    )
    #expect(abs(linPresented.opacity - 1.0) < 1e-4)
    #expect(abs(linPresented.offset.x) < 1e-4)
  }

  @Test("Releasing SerenaAppHost deallocates host cleanly with zero indeterminate polling tasks")
  @AppActor
  func indeterminateProgressViewCancelsOnHostDeinit() async throws {
    weak var weakHost: SerenaAppHost<ProgressStylesView>?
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
      #expect(host.activeLifecycleTaskCount == 0)
      let spinDesc = try #require(P23BHelpers.find(host.lowerDescriptor(), key: "pv-circ-ind"))
      #expect(!P23BHelpers.collectLoopSpecs(spinDesc).isEmpty)
      #expect(await host.hasActiveAnimations)
    }
    #expect(weakHost == nil)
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
