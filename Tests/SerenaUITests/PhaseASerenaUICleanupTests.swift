import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - State Binding Cache & DirectStateBindable Fixtures

@AppActor @Observable private final class CacheProbeModel {
  var tick: Int = 0
  var showBranchA: Bool = true
}

private struct StatelessCompositeProbeView: View {
  let title: String
  let count: Int
  let optionalNote: String?
  @Environment(\.theme) private var theme

  var body: some View {
    Text("\(title)-\(count)-\(optionalNote ?? "nil")")
      .foregroundStyle(theme.palette.foreground)
      .id("stateless-probe-text")
  }
}

private struct StatelessCacheRootView: View {
  let model: CacheProbeModel
  var body: some View {
    StatelessCompositeProbeView(
      title: "tick",
      count: model.tick,
      optionalNote: model.tick.isMultiple(of: 2) ? "even" : nil
    )
  }
}

private enum ProbeFocusField: Hashable, Sendable { case first, second }

private struct MultiSlotStatefulView: View {
  let header: String
  @State private var primaryCount = 10
  let separator: String
  @FocusState private var focusedField: ProbeFocusField?
  @Namespace private var animNS
  @State private var secondaryLabel = "alpha"

  var body: some View {
    VStack(spacing: 4) {
      Text("\(header)\(separator)\(primaryCount)|\(secondaryLabel)|\(animNS.rawValue)")
        .id("multi-slot-summary")
      Button("IncPrimary") { primaryCount += 1 }.id("inc-primary-btn")
      Button("FlipSecondary") { secondaryLabel = (secondaryLabel == "alpha") ? "beta" : "alpha" }
        .id("flip-secondary-btn")
      Button("FocusSecond") { focusedField = .second }.id("focus-second-btn")
      Text(focusedField == .second ? "focused:second" : "focused:other").id("focus-state-label")
    }
  }
}

private struct MultiSlotBranchRootView: View {
  let model: CacheProbeModel
  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("branch-tick")
      if model.showBranchA {
        MultiSlotStatefulView(header: "A", separator: ":")
      } else {
        MultiSlotStatefulView(header: "B", separator: ":")
      }
    }
  }
}

private struct DirectBindableHostView: View {
  let model: CacheProbeModel
  var body: some View {
    VStack(spacing: 4) {
      Text("direct:\(model.tick)").id("direct-tick")
      DisclosureGroup("Details") { Text("InnerContent").id("disclosure-inner") }
        .id("direct-disclosure")
    }
  }
}

// MARK: - ProgressView Render Loop Fixtures

@AppActor @Observable private final class ProgressLoopModel {
  var reducedMotion: Bool = false
  var explicitPhase: Float? = nil
}

private struct ProgressLoopSceneView: View {
  let model: ProgressLoopModel
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ProgressView(phase: model.explicitPhase).progressViewStyle(.circular).id("circ-progress")
      ProgressView(phase: model.explicitPhase).progressViewStyle(.linear).id("lin-progress")
    }
    .environment(\.reducedMotion, model.reducedMotion)
  }
}

// MARK: - Environment Object Isolation Fixtures

@Observable private final class NonSendableWorkspaceModel {
  var label: String
  var revision: Int = 0
  init(label: String) { self.label = label }
}

private struct NestedEnvObjectLeaf: View {
  let idKey: String
  @Environment(NonSendableWorkspaceModel.self) private var requiredModel
  @Environment(NonSendableWorkspaceModel?.self) private var optionalModel

  var body: some View {
    Text("\(requiredModel.label)#\(requiredModel.revision)|\(optionalModel?.label ?? "nil")")
      .id(idKey)
  }
}

private struct NestedEnvObjectRoot: View {
  let outer: NonSendableWorkspaceModel
  let inner: NonSendableWorkspaceModel
  var body: some View {
    VStack(spacing: 4) {
      NestedEnvObjectLeaf(idKey: "outer-obj-leaf")
      NestedEnvObjectLeaf(idKey: "inner-obj-leaf").environment(inner)
      NestedEnvObjectLeaf(idKey: "restored-obj-leaf")
    }
    .environment(outer)
  }
}

