import Observation
import SerenaA11y
import SerenaCore
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

// MARK: - Helpers & Keys

private struct EdgeTagKey: EnvironmentKey {
  static let defaultValue = "default-edge"
}

extension EnvironmentValues {
  fileprivate var edgeTag: String {
    get { self[EdgeTagKey.self] }
    set { self[EdgeTagKey.self] = newValue }
  }
}

@AppActor
@Observable
private final class EdgeRegressionModel {
  var idKey = "a"
  var outerEnabled = true
  var tag = "custom"
  var tick = 0
  var listCount = 8
}

@AppActor
private final class EdgeEventRecorder {
  var events: [String] = []
  var nonObservableLabel = "first"
  var lockedEvals = 0
  var liveEvals = 0
  var defaultTagEvals = 0
  var observedEvals = 0
}

private struct DirectObservedIDView: View {
  let model: EdgeRegressionModel
  let recorder: EdgeEventRecorder

  var body: some View {
    VStack {
      ObservedSubtree {
        recorder.observedEvals += 1
        return VStack {
          Text("obs:\(recorder.nonObservableLabel)").id("direct-obs-text")
        }
      }
      .id(model.idKey)
    }
  }
}

private struct CompositeObservedStateChild: View {
  @State var count = 0

  var body: some View {
    ObservedSubtree(id: "state-body-obs") {
      VStack {
        Text("count:\(count)").id("obs-state-text")
        Button("Inc") { count += 1 }.id("obs-state-inc")
      }
    }
  }
}

private struct CompositeObservedStateHost: View {
  let model: EdgeRegressionModel

  var body: some View {
    VStack {
      CompositeObservedStateChild()
        .id(model.idKey)
    }
  }
}

private struct ExplicitListProbeView: View {
  let model: EdgeRegressionModel
  let controller: ListController

  var body: some View {
    List(
      count: model.listCount,
      controller: controller,
      estimatedRowHeight: 30
    ) { index in
      Text("row-\(index)").id("list-row-\(index)")
    }
    .frame(width: 200, height: 240)
    .id("explicit-list")
  }
}

private struct DisabledShadowingRootView: View {
  let model: EdgeRegressionModel
  let recorder: EdgeEventRecorder

  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "locked-disabled") {
        recorder.lockedEvals += 1
        return Button("Locked") {}
          .disabled(true)
          .id("locked-btn")
      }
      ObservedSubtree(id: "live-enabled") {
        recorder.liveEvals += 1
        return Button("Live") {}
          .id("live-btn")
      }
    }
    .environment(\.isEnabled, model.outerEnabled)
  }
}

private struct DefaultTagReaderBox: View {
  @Environment(\.edgeTag) private var tag
  let onEval: @AppActor () -> Void

  var body: some View {
    onEval()
    return Box().frame(width: 40, height: 20).accessibilityLabel(tag).id("default-tag-box")
  }
}

private struct ResetToDefaultRootView: View {
  let model: EdgeRegressionModel
  let recorder: EdgeEventRecorder

  var body: some View {
    VStack {
      Text("tick:\(model.tick)").id("reset-tick")
      ObservedSubtree(id: "reset-tag-sub") {
        DefaultTagReaderBox { recorder.defaultTagEvals += 1 }
      }
      .environment(\.edgeTag, model.tag)
    }
  }
}

private struct NestedLivePressLeaf: View {
  @Environment(\.edgeTag) private var tag
  @Environment(\.theme) private var theme
  let recorder: EdgeEventRecorder

  var body: some View {
    Button("Press") {
      let scheme = theme.colorScheme == .dark ? "dark" : "light"
      recorder.events.append("\(tag)|\(scheme)")
    }
    .id("nested-live-btn")
  }
}

private struct NestedLiveEnvironmentRootView: View {
  let model: EdgeRegressionModel
  let recorder: EdgeEventRecorder

  var body: some View {
    VStack {
      ObservedSubtree(id: "outer-live-sub") {
        VStack {
          ObservedSubtree(id: "inner-live-sub") {
            NestedLivePressLeaf(recorder: recorder)
          }
        }
        .preferredTheme(.dark)
      }
      .environment(\.edgeTag, model.tag)
    }
  }
}

// MARK: - Regression Test Suite

