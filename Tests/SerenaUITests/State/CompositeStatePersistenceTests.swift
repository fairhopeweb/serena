import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import Testing

@testable import SerenaUI

@AppActor @Observable private final class StateParentModel {
  var parentTick = 0
  var showChild = true
  var identityKey = "first"
  var siblingText = "stable"
}
private struct BoundEditorChild: View {
  @Binding var name: String
  var body: some View { Button("Rename") { name = "Grace" }.id("state-rename-btn") }
}
private struct CompositeCounterView: View {
  @State var count = 0
  @State var name = "Ada"
  var body: some View {
    VStack(spacing: 4) {
      Text("\(name):\(count)").id("state-readout")
      Button("Inc") { count += 1 }.id("state-inc-btn")
      BoundEditorChild(name: $name)
    }
  }
}
private struct StateParentView: View {
  let model: StateParentModel
  let onSiblingEval: @AppActor () -> Void
  var body: some View {
    VStack(spacing: 6) {
      Text("parent:\(model.parentTick)").id("parent-tick")
      if model.showChild {
        ObservedSubtree(id: "state-counter-sub") { CompositeCounterView().id(model.identityKey) }
      }
      ObservedSubtree(id: "state-sibling-sub") {
        onSiblingEval()
        return Text(model.siblingText).id("state-sibling-label")
      }
    }
  }
}
private enum CompositeFocusField: Hashable, Sendable { case email, password }
private struct CompositeFocusChildView: View {
  @FocusState var toggleFocused: Bool
  @FocusState var activeField: CompositeFocusField?
  var body: some View {
    let fieldLabel = activeField.map { $0 == .email ? "email" : "password" } ?? "nil"
    VStack(spacing: 6) {
      Text("bool:\(toggleFocused)|field:\(fieldLabel)").id("composite-focus-status")
      Button("Focus Email") { activeField = .email }.id("btn-focus-email")
      Button("Focus Toggle") { toggleFocused = true }.id("btn-focus-toggle")
      Box().frame(width: 120, height: 28).id("email-target").focused($activeField, equals: .email)
      Box().frame(width: 120, height: 28).id("password-target")
        .focused($activeField, equals: .password)
      Box().frame(width: 120, height: 28).id("bool-target").focused($toggleFocused)
    }
  }
}
private struct CompositeFocusParentView: View {
  let model: StateParentModel
  var body: some View {
    VStack(spacing: 6) {
      Text("parent:\(model.parentTick)").id("focus-parent-tick")
      if model.showChild { CompositeFocusChildView() }
    }
  }
}

extension EnvironmentStateTests {
  @Test("@State persists across parent rebuilds, drives $binding, invalidates surgically, & resets")
  @AppActor
  func statePersistenceBindingInvalidationAndUnmountReset() async throws {
    let model = StateParentModel()
    var siblingEvals = 0
    let root = StateParentView(model: model) { siblingEvals += 1 }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 200)
    let label: @AppActor (String) -> String? = { host.semanticTree.node(forKey: $0)?.label }
    let mounted: @AppActor () -> Int = { host.subtreeCache.viewStateStore.mountedPathCount }
    _ = await host.commit(at: 0.0)
    #expect(label("state-readout") == "Ada:0" && mounted() == 1 && siblingEvals == 1)
    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") == true)
    #expect(host.needsCommit == true)
    _ = await host.commit(at: 0.016)
    #expect(label("state-readout") == "Ada:1" && siblingEvals == 1)
    #expect(host.evaluationCount(forSubtree: "state-counter-sub") == 2)
    #expect(await host.invokeSemanticAction(.press, on: "state-rename-btn") == true)
    _ = await host.commit(at: 0.032)
    #expect(label("state-readout") == "Grace:1" && siblingEvals == 1)
    model.parentTick += 1
    _ = await host.commit(at: 0.048)
    #expect(label("parent-tick") == "parent:1" && label("state-readout") == "Grace:1")
    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") && mounted() == 1)
    _ = await host.commit(at: 0.064)
    #expect(label("state-readout") == "Grace:2")
    model.identityKey = "second"
    _ = await host.commit(at: 0.080)
    #expect(label("state-readout") == "Ada:0" && mounted() == 1)
    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") == true)
    _ = await host.commit(at: 0.096)
    #expect(label("state-readout") == "Ada:1")
    model.showChild = false
    _ = await host.commit(at: 0.112)
    #expect(mounted() == 0)
    model.showChild = true
    _ = await host.commit(at: 0.128)
    #expect(label("state-readout") == "Ada:0" && mounted() == 1)
  }

  @Test("@FocusState Bool and Field? inside composite View struct persist across parent rebuilds")
  @AppActor
  func compositeViewFocusStatePersistsAcrossRebuilds() async throws {
    let model = StateParentModel()
    let host = await SerenaAppHost.start(
      root: CompositeFocusParentView(model: model), width: 300, height: 240)
    let status: @AppActor () -> String? = {
      host.semanticTree.node(forKey: "composite-focus-status")?.label
    }
    let focused: @AppActor () -> UInt64? = { host.focusedNodeID?.rawValue }
    _ = await host.commit(at: 0.0)
    #expect(status() == "bool:false|field:nil")
    let emailID = try #require(host.nodeID(forKey: "email-target")).rawValue
    let passwordID = try #require(host.nodeID(forKey: "password-target")).rawValue
    let boolID = try #require(host.nodeID(forKey: "bool-target")).rawValue
    #expect(await host.invokeSemanticAction(.press, on: "btn-focus-email") == true)
    #expect(host.needsCommit == true)
    _ = await host.commit(at: 0.016)
    #expect(focused() == emailID && status() == "bool:false|field:email")
    model.parentTick += 1
    _ = await host.commit(at: 0.032)
    #expect(focused() == emailID && status() == "bool:false|field:email")
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.048)), at: 0.048)
    #expect(focused() == passwordID)
    model.parentTick += 1
    _ = await host.commit(at: 0.064)
    #expect(status() == "bool:false|field:password")
    #expect(await host.invokeSemanticAction(.press, on: "btn-focus-toggle") == true)
    _ = await host.commit(at: 0.080)
    #expect(focused() == boolID)
    model.parentTick += 1
    _ = await host.commit(at: 0.096)
    #expect(status() == "bool:true|field:nil")
    model.showChild = false
    _ = await host.commit(at: 0.112)
    #expect(host.focusedNodeID == nil && host.subtreeCache.viewStateStore.mountedPathCount == 0)
    model.showChild = true
    _ = await host.commit(at: 0.128)
    #expect(host.focusedNodeID == nil && status() == "bool:false|field:nil")
  }
}
