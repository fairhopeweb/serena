import Observation
import Serena
import Synchronization
import Testing

// MARK: - Lazy @State Spike Fixtures

@AppActor
@Observable
private final class TrackedWorkspaceStore {
  static var allocations: Int = 0
  var counter: Int = 0

  init() {
    Self.allocations += 1
  }
}

@AppActor
@Observable
private final class LazyStateSpikeHostModel {
  var parentTick: Int = 0
  var showChild: Bool = true
}

private struct LazyStateSpikeChildView: View {
  let parentTick: Int
  @State private var store = TrackedWorkspaceStore()

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(parentTick)|count:\(store.counter)").id("lazy-state-label")
      Button("Increment") { store.counter += 1 }.id("lazy-state-inc")
    }
  }
}

private struct LazyStateSpikeRootView: View {
  let model: LazyStateSpikeHostModel

  var body: some View {
    VStack(spacing: 4) {
      Text("parent:\(model.parentTick)").id("lazy-parent-tick")
      if model.showChild {
        LazyStateSpikeChildView(parentTick: model.parentTick)
      }
    }
  }
}

// MARK: - PreferenceKey Spike Fixtures

private struct OrderedTokensKey: PreferenceKey {
  static let defaultValue: [String] = []

  static func reduce(value: inout [String], nextValue: () -> [String]) {
    value.append(contentsOf: nextValue())
  }
}

@AppActor
@Observable
private final class PreferenceSpikeModel {
  var middleToken: String = "b"
  var unrelatedTick: Int = 0
  var observedCallbackCount: Int = 0
  var observedSnapshots: [[String]] = []
  var mirroredLabel: String = ""
}

private struct PreferenceSpikeRootView: View {
  let model: PreferenceSpikeModel

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.unrelatedTick)|mirror:\(model.mirroredLabel)").id("pref-spike-header")
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          Text("A").preference(key: OrderedTokensKey.self, value: ["a"])
          Text("B").preference(key: OrderedTokensKey.self, value: [model.middleToken])
        }
        ObservedSubtree(id: "pref-cached-subtree") {
          Group {
            Text("C").preference(key: OrderedTokensKey.self, value: ["c"])
            Text("D").preference(key: OrderedTokensKey.self, value: ["d"])
          }
        }
      }
      .onPreferenceChange(OrderedTokensKey.self) { tokens in
        model.observedCallbackCount += 1
        model.observedSnapshots.append(tokens)
        model.mirroredLabel = tokens.joined(separator: ",")
      }
    }
  }
}

@Suite("Phase 24 Data Flow Spikes")
struct Phase24DataFlowSpikeTests {
  @Test(
    "Spike 04: Lazy @State allocates strictly once across 10 parent commits and resets on remount"
  )
  @AppActor
  func lazyStateAllocatesStrictlyOncePerLifecycle() async throws {
    TrackedWorkspaceStore.allocations = 0
    let model = LazyStateSpikeHostModel()
    let host = await SerenaAppHost.start(
      root: LazyStateSpikeRootView(model: model),
      width: 320,
      height: 180
    )

    // Initial mount evaluates the @autoclosure initializer exactly once.
    _ = await host.commit(at: 0.0)
    #expect(TrackedWorkspaceStore.allocations == 1)
    #expect(host.semanticTree.node(forKey: "lazy-state-label")?.label == "tick:0|count:0")

    // Mutate @State inside child and trigger 10 parent rebuilds: 0 throwaway allocations.
    #expect(await host.invokeSemanticAction(.press, on: "lazy-state-inc") == true)
    for step in 1...10 {
      model.parentTick = step
      _ = await host.commit(at: Double(step) * 0.016)
    }
    #expect(TrackedWorkspaceStore.allocations == 1)
    #expect(host.semanticTree.node(forKey: "lazy-state-label")?.label == "tick:10|count:1")

    // Read-only inspection also causes 0 allocations.
    _ = host.lowerDescriptor()
    #expect(TrackedWorkspaceStore.allocations == 1)

    // Unmount and remount allocates cleanly a 2nd time with fresh initial state.
    model.showChild = false
    _ = await host.commit(at: 0.25)
    #expect(host.semanticTree.node(forKey: "lazy-state-label") == nil)
    #expect(TrackedWorkspaceStore.allocations == 1)

    model.showChild = true
    _ = await host.commit(at: 0.30)
    #expect(TrackedWorkspaceStore.allocations == 2)
    #expect(host.semanticTree.node(forKey: "lazy-state-label")?.label == "tick:10|count:0")
  }

  @Test("Spike 05: PreferenceKey reduces bottom-up deterministically and deduplicates callbacks")
  @AppActor
  func preferenceKeyBottomUpReductionAndDeduplication() async throws {
    let model = PreferenceSpikeModel()
    let host = await SerenaAppHost.start(
      root: PreferenceSpikeRootView(model: model),
      width: 360,
      height: 200
    )

    // Initial mount fires onPreferenceChange once with document-order reduced tokens.
    _ = await host.commit(at: 0.0)
    #expect(model.observedCallbackCount == 1)
    #expect(model.observedSnapshots == [["a", "b", "c", "d"]])
    #expect(model.mirroredLabel == "a,b,c,d")
    #expect(host.evaluationCount(forSubtree: "pref-cached-subtree") == 1)

    // Follow-up commit after callback mutated mirroredLabel converges with 0 re-fires.
    _ = await host.commit(at: 0.016)
    #expect(model.observedCallbackCount == 1)
    #expect(host.semanticTree.node(forKey: "pref-spike-header")?.label == "tick:0|mirror:a,b,c,d")

    // Five unrelated parent commits reuse ObservedSubtree and fire 0 extra preference callbacks.
    for tick in 1...5 {
      model.unrelatedTick = tick
      _ = await host.commit(at: Double(tick + 1) * 0.016)
    }
    #expect(model.observedCallbackCount == 1)
    #expect(host.evaluationCount(forSubtree: "pref-cached-subtree") == 1)

    // Changing one leaf preference fires strictly once with the updated reduced array.
    model.middleToken = "b-updated"
    _ = await host.commit(at: 0.2)
    #expect(model.observedCallbackCount == 2)
    #expect(model.observedSnapshots.last == ["a", "b-updated", "c", "d"])
    #expect(host.evaluationCount(forSubtree: "pref-cached-subtree") == 1)

    // Subsequent unchanged commit stays silent.
    _ = await host.commit(at: 0.22)
    #expect(model.observedCallbackCount == 2)
  }
}