@Suite("Phase 19 Slice 3 Reviewer Regression Tests")
struct Phase19EnvironmentStateEdgeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("ObservedSubtree respects overlayPatch .id(...) for direct and @State composite bodies")
  @AppActor
  func observedSubtreeRespectsOverlayIDAndResetsState() async throws {
    let model = EdgeRegressionModel()
    let recorder = EdgeEventRecorder()
    let directHost = await SerenaAppHost.start(
      root: DirectObservedIDView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await directHost.commit(at: 0.0)
    #expect(directHost.semanticTree.node(forKey: "direct-obs-text")?.label == "obs:first")
    #expect(recorder.observedEvals == 1)

    recorder.nonObservableLabel = "second"
    model.idKey = "b"
    _ = await directHost.commit(at: 0.016)
    #expect(directHost.semanticTree.node(forKey: "direct-obs-text")?.label == "obs:second")
    #expect(recorder.observedEvals == 2)
    #expect(directHost.subtreeCache.entriesByPath.count == 1)

    // Composite view with @State whose body is an ObservedSubtree under changing .id(...).
    let stateModel = EdgeRegressionModel()
    let stateHost = await SerenaAppHost.start(
      root: CompositeObservedStateHost(model: stateModel),
      width: 240,
      height: 120
    )
    _ = await stateHost.commit(at: 0.0)
    #expect(stateHost.semanticTree.node(forKey: "obs-state-text")?.label == "count:0")

    #expect(await stateHost.invokeSemanticAction(.press, on: "obs-state-inc") == true)
    _ = await stateHost.commit(at: 0.016)
    #expect(stateHost.semanticTree.node(forKey: "obs-state-text")?.label == "count:1")

    stateModel.idKey = "second-instance"
    _ = await stateHost.commit(at: 0.032)
    #expect(stateHost.semanticTree.node(forKey: "obs-state-text")?.label == "count:0")
    #expect(stateHost.subtreeCache.entriesByPath.count == 1)
    #expect(stateHost.subtreeCache.viewStateStore.mountedPathCount == 1)
  }

  @Test("lowerDescriptor() never mutates explicit ListController count or viewportExtent")
  @AppActor
  func lowerDescriptorDoesNotMutateExplicitListController() async throws {
    let model = EdgeRegressionModel()
    let controller = ListController(count: 3, estimatedRowHeight: 30, viewportExtent: 100)
    let host = await SerenaAppHost.start(
      root: ExplicitListProbeView(model: model, controller: controller),
      width: 240,
      height: 260
    )

    let controllerObservedChanges = Mutex<Int>(0)
    withObservationTracking(options: .didSet) {
      _ = controller.count
      _ = controller.viewportExtent
    } onChange: { _ in
      controllerObservedChanges.withLock { $0 += 1 }
    }

    _ = host.lowerDescriptor()
    #expect(controller.count == 3)
    #expect(controller.viewportExtent == 100)
    #expect(controllerObservedChanges.withLock { $0 } == 0)

    _ = await host.commit(at: 0.0)
    #expect(controller.count == 8)
    #expect(controller.viewportExtent == 240)
    #expect(controllerObservedChanges.withLock { $0 } == 1)

    // Subsequent lowerDescriptor() after shrinking model.listCount remains read-only.
    model.listCount = 4
    _ = host.lowerDescriptor()
    #expect(controller.count == 8)
  }

  @Test("Hardcoded .disabled(true) subtree ignores outer isEnabled toggles in both directions")
  @AppActor
  func hardcodedDisabledSubtreeShadowsOuterIsEnabled() async throws {
    let model = EdgeRegressionModel()
    let recorder = EdgeEventRecorder()
    let host = await SerenaAppHost.start(
      root: DisabledShadowingRootView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    #expect(recorder.lockedEvals == 1 && recorder.liveEvals == 1)

    model.outerEnabled = false
    _ = await host.commit(at: 0.016)
    #expect(recorder.lockedEvals == 1 && recorder.liveEvals == 2)
    #expect(host.semanticTree.node(forKey: "live-btn")?.states.contains(.disabled) == true)

    model.outerEnabled = true
    _ = await host.commit(at: 0.032)
    #expect(recorder.lockedEvals == 1 && recorder.liveEvals == 3)
    #expect(host.semanticTree.node(forKey: "live-btn")?.states.contains(.disabled) == false)

    // Also verify starting disabled -> enabled does not leak outer isEnabled dependency.
    let model2 = EdgeRegressionModel()
    model2.outerEnabled = false
    let recorder2 = EdgeEventRecorder()
    let host2 = await SerenaAppHost.start(
      root: DisabledShadowingRootView(model: model2, recorder: recorder2),
      width: 240,
      height: 120
    )
    _ = await host2.commit(at: 0.0)
    #expect(recorder2.lockedEvals == 1 && recorder2.liveEvals == 1)
    model2.outerEnabled = true
    _ = await host2.commit(at: 0.016)
    #expect(recorder2.lockedEvals == 1 && recorder2.liveEvals == 2)
  }

  @Test("Resetting custom EnvironmentKey to defaultValue invalidates cached ObservedSubtree")
  @AppActor
  func resettingCustomEnvironmentKeyToDefaultInvalidatesSubtree() async throws {
    let model = EdgeRegressionModel()
    let recorder = EdgeEventRecorder()
    let host = await SerenaAppHost.start(
      root: ResetToDefaultRootView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "default-tag-box")?.label == "custom")
    #expect(recorder.defaultTagEvals == 1)

    model.tick += 1
    _ = await host.commit(at: 0.016)
    #expect(recorder.defaultTagEvals == 1)

    model.tag = EdgeTagKey.defaultValue
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "default-tag-box")?.label == EdgeTagKey.defaultValue)
    #expect(recorder.defaultTagEvals == 2)

    model.tick += 1
    _ = await host.commit(at: 0.048)
    #expect(recorder.defaultTagEvals == 2)
  }

  @Test("2-level nested ObservedSubtree rebinds liveEnvironment across outer cache hits")
  @AppActor
  func nestedObservedSubtreeRebindsLiveEnvironmentOnOuterCacheHit() async throws {
    let model = EdgeRegressionModel()
    model.tag = "v1"
    let recorder = EdgeEventRecorder()
    let host = await SerenaAppHost.start(
      root: NestedLiveEnvironmentRootView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "outer-live-sub") == 1)
    #expect(host.evaluationCount(forSubtree: "inner-live-sub") == 1)
    #expect(await host.invokeSemanticAction(.press, on: "nested-live-btn") == true)
    #expect(recorder.events == ["v1|dark"])

    model.tag = "v2"
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "outer-live-sub") == 1)
    #expect(host.evaluationCount(forSubtree: "inner-live-sub") == 1)
    #expect(await host.invokeSemanticAction(.press, on: "nested-live-btn") == true)
    #expect(recorder.events == ["v1|dark", "v2|dark"])
  }
}
