import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Custom Non-Equatable Environment Keys & Models

@AppActor
@Observable
private final class ScopedSessionModel {
  var name: String
  init(name: String) { self.name = name }
}

private struct ScopedActionKey: EnvironmentKey {
  static let defaultValue: @AppActor (String) -> Void = { _ in }
}
private struct ScopedSessionKey: EnvironmentKey {
  static let defaultValue: ScopedSessionModel? = nil
}
private struct ScopedTagKey: EnvironmentKey {
  static let defaultValue = "default"
}

extension EnvironmentValues {
  fileprivate var scopedAction: @AppActor (String) -> Void {
    get { self[ScopedActionKey.self] }
    set { self[ScopedActionKey.self] = newValue }
  }
  fileprivate var scopedSession: ScopedSessionModel? {
    get { self[ScopedSessionKey.self] }
    set { self[ScopedSessionKey.self] = newValue }
  }
  fileprivate var scopedTag: String {
    get { self[ScopedTagKey.self] }
    set { self[ScopedTagKey.self] = newValue }
  }
}

@AppActor @Observable private final class EnvCallbackHostModel {
  var showChild = true
  var changeValue = 1
  var outerTag = "v1"
}

@AppActor private final class EnvEventLog { var entries: [String] = [] }

private struct ScopedLifecycleLeaf: View {
  @Environment(\.theme) private var theme
  @Environment(\.scopedAction) private var action
  @Environment(\.scopedSession) private var session
  @Environment(\.scopedTag) private var tag
  let changeValue: Int
  let log: EnvEventLog
  private var schemeTag: String { theme.colorScheme == .dark ? "dark" : "light" }

  var body: some View {
    VStack(spacing: 4) {
      Text("body:\(schemeTag)|\(session?.name ?? "nil")|\(tag)").id("scoped-body-label")
      Button("Trigger") { action("press:\(schemeTag)|\(session?.name ?? "nil")|\(tag)") }
        .id("scoped-trigger-btn")
      Box().frame(width: 40, height: 20).id("scoped-lifecycle-box")
        .onAppear { action("appear:\(schemeTag)|\(session?.name ?? "nil")|\(tag)") }
        .onDisappear { action("disappear:\(schemeTag)|\(session?.name ?? "nil")|\(tag)") }
        .task {
          action("task-before:\(schemeTag)|\(session?.name ?? "nil")|\(tag)")
          await Task.yield()
          action("task-after:\(schemeTag)|\(session?.name ?? "nil")|\(tag)")
        }
        .onChange(of: changeValue, initial: true) { _, next in
          log.entries.append("onchange:\(next)|\(schemeTag)|\(tag)")
        }
    }
  }
}

private struct OuterInnerPressProbe: View {
  @Environment(\.scopedTag) private var tag
  let log: EnvEventLog
  var body: some View {
    Box().frame(width: 40, height: 20)
      .environment(\.scopedTag, "inner")
      .onPress { log.entries.append("outer-press:\(tag)") }
      .id("outer-press-box")
      .environment(\.scopedTag, "outer")
  }
}

private struct CachedButtonSubtreeView: View {
  @Environment(\.scopedTag) private var tag
  let log: EnvEventLog
  var body: some View {
    Button("CachedPress") { log.entries.append("cached-press:\(tag)") }.id("cached-press-btn")
  }
}

private struct ScopedEnvRootView: View {
  let model: EnvCallbackHostModel
  let sessionModel: ScopedSessionModel
  let log: EnvEventLog
  var body: some View {
    VStack(spacing: 6) {
      if model.showChild {
        ScopedLifecycleLeaf(changeValue: model.changeValue, log: log)
          .preferredTheme(.dark)
          .environment(\.scopedSession, sessionModel)
          .environment(\.scopedTag, "panel-dark")
          .environment(\.scopedAction) { msg in log.entries.append(msg) }
      }
      OuterInnerPressProbe(log: log)
      ObservedSubtree(id: "cached-press-sub") { CachedButtonSubtreeView(log: log) }
        .environment(\.scopedTag, model.outerTag)
    }
  }
}