private enum LoopDescriptorProbe {
  static func find(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
    if node.key == key { return node }
    for child in node.children { if let hit = find(child, key: key) { return hit } }
    return nil
  }

  static func firstLoopNode(in node: NodeDescriptor) -> NodeDescriptor? {
    if !node.loopSpecs.isEmpty { return node }
    for child in node.children { if let hit = firstLoopNode(in: child) { return hit } }
    return nil
  }

  static func allLoopSpecs(in node: NodeDescriptor) -> [LoopSpec] {
    var specs = node.loopSpecs
    for child in node.children { specs.append(contentsOf: allLoopSpecs(in: child)) }
    return specs
  }
}

// MARK: - Enum & CustomReflectable State Binding Fixtures

@AppActor @Observable private final class DynamicMirrorProbeModel {
  var isActive: Bool = false
  var tick: Int = 0
}

private enum EnumStateRouteView: View {
  case idle
  case active(State<Int>)

  var body: some View {
    switch self {
    case .idle:
      Text("route:idle").id("enum-route-label")
    case .active(let countState):
      VStack(spacing: 4) {
        Text("route:active:\(countState.wrappedValue)").id("enum-route-label")
        Button("BumpEnum") { countState.wrappedValue += 1 }.id("enum-bump-btn")
      }
    }
  }
}

private struct EnumStateRootView: View {
  let model: DynamicMirrorProbeModel

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("enum-tick")
      model.isActive ? EnumStateRouteView.active(State(wrappedValue: 5)) : EnumStateRouteView.idle
    }
  }
}

private struct CustomReflectableStateView: View, CustomReflectable {
  let exposeState: Bool
  @State private var hits = 1

  var customMirror: Mirror {
    if exposeState {
      return Mirror(self, children: ["hits": _hits])
    }
    return Mirror(self, children: EmptyCollection())
  }

  var body: some View {
    VStack(spacing: 4) {
      Text("custom:\(hits)").id("custom-reflect-label")
      Button("BumpCustom") { hits += 1 }.id("custom-reflect-btn")
    }
  }
}

private struct CustomReflectableRootView: View {
  let model: DynamicMirrorProbeModel

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("custom-reflect-tick")
      CustomReflectableStateView(exposeState: model.isActive)
    }
  }
}

// MARK: - State Binding, Render Loop, & Environment Isolation Suite

