import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

// MARK: - Binding & Bindable Models

private struct ProfileDetails: Equatable, Sendable {
  var displayName = "Ada"
  var age = 32
}

private struct AccountState: Equatable, Sendable {
  var profile = ProfileDetails()
  var notificationsEnabled = true
}

@AppActor
@Observable
private final class BindableCounterModel {
  var count = 1
  var account = AccountState()
  var siblingText = "Stable"
}

private struct BindingEditorView: View {
  @Binding var count: Int
  @Binding var name: String

  var body: some View {
    HStack(spacing: 8) {
      Text("\(name):\(count)")
        .id("binding-readout")
      Button("Bump") {
        count += 5
        name = "Grace"
      }
      .id("binding-bump")
    }
  }
}

private struct BindableHostView: View {
  @Bindable var model: BindableCounterModel
  let siblingEvalCounter: @AppActor () -> Void

  var body: some View {
    VStack(spacing: 8) {
      ObservedSubtree(id: "editor-pane") {
        BindingEditorView(count: $model.count, name: $model.account.profile.displayName)
      }
      ObservedSubtree(id: "sibling-pane") {
        siblingEvalCounter()
        return Text(model.siblingText).id("sibling-label")
      }
    }
    .padding(8)
  }
}

// MARK: - Environment Models & Keys

private struct AccentTagKey: EnvironmentKey {
  static let defaultValue = "default-tag"
}

private struct DensityFactorKey: EnvironmentKey {
  static let defaultValue = 1
}

extension EnvironmentValues {
  fileprivate var accentTag: String {
    get { self[AccentTagKey.self] }
    set { self[AccentTagKey.self] = newValue }
  }

  fileprivate var densityFactor: Int {
    get { self[DensityFactorKey.self] }
    set { self[DensityFactorKey.self] = newValue }
  }
}

@AppActor
@Observable
private final class EnvTestModel {
  var tag = "alpha"
  var useDark = true
  var controlsEnabled = true
  var controlSize: ControlSize = .regular
  var reducedMotion = false
  var unrelatedCounter = 0
}

private struct EnvReaderBadge: View {
  let id: String
  @Environment(\.accentTag) var tag
  @Environment(\.theme) var theme
  @Environment(\.colorScheme) var scheme
  @Environment(\.isEnabled) var isEnabled
  @Environment(\.controlSize) var controlSize
  @Environment(\.reducedMotion) var reducedMotion

  var body: some View {
    let summary =
      "\(tag)|\(scheme == .dark ? "dark" : "light")|\(isEnabled)|\(controlSize)|\(reducedMotion)"
    Text(summary)
      .background(theme.palette.surface)
      .id(id)
  }
}

private struct EnvScopeTestView: View {
  let model: EnvTestModel
  let onButtonPress: @AppActor () -> Void

  var body: some View {
    VStack(spacing: 6) {
      EnvReaderBadge(id: "before-badge")
      VStack(spacing: 4) {
        ObservedSubtree(id: "env-observed") {
          EnvReaderBadge(id: "inside-observed")
        }
        Button("ScopedBtn") {
          onButtonPress()
        }
        .id("scoped-env-btn")
      }
      .environment(\.accentTag, model.tag)
      .environment(\.theme, model.useDark ? .dark : .light)
      .environment(\.isEnabled, model.controlsEnabled)
      .environment(\.controlSize, model.controlSize)
      .environment(\.reducedMotion, model.reducedMotion)

      VStack {
        EnvReaderBadge(id: "pref-theme-badge")
      }
      .preferredTheme(.dark)
      .environment(\.accentTag, "preserved")

      VStack {
        EnvReaderBadge(id: "disabled-mod-badge")
      }
      .disabled(true)

      EnvReaderBadge(id: "after-badge")
      Text("tick:\(model.unrelatedCounter)").id("tick-text")
    }
    .padding(8)
  }
}

// MARK: - FocusState Models & Views

private enum FormFocusField: Hashable, Sendable {
  case email
  case password
}

@AppActor
private final class FocusTestCounters {
  var indicatorEvals = 0
  var unrelatedEvals = 0
}

private struct FocusFormView: View {
  @FocusState var focusedField: FormFocusField?
  @FocusState var submitFocused: Bool
  let emailController: TextFieldController
  let passController: TextFieldController
  let counters: FocusTestCounters

  @AppActor
  init() {
    self.emailController = TextFieldController(text: "")
    self.passController = TextFieldController(text: "")
    self.counters = FocusTestCounters()
  }