// MARK: - Per-Key Invalidation Views

@AppActor @Observable private final class PerKeyEnvModel {
  var customTag = "tag-1"
  var session: ScopedSessionModel
  var outerTick = 0
  init(session: ScopedSessionModel) { self.session = session }
}

private struct ThemeReaderBox: View {
  @Environment(\.theme) private var theme
  let onEval: @AppActor () -> Void
  var body: some View {
    onEval()
    return Box().frame(width: 40, height: 20).fill(theme.palette.surface).id("theme-only-box")
  }
}

private struct ViewportReaderBox: View {
  @Environment(\.viewportSize) private var viewportSize
  let onEval: @AppActor () -> Void
  var body: some View {
    onEval()
    return Box().frame(width: min(viewportSize.x, 120), height: 20).id("viewport-only-box")
  }
}

private struct TagReaderBox: View {
  @Environment(\.scopedTag) private var tag
  let onEval: @AppActor () -> Void
  var body: some View {
    onEval()
    return Box().frame(width: 40, height: 20).label(tag).id("tag-only-box")
  }
}

private struct SessionReaderBox: View {
  @Environment(\.scopedSession) private var session
  let onEval: @AppActor () -> Void
  var body: some View {
    onEval()
    return Box().frame(width: 40, height: 20).label(session?.name ?? "none").id("session-only-box")
  }
}

@AppActor private final class PerKeyEvalCounts {
  var theme = 0
  var viewport = 0
  var tag = 0
  var session = 0
  var nestedOuter = 0
  var nestedInner = 0
  var shadowedOuter = 0
}

private struct PerKeyInvalidationRootView: View {
  let model: PerKeyEnvModel
  let counts: PerKeyEvalCounts
  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "sub-theme") { ThemeReaderBox { counts.theme += 1 } }
      ObservedSubtree(id: "sub-viewport") { ViewportReaderBox { counts.viewport += 1 } }
      ObservedSubtree(id: "sub-tag") { TagReaderBox { counts.tag += 1 } }
      ObservedSubtree(id: "sub-session") { SessionReaderBox { counts.session += 1 } }
      ObservedSubtree(id: "sub-nested-outer") {
        counts.nestedOuter += 1
        let _ = model.outerTick
        return VStack {
          ObservedSubtree(id: "sub-nested-inner") { ThemeReaderBox { counts.nestedInner += 1 } }
        }
      }
      ObservedSubtree(id: "sub-shadowed-outer") {
        counts.shadowedOuter += 1
        return VStack { ThemeReaderBox {}.preferredTheme(.dark) }
      }
    }
    .environment(\.scopedTag, model.customTag)
    .environment(\.scopedSession, model.session)
  }
}

// MARK: - @State & Value-Safe @FocusState Views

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
        ObservedSubtree(id: "state-counter-sub") {
          CompositeCounterView().id(model.identityKey)
        }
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
    let fieldLabel =
      switch activeField {
      case .email: "email"
      case .password: "password"
      case nil: "nil"
      }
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

// MARK: - Read-Only lowerDescriptor & Deep Nested Subtree Views

@AppActor @Observable private final class ReadOnlyProbeModel {
  var title = "initial"
  var outerTick = 0
}

private struct ReadOnlyProbeView: View {
  let model: ReadOnlyProbeModel
  @State var localCounter = 7
  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "ro-sub") {
        VStack {
          Text("\(model.title):\(localCounter)").id("ro-label")
          ScrollView { Text("scrollable").id("ro-scroll-item") }
            .frame(width: 120, height: 60).id("ro-scroll")
        }
      }
    }
  }
}