@Suite("State Binding Cache, ProgressView Render Loops, & Environment Isolation")
struct PhaseASerenaUICleanupTests {
  @Test("Stateless composite views bypass Mirror after first-commit classification")
  @AppActor
  func statelessCompositeViewsBypassMirrorAfterFirstCommit() async throws {
    let model = CacheProbeModel()
    let host = await SerenaAppHost.start(
      root: StatelessCacheRootView(model: model),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    #expect(ViewStateBindingCache.cachedKind(for: StatelessCacheRootView.self) == .stateless)
    #expect(ViewStateBindingCache.cachedKind(for: StatelessCompositeProbeView.self) == .stateless)
    #expect(host.semanticTree.node(forKey: "stateless-probe-text")?.label == "tick-0-even")
    #expect(ViewStateBindingCache.mirrorInvocationCount(for: StatelessCacheRootView.self) == 1)
    #expect(
      ViewStateBindingCache.mirrorInvocationCount(for: StatelessCompositeProbeView.self) == 1
    )

    for step in 1...5 {
      model.tick = step
      _ = await host.commit(at: Double(step) * 0.016)
      _ = host.lowerDescriptor()
    }
    #expect(ViewStateBindingCache.mirrorInvocationCount(for: StatelessCacheRootView.self) == 1)
    #expect(
      ViewStateBindingCache.mirrorInvocationCount(for: StatelessCompositeProbeView.self) == 1
    )
    #expect(host.semanticTree.node(forKey: "stateless-probe-text")?.label == "tick-5-nil")
  }

  @Test("Built-in DirectStateBindable views bind state with zero Mirror calls")
  @AppActor
  func directStateBindableBuiltInsAvoidMirror() async throws {
    let model = CacheProbeModel()
    let host = await SerenaAppHost.start(
      root: DirectBindableHostView(model: model),
      width: 260,
      height: 160
    )

    _ = await host.commit(at: 0.0)
    #expect(ViewStateBindingCache.cachedKind(for: DisclosureGroup<Text, Text>.self) == .direct)
    #expect(ViewStateBindingCache.mirrorInvocationCount(for: DisclosureGroup<Text, Text>.self) == 0)

    // Toggle DisclosureGroup internal @State and rebuild parent multiple times.
    let toggleNode = try #require(
      host.semanticTree.nodes.values.first { $0.role == .button && $0.label == "Details" }
    )
    #expect(await host.invokeSemanticAction(.press, on: toggleNode.id))
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "disclosure-inner")?.label == "InnerContent")

    model.tick = 1
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "disclosure-inner")?.label == "InnerContent")
    #expect(ViewStateBindingCache.mirrorInvocationCount(for: DisclosureGroup<Text, Text>.self) == 0)
  }

  @Test("Stateful user views preserve slot identity across commits, branches, and read-only passes")
  @AppActor
  func statefulUserViewPreservesSlotIdentityAndReadOnlyPasses() async throws {
    let model = CacheProbeModel()
    let host = await SerenaAppHost.start(
      root: MultiSlotBranchRootView(model: model),
      width: 300,
      height: 200
    )

    _ = await host.commit(at: 0.0)
    let initialSummary = try #require(host.semanticTree.node(forKey: "multi-slot-summary")?.label)
    #expect(initialSummary.hasPrefix("A:10|alpha|"))

    #expect(await host.invokeSemanticAction(.press, on: "inc-primary-btn"))
    #expect(await host.invokeSemanticAction(.press, on: "flip-secondary-btn"))
    #expect(await host.invokeSemanticAction(.press, on: "focus-second-btn"))
    _ = await host.commit(at: 0.016)

    let updatedSummary = try #require(host.semanticTree.node(forKey: "multi-slot-summary")?.label)
    #expect(updatedSummary.hasPrefix("A:11|beta|"))
    #expect(host.semanticTree.node(forKey: "focus-state-label")?.label == "focused:second")

    // Read-only lowering pass observes committed slots without mutating or pruning state.
    _ = host.lowerDescriptor()
    model.tick = 1
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "multi-slot-summary")?.label == updatedSummary)

    // Switching conditional branches prunes branch A state and allocates fresh branch B slots.
    model.showBranchA = false
    _ = await host.commit(at: 0.048)
    let branchBSummary = try #require(host.semanticTree.node(forKey: "multi-slot-summary")?.label)
    #expect(branchBSummary.hasPrefix("B:10|alpha|"))
    #expect(host.semanticTree.node(forKey: "focus-state-label")?.label == "focused:other")

    // Switching back to branch A starts cleanly at initial defaults.
    model.showBranchA = true
    _ = await host.commit(at: 0.064)
    let remountedA = try #require(host.semanticTree.node(forKey: "multi-slot-summary")?.label)
    #expect(remountedA.hasPrefix("A:10|alpha|"))
  }

  @Test("Enum and CustomReflectable views bind @State dynamically across case transitions")
  @AppActor
  func enumAndCustomReflectableViewsBindStateDynamically() async throws {
    let enumModel = DynamicMirrorProbeModel()
    let enumHost = await SerenaAppHost.start(
      root: EnumStateRootView(model: enumModel),
      width: 240,
      height: 140
    )

    // First commit renders payloadless `.idle`; cache must stay dynamic, never `.stateless`.
    _ = await enumHost.commit(at: 0.0)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:idle")
    #expect(
      ViewStateBindingCache.cachedKind(for: EnumStateRouteView.self)
        == .reflective(bindableIndices: nil)
    )

    // Transition to `.active(State<Int>)` and verify @State binds and persists across rebuilds.
    enumModel.isActive = true
    _ = await enumHost.commit(at: 0.016)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:active:5")
    #expect(await enumHost.invokeSemanticAction(.press, on: "enum-bump-btn"))
    _ = await enumHost.commit(at: 0.032)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:active:6")

    enumModel.tick = 1
    _ = await enumHost.commit(at: 0.048)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:active:6")

    // Transition back to `.idle` (pruning state) and again to `.active` (resets to default 5).
    enumModel.isActive = false
    _ = await enumHost.commit(at: 0.064)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:idle")
    enumModel.isActive = true
    _ = await enumHost.commit(at: 0.080)
    #expect(enumHost.semanticTree.node(forKey: "enum-route-label")?.label == "route:active:5")

    // CustomReflectable view exposing empty mirror first must still bind @State once exposed.
    let customModel = DynamicMirrorProbeModel()
    let customHost = await SerenaAppHost.start(
      root: CustomReflectableRootView(model: customModel),
      width: 240,
      height: 140
    )
    _ = await customHost.commit(at: 0.0)
    #expect(
      ViewStateBindingCache.cachedKind(for: CustomReflectableStateView.self)
        == .reflective(bindableIndices: nil)
    )

    customModel.isActive = true
    _ = await customHost.commit(at: 0.016)
    #expect(await customHost.invokeSemanticAction(.press, on: "custom-reflect-btn"))
    _ = await customHost.commit(at: 0.032)
    #expect(customHost.semanticTree.node(forKey: "custom-reflect-label")?.label == "custom:2")
    customModel.tick = 1
    _ = await customHost.commit(at: 0.048)
    #expect(customHost.semanticTree.node(forKey: "custom-reflect-label")?.label == "custom:2")
  }

  @Test("Indeterminate ProgressView steps deterministically via LoopSpec + VirtualClock")
  @AppActor
  func indeterminateProgressViewLoopSpecAndVirtualClock() async throws {
    let clock = VirtualClock()
    let model = ProgressLoopModel()
    let host = await SerenaAppHost.start(
      root: ProgressLoopSceneView(model: model),
      width: 280,
      height: 160,
      clock: clock
    )

    _ = try await host.commitAndRender()
    #expect(host.activeLifecycleTaskCount == 0)
    #expect(await host.hasActiveAnimations)

    let rootDesc = host.lowerDescriptor()
    let circDesc = try #require(LoopDescriptorProbe.find(rootDesc, key: "circ-progress"))
    let linDesc = try #require(LoopDescriptorProbe.find(rootDesc, key: "lin-progress"))
    let circLoopNode = try #require(LoopDescriptorProbe.firstLoopNode(in: circDesc))
    let linLoopNode = try #require(LoopDescriptorProbe.firstLoopNode(in: linDesc))

    #expect(circLoopNode.loopSpecs.map(\.property) == [.opacity])
    #expect(Set(linLoopNode.loopSpecs.map(\.property)) == [.offsetX, .opacity])

    let evalsBefore = host.subtreeEvaluationCount
    let circOpAt0 = try #require(
      await host.session.pipeline.presentedNode(for: circLoopNode.id)
    ).opacity
    let linOffsetAt0 = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    ).offset.x
    #expect(abs(circOpAt0 - 0.45) < 0.05)
    #expect(abs(linOffsetAt0) < 0.5)

    // Advance VirtualClock to peak of circular pulse (duration 1.4s -> peak at 0.7s).
    clock.advance(by: .milliseconds(700))
    _ = try await host.renderFrame(at: clock.now.seconds)
    let circOpAtPeak = try #require(
      await host.session.pipeline.presentedNode(for: circLoopNode.id)
    ).opacity
    #expect(abs(circOpAtPeak - 1.0) < 0.05)

    // Advance VirtualClock to peak of linear sweep (duration 2.0s -> peak at 1.0s).
    clock.advance(by: .milliseconds(300))
    _ = try await host.renderFrame(at: clock.now.seconds)
    let linNodeAtPeak = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    )
    #expect(abs(linNodeAtPeak.offset.x - 104.0) < 1.0)
    #expect(abs(linNodeAtPeak.opacity - 1.0) < 0.05)
    #expect(host.subtreeEvaluationCount == evalsBefore)

    // reducedMotion disables all LoopSpec attachments and renders static at rest.
    model.reducedMotion = true
    _ = try await host.commitAndRender()
    #expect(host.activeLifecycleTaskCount == 0)
    #expect(await !host.hasActiveAnimations)
    let reducedDesc = host.lowerDescriptor()
    let reducedCirc = try #require(LoopDescriptorProbe.find(reducedDesc, key: "circ-progress"))
    let reducedLin = try #require(LoopDescriptorProbe.find(reducedDesc, key: "lin-progress"))
    #expect(LoopDescriptorProbe.allLoopSpecs(in: reducedCirc).isEmpty)
    #expect(LoopDescriptorProbe.allLoopSpecs(in: reducedLin).isEmpty)
    let staticCirc = try #require(
      await host.session.pipeline.presentedNode(for: circLoopNode.id)
    )
    let staticLin = try #require(
      await host.session.pipeline.presentedNode(for: linLoopNode.id)
    )
    #expect(abs(staticCirc.opacity - 1.0) < 1e-4)
    #expect(abs(staticLin.opacity - 1.0) < 1e-4)
    #expect(abs(staticLin.offset.x) < 1e-4)

    // Explicit phase also registers zero loops even when reducedMotion is false.
    model.reducedMotion = false
    model.explicitPhase = 0.25
    _ = try await host.commitAndRender()
    #expect(await !host.hasActiveAnimations)
    let phasedDesc = host.lowerDescriptor()
    #expect(LoopDescriptorProbe.allLoopSpecs(in: phasedDesc).isEmpty)
  }

  @Test(
    "EnvironmentValues stays 8 bytes and isolates non-Sendable @Observable objects to @AppActor"
  )
  @AppActor
  func environmentValuesSoundnessAndNestedScopeIsolation() async throws {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)

    let outer = NonSendableWorkspaceModel(label: "Outer")
    let replacement = NonSendableWorkspaceModel(label: "Replaced")
    let inner = NonSendableWorkspaceModel(label: "Inner")

    // Direct @AppActor subscript round-trip, overwrite, copy-on-write, and nil removal.
    var envA = EnvironmentValues()
    #expect(envA[NonSendableWorkspaceModel.self] == nil)
    envA[NonSendableWorkspaceModel.self] = outer
    #expect(envA[NonSendableWorkspaceModel.self] === outer)

    var envB = envA
    #expect(envA == envB)
    envB[NonSendableWorkspaceModel.self] = replacement
    #expect(envA != envB)
    #expect(envA[NonSendableWorkspaceModel.self] === outer)
    #expect(envB[NonSendableWorkspaceModel.self] === replacement)

    // EnvironmentValues remains Sendable for cross-actor equality/config transport without
    // exposing raw non-Sendable object references off @AppActor.
    let snapshotA = envA
    let snapshotB = envB
    let crossActorEqual = await Task.detached { snapshotA == snapshotB }.value
    let crossActorSelfEqual = await Task.detached { snapshotA == snapshotA }.value
    #expect(!crossActorEqual)
    #expect(crossActorSelfEqual)

    envB[NonSendableWorkspaceModel.self] = nil
    #expect(envB[NonSendableWorkspaceModel.self] == nil)

    // Nested .environment(model) scoping isolates inner override and restores outer cleanly.
    let host = await SerenaAppHost.start(
      root: NestedEnvObjectRoot(outer: outer, inner: inner),
      width: 300,
      height: 160
    )
    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "outer-obj-leaf")?.label == "Outer#0|Outer")
    #expect(host.semanticTree.node(forKey: "inner-obj-leaf")?.label == "Inner#0|Inner")
    #expect(host.semanticTree.node(forKey: "restored-obj-leaf")?.label == "Outer#0|Outer")

    outer.revision = 2
    inner.revision = 5
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "outer-obj-leaf")?.label == "Outer#2|Outer")
    #expect(host.semanticTree.node(forKey: "inner-obj-leaf")?.label == "Inner#5|Inner")
    #expect(host.semanticTree.node(forKey: "restored-obj-leaf")?.label == "Outer#2|Outer")

    // WebViewScriptMessageBox is plain Sendable and invokes its @AppActor handler cleanly.
    var received: [String] = []
    let box = WebViewScriptMessageBox { msg in received.append("\(msg.name):\(msg.body)") }
    let forwardedBox = await Task.detached { box }.value
    forwardedBox.handler(WebViewScriptMessage(name: "bridge", body: "ok"))
    #expect(received == ["bridge:ok"])
  }
}