  var body: some View {
    VStack(spacing: 10) {
      ObservedSubtree(id: "focus-indicator") {
        counters.indicatorEvals += 1
        let label =
          switch focusedField {
          case .email: "email"
          case .password: "password"
          case nil: submitFocused ? "submit" : "none"
          }
        return Text("focus:\(label)").id("focus-status")
      }
      ObservedSubtree(id: "focus-unrelated") {
        counters.unrelatedEvals += 1
        return Text("static-sibling").id("focus-sibling")
      }
      TextField("Email", controller: emailController)
        .frame(width: 240, height: 34)
        .id("email-field")
        .focused($focusedField, equals: .email)
      TextField("Password", controller: passController)
        .frame(width: 240, height: 34)
        .id("password-field")
        .focused($focusedField, equals: .password)
      Button("Submit") {}
        .frame(width: 120, height: 34)
        .id("submit-btn")
        .focused($submitFocused)
    }
    .padding(12)
  }
}

// MARK: - Lifecycle Models & Views

@AppActor
@Observable
private final class LifecycleModel {
  var showDetail = true
  var taskID = 1
  var ping = 0
}

@AppActor
private final class LifecycleRecorder {
  var appearCount = 0
  var disappearCount = 0
  var startedTaskIDs: [Int] = []
  var cancelledTaskIDs: [Int] = []
  var plainTaskStarts = 0
  var plainTaskCancelled = 0
}

private struct LifecycleHostView: View {
  let model: LifecycleModel
  let recorder: LifecycleRecorder

  var body: some View {
    VStack(spacing: 8) {
      Text("ping:\(model.ping)").id("lifecycle-ping")
      if model.showDetail {
        Text("Detail \(model.taskID)")
          .id("detail-node")
          .onAppear {
            recorder.appearCount += 1
          }
          .onDisappear {
            recorder.disappearCount += 1
          }
          .task(id: model.taskID) {
            let currentID = model.taskID
            recorder.startedTaskIDs.append(currentID)
            do {
              try await Task.sleep(for: .seconds(60))
            } catch {
              recorder.cancelledTaskIDs.append(currentID)
            }
          }
          .task {
            recorder.plainTaskStarts += 1
            do {
              try await Task.sleep(for: .seconds(60))
            } catch {
              recorder.plainTaskCancelled += 1
            }
          }
      }
    }
    .padding(8)
  }
}

// MARK: - Test Suite