private struct DeepNestedSubtreeView: View {
  let model: ReadOnlyProbeModel
  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.outerTick)").id("deep-tick")
      ObservedSubtree(id: "deep-level-1") {
        VStack {
          ObservedSubtree(id: "deep-level-2") {
            VStack {
              ObservedSubtree(id: "deep-level-3") { Text("leaf:\(model.title)").id("deep-leaf") }
            }
          }
        }
      }
    }
  }
}

// MARK: - Test Suite

@Suite("Phase 19 Slice 3: Scoped EnvironmentValues, @State, @FocusState & Read-Only Lowering")
struct Phase19EnvironmentStateTests {
  @Test("@Environment returns scoped values in body, .onPress, .onAppear, .onDisappear, and .task")
  @AppActor
  func scopedEnvironmentInBodyCallbacksAndLifecycle() async throws {
    let model = EnvCallbackHostModel()
    let session = ScopedSessionModel(name: "alpha-session")
    let log = EnvEventLog()
    let root = ScopedEnvRootView(model: model, sessionModel: session, log: log)
    let host = await SerenaAppHost.start(root: root, width: 320, height: 240, theme: .light)

    _ = await host.commit(at: 0.0)
    await Self.waitUntil { log.entries.contains("task-after:dark|alpha-session|panel-dark") }
    let bodyLabel = host.semanticTree.node(forKey: "scoped-body-label")?.label
    #expect(bodyLabel == "body:dark|alpha-session|panel-dark")
    #expect(log.entries.contains("appear:dark|alpha-session|panel-dark"))
    #expect(log.entries.contains("task-before:dark|alpha-session|panel-dark"))
    #expect(log.entries.contains("task-after:dark|alpha-session|panel-dark"))
    #expect(log.entries.contains("onchange:1|dark|panel-dark"))

    #expect(await host.invokeSemanticAction(.press, on: "scoped-trigger-btn") == true)
    #expect(log.entries.contains("press:dark|alpha-session|panel-dark"))
    #expect(await host.invokeSemanticAction(.press, on: "outer-press-box") == true)
    #expect(log.entries.contains("outer-press:outer"))

    #expect(host.evaluationCount(forSubtree: "cached-press-sub") == 1)
    #expect(await host.invokeSemanticAction(.press, on: "cached-press-btn") == true)
    #expect(log.entries.last == "cached-press:v1")
    model.outerTag = "v2"
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "cached-press-sub") == 1)
    #expect(await host.invokeSemanticAction(.press, on: "cached-press-btn") == true)
    #expect(log.entries.last == "cached-press:v2")

    model.changeValue = 2
    _ = await host.commit(at: 0.032)
    #expect(log.entries.contains("onchange:2|dark|panel-dark"))
    model.showChild = false
    _ = await host.commit(at: 0.048)
    #expect(log.entries.contains("disappear:dark|alpha-session|panel-dark"))
  }

  @Test("Per-key ObservedSubtree invalidation ignores unrelated viewport, custom, & theme changes")
  @AppActor
  func perKeyEnvironmentInvalidation() async throws {
    let (sessionA, sessionB) = (ScopedSessionModel(name: "A"), ScopedSessionModel(name: "B"))
    let model = PerKeyEnvModel(session: sessionA)
    let counts = PerKeyEvalCounts()
    let root = PerKeyInvalidationRootView(model: model, counts: counts)
    let host = await SerenaAppHost.start(root: root, width: 400, height: 300, theme: .light)

    _ = await host.commit(at: 0.0)
    #expect(counts.theme == 1 && counts.viewport == 1 && counts.tag == 1 && counts.session == 1)
    #expect(counts.nestedOuter == 1 && counts.nestedInner == 1 && counts.shadowedOuter == 1)

    try await host.dispatch(.resize(width: 960, height: 640), at: 0.016)
    _ = await host.commit(at: 0.016)
    #expect(counts.viewport == 2 && counts.theme == 1 && counts.tag == 1 && counts.session == 1)
    #expect(counts.nestedOuter == 1 && counts.nestedInner == 1 && counts.shadowedOuter == 1)

    model.customTag = "tag-2"
    _ = await host.commit(at: 0.032)
    #expect(counts.tag == 2 && counts.theme == 1 && counts.viewport == 2 && counts.session == 1)
    #expect(counts.nestedOuter == 1 && counts.nestedInner == 1 && counts.shadowedOuter == 1)

    model.outerTick += 1
    _ = await host.commit(at: 0.048)
    #expect(counts.nestedOuter == 2 && counts.nestedInner == 1)

    host.setTheme(.dark)
    _ = await host.commit(at: 0.064)
    #expect(counts.theme == 2 && counts.nestedOuter == 3 && counts.nestedInner == 2)
    #expect(counts.viewport == 2 && counts.tag == 2 && counts.session == 1)
    #expect(counts.shadowedOuter == 1)

    model.session = sessionB
    _ = await host.commit(at: 0.080)
    #expect(counts.session == 2 && host.semanticTree.node(forKey: "session-only-box")?.label == "B")
    #expect(counts.theme == 2 && counts.viewport == 2 && counts.tag == 2)
  }

  @Test("@State persists across parent rebuilds, drives $binding, invalidates surgically, & resets")
  @AppActor
  func statePersistenceBindingInvalidationAndUnmountReset() async throws {
    let model = StateParentModel()
    var siblingEvals = 0
    let root = StateParentView(model: model) { siblingEvals += 1 }
    let host = await SerenaAppHost.start(root: root, width: 300, height: 200)

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Ada:0")
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 1 && siblingEvals == 1)

    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") == true)
    #expect(host.needsCommit == true)
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Ada:1")
    #expect(siblingEvals == 1 && host.evaluationCount(forSubtree: "state-counter-sub") == 2)

    #expect(await host.invokeSemanticAction(.press, on: "state-rename-btn") == true)
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Grace:1")
    #expect(siblingEvals == 1)
    model.parentTick += 1
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "parent-tick")?.label == "parent:1")
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Grace:1")
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 1)
    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") == true)
    _ = await host.commit(at: 0.064)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Grace:2")
    model.identityKey = "second"
    _ = await host.commit(at: 0.080)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Ada:0")
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 1)
    #expect(await host.invokeSemanticAction(.press, on: "state-inc-btn") == true)
    _ = await host.commit(at: 0.096)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Ada:1")
    model.showChild = false
    _ = await host.commit(at: 0.112)
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 0)
    model.showChild = true
    _ = await host.commit(at: 0.128)
    #expect(host.semanticTree.node(forKey: "state-readout")?.label == "Ada:0")
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 1)
  }

  @Test("@FocusState Bool and Field? inside composite View struct persist across parent rebuilds")
  @AppActor
  func compositeViewFocusStatePersistsAcrossRebuilds() async throws {
    let model = StateParentModel()
    let root = CompositeFocusParentView(model: model)
    let host = await SerenaAppHost.start(root: root, width: 300, height: 240)
    _ = await host.commit(at: 0.0)
    let statusKey = "composite-focus-status"
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:false|field:nil")
    let emailID = try #require(host.nodeID(forKey: "email-target"))
    let passwordID = try #require(host.nodeID(forKey: "password-target"))
    let boolID = try #require(host.nodeID(forKey: "bool-target"))
    #expect(await host.invokeSemanticAction(.press, on: "btn-focus-email") == true)
    #expect(host.needsCommit == true)
    _ = await host.commit(at: 0.016)
    #expect(host.focusedNodeID?.rawValue == emailID.rawValue)
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:false|field:email")
    model.parentTick += 1
    _ = await host.commit(at: 0.032)
    #expect(host.focusedNodeID?.rawValue == emailID.rawValue)
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:false|field:email")
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.048)), at: 0.048)
    #expect(host.focusedNodeID?.rawValue == passwordID.rawValue)
    model.parentTick += 1
    _ = await host.commit(at: 0.064)
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:false|field:password")
    #expect(await host.invokeSemanticAction(.press, on: "btn-focus-toggle") == true)
    _ = await host.commit(at: 0.080)
    #expect(host.focusedNodeID?.rawValue == boolID.rawValue)
    model.parentTick += 1
    _ = await host.commit(at: 0.096)
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:true|field:nil")
    model.showChild = false
    _ = await host.commit(at: 0.112)
    #expect(host.focusedNodeID == nil && host.subtreeCache.viewStateStore.mountedPathCount == 0)
    model.showChild = true
    _ = await host.commit(at: 0.128)
    #expect(host.focusedNodeID == nil)
    #expect(host.semanticTree.node(forKey: statusKey)?.label == "bool:false|field:nil")
  }

  @Test("lowerDescriptor() is strictly read-only and childPaths retains deep cached subtrees")
  @AppActor
  func lowerDescriptorIsReadOnlyAndChildPathsRetainsDeepSubtrees() async throws {
    let model = ReadOnlyProbeModel()
    let probeRoot = ReadOnlyProbeView(model: model)
    let host = await SerenaAppHost.start(root: probeRoot, width: 280, height: 180)
    let preDesc = host.lowerDescriptor()
    #expect(Self.findDescriptor(preDesc, key: "ro-label")?.text?.0 == "initial:7")
    #expect(host.subtreeEvaluationCount == 0 && host.evaluationCount(forSubtree: "ro-sub") == 0)
    #expect(host.subtreeCache.entriesByPath.isEmpty)
    #expect(host.subtreeCache.tracker.activeSlotCount == 0)
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 0)
    #expect(host.subtreeCache.scrollHost.scrollRegistrations.isEmpty)
    let invalidationsBefore = host.subtreeCache.tracker.totalInvalidations
    model.title = "mutated-before-commit"
    #expect(host.subtreeCache.tracker.totalInvalidations == invalidationsBefore)
    _ = await host.commit(at: 0.0)
    #expect(host.subtreeEvaluationCount == 1 && host.needsCommit == false)
    model.title = "updated"
    #expect(host.needsCommit == true)
    let evalsBefore = host.subtreeEvaluationCount
    let invalidationsMid = host.subtreeCache.tracker.totalInvalidations
    let dirtyDesc = host.lowerDescriptor()
    #expect(Self.findDescriptor(dirtyDesc, key: "ro-label")?.text?.0 == "updated:7")
    #expect(host.subtreeEvaluationCount == evalsBefore && host.needsCommit == true)
    #expect(host.subtreeCache.tracker.totalInvalidations == invalidationsMid)
    let deepModel = ReadOnlyProbeModel()
    let deepRoot = DeepNestedSubtreeView(model: deepModel)
    let deepHost = await SerenaAppHost.start(root: deepRoot, width: 240, height: 120)
    _ = await deepHost.commit(at: 0.0)
    #expect(deepHost.subtreeCache.entriesByPath.count == 3)
    deepModel.outerTick += 1
    _ = await deepHost.commit(at: 0.016)
    #expect(deepHost.subtreeCache.entriesByPath.count == 3)
    #expect(deepHost.evaluationCount(forSubtree: "deep-level-1") == 1)
    #expect(deepHost.evaluationCount(forSubtree: "deep-level-2") == 1)
    #expect(deepHost.evaluationCount(forSubtree: "deep-level-3") == 1)
  }

  private static func findDescriptor(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = findDescriptor(child, key: key) { return found }
    }
    return nil
  }

  @AppActor
  private static func waitUntil(maxYields: Int = 200, _ condition: @AppActor () -> Bool) async {
    for _ in 0..<maxYields {
      if condition() { return }
      await Task.yield()
    }
  }
}