@Suite("SerenaUI Phase 11 Wave B1 Ergonomics (Binding, Environment, FocusState, Lifecycle)")
struct SerenaUIPhase11ErgonomicsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Binding get/set, constant, nested dynamicMemberLookup, and @Bindable with @Observable")
  @AppActor
  func bindingAndBindableProjection() async throws {
    var backing = AccountState()
    let accountBinding = Binding(get: { backing }, set: { backing = $0 })
    let nameBinding = accountBinding.profile.displayName
    #expect(nameBinding.wrappedValue == "Ada")
    nameBinding.wrappedValue = "Lovelace"
    #expect(backing.profile.displayName == "Lovelace")

    let constAccount = Binding.constant(AccountState())
    let constAge = constAccount.profile.age
    #expect(constAge.wrappedValue == 32)
    constAge.wrappedValue = 99
    #expect(constAge.wrappedValue == 32)
    #expect(constAccount.projectedValue.wrappedValue == AccountState())

    let model = BindableCounterModel()
    var siblingEvals = 0
    let host = await SerenaAppHost.start(
      root: BindableHostView(model: model) { siblingEvals += 1 },
      width: 320,
      height: 160
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "binding-readout")?.label == "Ada:1")
    #expect(siblingEvals == 1)

    let pressed = await host.invokeSemanticAction(.press, on: "binding-bump")
    #expect(pressed)
    #expect(model.count == 6)
    #expect(model.account.profile.displayName == "Grace")

    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "binding-readout")?.label == "Grace:6")
    // Mutating bound properties invalidated only editor-pane, leaving sibling-pane cached.
    #expect(siblingEvals == 1)
    #expect(host.evaluationCount(forSubtree: "editor-pane") == 2)
    #expect(host.evaluationCount(forSubtree: "sibling-pane") == 1)
  }

  @Test("EnvironmentKey, scoping/restoration, ObservedSubtree invalidation, and Theme/disabled")
  @AppActor
  func environmentValuesScopingAndInterop() async throws {
    let envA = EnvironmentValues()
    var envB = EnvironmentValues()
    envB.accentTag = "custom"
    #expect(envA != envB)
    envB.accentTag = AccentTagKey.defaultValue
    #expect(envA == envB)

    let model = EnvTestModel()
    var buttonPresses = 0
    let host = await SerenaAppHost.start(
      root: EnvScopeTestView(model: model) { buttonPresses += 1 },
      width: 420,
      height: 260,
      theme: .light
    )

    _ = await host.commit(at: 0.0)
    #expect(
      host.semanticTree.node(forKey: "before-badge")?.label
        == "default-tag|light|true|regular|false"
    )
    #expect(
      host.semanticTree.node(forKey: "inside-observed")?.label
        == "alpha|dark|true|regular|false"
    )
    #expect(
      host.semanticTree.node(forKey: "pref-theme-badge")?.label
        == "preserved|dark|true|regular|false"
    )
    #expect(
      host.semanticTree.node(forKey: "disabled-mod-badge")?.label
        == "default-tag|light|false|regular|false"
    )
    #expect(
      host.semanticTree.node(forKey: "after-badge")?.label
        == "default-tag|light|true|regular|false"
    )
    #expect(host.evaluationCount(forSubtree: "env-observed") == 1)

    // Unrelated root mutation keeps scoped ObservedSubtree cached when environment is unchanged.
    model.unrelatedCounter += 1
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "env-observed") == 1)

    // Updating custom environment values invalidates nested ObservedSubtree & disables button.
    model.tag = "beta"
    model.useDark = false
    model.controlsEnabled = false
    model.controlSize = .large
    model.reducedMotion = true
    _ = await host.commit(at: 0.032)

    #expect(host.evaluationCount(forSubtree: "env-observed") == 2)
    #expect(
      host.semanticTree.node(forKey: "inside-observed")?.label
        == "beta|light|false|large|true"
    )
    let scopedBtn = try #require(host.semanticTree.node(forKey: "scoped-env-btn"))
    #expect(scopedBtn.states.contains(.disabled))
    #expect(await host.invokeSemanticAction(.press, on: "scoped-env-btn") == false)
    #expect(buttonPresses == 0)

    // Re-enabling via environment restores button interactivity.
    model.controlsEnabled = true
    _ = await host.commit(at: 0.048)
    #expect(await host.invokeSemanticAction(.press, on: "scoped-env-btn") == true)
    #expect(buttonPresses == 1)
  }

  @Test("@FocusState two-way sync across programmatic focus, Tab, pointer click, and Observation")
  @AppActor
  func focusStateTwoWaySync() async throws {
    let view = FocusFormView()
    let host = await SerenaAppHost.start(root: view, width: 320, height: 240)

    _ = try await host.commitAndRender(at: 0.0)
    #expect(view.focusedField == nil)
    #expect(view.submitFocused == false)
    #expect(host.focusedNodeID == nil)
    #expect(view.counters.indicatorEvals == 1)
    #expect(view.counters.unrelatedEvals == 1)

    let emailID = try #require(host.nodeID(forKey: "email-field"))
    let passID = try #require(host.nodeID(forKey: "password-field"))
    let submitID = try #require(host.nodeID(forKey: "submit-btn"))

    // 1. Programmatic write moves FocusStateMachine focus on next commit.
    view.focusedField = .email
    #expect(host.needsCommit == true)
    _ = try await host.commitAndRender(at: 0.016)
    #expect(host.focusedNodeID?.rawValue == emailID.rawValue)
    #expect(host.semanticTree.node(forKey: "focus-status")?.label == "focus:email")
    #expect(view.counters.indicatorEvals == 2)
    #expect(view.counters.unrelatedEvals == 1)

    // 2. Tab moves focus to password field and updates @FocusState immediately.
    try await host.dispatch(.key(KeyEvent(code: .tab, timestamp: 0.032)), at: 0.032)
    #expect(host.focusedNodeID?.rawValue == passID.rawValue)
    #expect(view.focusedField == .password)
    #expect(view.submitFocused == false)
    _ = try await host.commitAndRender(at: 0.048)
    #expect(host.semanticTree.node(forKey: "focus-status")?.label == "focus:password")
    #expect(view.counters.indicatorEvals == 3)
    #expect(view.counters.unrelatedEvals == 1)

    // 3. Pointer click on Submit button syncs Bool @FocusState and clears Field? binding.
    let submitRect = try #require(host.layoutRect(forKey: "submit-btn"))
    let clickPt = SIMD2(
      submitRect.x + submitRect.width * 0.5,
      submitRect.y + submitRect.height * 0.5
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: clickPt, button: .primary, phase: .down, timestamp: 0.064)),
      at: 0.064
    )
    #expect(host.focusedNodeID?.rawValue == submitID.rawValue)
    #expect(view.focusedField == nil)
    #expect(view.submitFocused == true)

    // 4. Programmatic blur clears focus cleanly.
    view.submitFocused = false
    _ = try await host.commitAndRender(at: 0.080)
    #expect(host.focusedNodeID == nil)
    #expect(view.submitFocused == false)
    #expect(host.semanticTree.node(forKey: "focus-status")?.label == "focus:none")
  }

  @Test(".onAppear, .onDisappear, and .task(id:) mount once, cancel on id change & unmount")
  @AppActor
  func lifecycleAppearDisappearAndTaskCancellation() async throws {
    let model = LifecycleModel()
    let recorder = LifecycleRecorder()
    let host = await SerenaAppHost.start(
      root: LifecycleHostView(model: model, recorder: recorder),
      width: 300,
      height: 160
    )

    // Mount triggers onAppear once and spawns both tasks.
    _ = await host.commit(at: 0.0)
    await Self.waitUntil { recorder.startedTaskIDs == [1] && recorder.plainTaskStarts == 1 }
    #expect(recorder.appearCount == 1)
    #expect(recorder.disappearCount == 0)
    #expect(recorder.startedTaskIDs == [1])
    #expect(recorder.cancelledTaskIDs.isEmpty)
    #expect(recorder.plainTaskStarts == 1)

    // Re-committing with same taskID does NOT re-trigger onAppear or cancel/restart tasks.
    model.ping += 1
    _ = await host.commit(at: 0.016)
    await Self.yieldForTasks()
    #expect(recorder.appearCount == 1)
    #expect(recorder.disappearCount == 0)
    #expect(recorder.startedTaskIDs == [1])
    #expect(recorder.cancelledTaskIDs.isEmpty)
    #expect(recorder.plainTaskStarts == 1)

    // Changing taskID cancels task 1 immediately and spawns task 2; plain task stays untouched.
    model.taskID = 2
    _ = await host.commit(at: 0.032)
    await Self.waitUntil { recorder.startedTaskIDs == [1, 2] && recorder.cancelledTaskIDs == [1] }
    #expect(recorder.appearCount == 1)
    #expect(recorder.startedTaskIDs == [1, 2])
    #expect(recorder.cancelledTaskIDs == [1])
    #expect(recorder.plainTaskStarts == 1)
    #expect(recorder.plainTaskCancelled == 0)

    // Unmounting cancels both active tasks and invokes onDisappear.
    model.showDetail = false
    _ = await host.commit(at: 0.048)
    await Self.waitUntil {
      recorder.cancelledTaskIDs == [1, 2] && recorder.plainTaskCancelled == 1
    }
    #expect(recorder.disappearCount == 1)
    #expect(recorder.cancelledTaskIDs == [1, 2])
    #expect(recorder.plainTaskCancelled == 1)

    // Remounting triggers onAppear and tasks fresh, then explicit cancelAllLifecycleTasks cancels.
    model.showDetail = true
    model.taskID = 3
    _ = await host.commit(at: 0.064)
    await Self.waitUntil { recorder.startedTaskIDs == [1, 2, 3] && recorder.plainTaskStarts == 2 }
    #expect(recorder.appearCount == 2)
    #expect(recorder.startedTaskIDs == [1, 2, 3])
    #expect(recorder.plainTaskStarts == 2)

    host.cancelAllLifecycleTasks()
    await Self.waitUntil {
      recorder.cancelledTaskIDs == [1, 2, 3] && recorder.plainTaskCancelled == 2
    }
    #expect(recorder.cancelledTaskIDs == [1, 2, 3])
    #expect(recorder.plainTaskCancelled == 2)
  }

  @AppActor
  private static func yieldForTasks() async {
    for _ in 0..<8 {
      await Task.yield()
    }
  }

  @AppActor
  private static func waitUntil(condition: @AppActor () -> Bool) async {
    for _ in 0..<200 {
      if condition() {
        return
      }
      try? await Task.sleep(for: .milliseconds(2))
    }
  }
}
