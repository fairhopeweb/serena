import SerenaCore
import Testing

@testable import SerenaHost

@Suite("Phase 46 — ScenePhaseMachine & Host Lifecycle Translation")
struct Phase46ScenePhaseMachineTests {
  @Test("ScenePhaseMachine coalesces OS event storms and emits flushStorage strictly on background")
  func stateMachineCoalescingAndFlushEffects() {
    var state = ScenePhaseMachine.State()
    var seq = AttemptSequence()
    #expect(state.currentPhase == .active)
    #expect(seq.current.rawValue == 0)

    // Redundant positive signals while already active produce zero effects and zero attempts.
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .focusChanged(true)) == .none)
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .visibilityChanged(true))
        == .none
    )
    #expect(seq.current.rawValue == 0)

    // Focus loss transitions active -> inactive (no flushStorage).
    let toInactive = ScenePhaseMachine.step(
      state: &state, sequence: &seq, event: .focusChanged(false)
    )
    #expect(toInactive == .one(.phaseChanged(from: .active, to: .inactive)))
    #expect(state.currentPhase == .inactive)
    #expect(seq.current.rawValue == 1)

    // Minimize transitions inactive -> background with both phaseChanged and flushStorage.
    let toBg = ScenePhaseMachine.step(
      state: &state, sequence: &seq, event: .minimizedChanged(true)
    )
    #expect(toBg == .two(.phaseChanged(from: .inactive, to: .background), .flushStorage))
    #expect(state.currentPhase == .background)
    #expect(seq.current.rawValue == 2)

    // Subsequent OS storm signals while already background coalesce to .none (no duplicate flush).
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .visibilityChanged(false))
        == .none
    )
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .occludedChanged(true)) == .none
    )
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .appBackgroundedChanged(true))
        == .none
    )
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .focusChanged(false)) == .none
    )
    #expect(seq.current.rawValue == 2)
  }

  @Test("ScenePhaseMachine restores when background flags clear and supports explicitPhase")
  func stateMachineRestoreAndExplicitPhase() {
    var state = ScenePhaseMachine.State(
      focused: false,
      visible: false,
      occluded: true,
      minimized: true,
      appBackgrounded: true
    )
    var seq = AttemptSequence()
    #expect(state.currentPhase == .background)

    // Clearing only some flags keeps the scene in .background.
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .appBackgroundedChanged(false))
        == .none
    )
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .minimizedChanged(false))
        == .none
    )
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .visibilityChanged(true))
        == .none
    )
    #expect(state.currentPhase == .background)

    // Clearing final backgrounding flag (occluded) transitions background -> inactive.
    let toRestoredInactive = ScenePhaseMachine.step(
      state: &state, sequence: &seq, event: .occludedChanged(false)
    )
    #expect(toRestoredInactive == .one(.phaseChanged(from: .background, to: .inactive)))
    #expect(state.currentPhase == .inactive)

    // Regaining focus transitions inactive -> active.
    let toActive = ScenePhaseMachine.step(
      state: &state, sequence: &seq, event: .focusChanged(true)
    )
    #expect(toActive == .one(.phaseChanged(from: .inactive, to: .active)))
    #expect(state.currentPhase == .active)

    // Explicit phase forcing transitions directly and deduplicates repeats.
    let forcedBg = ScenePhaseMachine.step(
      state: &state, sequence: &seq, event: .explicitPhase(.background)
    )
    #expect(forcedBg == .two(.phaseChanged(from: .active, to: .background), .flushStorage))
    #expect(
      ScenePhaseMachine.step(state: &state, sequence: &seq, event: .explicitPhase(.background))
        == .none
    )
  }

  @Test("SDL3EventTranslator round-trips window and app background/foreground SDL3 events")
  func sdl3TranslatorLifecycleEvents() {
    var translator = SDL3EventTranslator(activeWindowID: 7)
    #expect(translator.scenePhaseState.currentPhase == .active)

    // Wrong window ID is ignored.
    #expect(translator.translateSynthetic(.windowMinimized(windowID: 99)).events.isEmpty)
    #expect(translator.scenePhaseState.currentPhase == .active)

    // Focus lost -> .inactive.
    let lost = translator.translateSynthetic(.windowFocusLost(windowID: 7))
    #expect(lost.events == [.focusChange(false), .scenePhaseChange(.inactive)])

    // Minimized -> .background; follow-up hidden & occluded coalesce cleanly.
    let minimized = translator.translateSynthetic(.windowMinimized(windowID: 7))
    #expect(minimized.events == [.scenePhaseChange(.background)])
    #expect(minimized.needsRedraw == false)
    #expect(translator.translateSynthetic(.windowHidden(windowID: 7)).events.isEmpty)
    #expect(translator.translateSynthetic(.windowOccluded(windowID: 7)).events.isEmpty)

    // Restoring requires minimized/hidden/occluded all cleared before leaving .background.
    let restored = translator.translateSynthetic(.windowRestored(windowID: 7))
    #expect(restored.events.isEmpty && restored.needsRedraw == true)
    let shown = translator.translateSynthetic(.windowShown(windowID: 7))
    #expect(shown.events.isEmpty && shown.needsRedraw == true)
    let exposed = translator.translateSynthetic(.windowExposed(windowID: 7))
    #expect(exposed.events == [.scenePhaseChange(.inactive)] && exposed.needsRedraw == true)

    // Focus gained -> .active.
    let gained = translator.translateSynthetic(.windowFocusGained(windowID: 7))
    #expect(gained.events == [.focusChange(true), .scenePhaseChange(.active)])

    // App-level SDL_EVENT_WILL_ENTER_BACKGROUND (0x103) and DID_ENTER_FOREGROUND (0x106).
    let willBg = translator.translateSynthetic(.appWillEnterBackground)
    #expect(willBg.events == [.scenePhaseChange(.background)])
    #expect(translator.translateSynthetic(.appWillEnterBackground).events.isEmpty)

    let didFg = translator.translateSynthetic(.appDidEnterForeground)
    #expect(didFg.events == [.scenePhaseChange(.active)] && didFg.needsRedraw == true)

    // Router broadcasts app lifecycle events to all windows and routes window events by ID.
    #expect(SDL3DecodedEvent.appWillEnterBackground.routeTarget == .broadcast)
    #expect(SDL3DecodedEvent.appDidEnterForeground.routeTarget == .broadcast)
    #expect(SDL3DecodedEvent.windowMinimized(windowID: 7).routeTarget == .window(7))
    #expect(SDL3DecodedEvent.windowHidden(windowID: 7).routeTarget == .window(7))
    #expect(SDL3DecodedEvent.windowOccluded(windowID: 7).routeTarget == .window(7))
  }

  @Test("MobileHostAdapter and WebHostAdapter emit coalesced HostEvent.scenePhaseChange edges")
  func mobileAndWebAdapterScenePhases() {
    let mobile = MobileHostAdapter(platform: .iOS)
    #expect(mobile.scenePhase == .active)

    mobile.transitionLifecycle(to: .foregroundInactive)
    #expect(mobile.scenePhase == .inactive)
    mobile.transitionLifecycle(to: .background)
    #expect(mobile.scenePhase == .background)
    // Terminated remains .background -> must not emit duplicate scenePhaseChange(.background).
    mobile.transitionLifecycle(to: .terminated)
    let mobileEvents = mobile.pollEvents()
    let mobilePhases = mobileEvents.compactMap { event -> ScenePhase? in
      if case .scenePhaseChange(let phase) = event { return phase }
      return nil
    }
    #expect(mobilePhases == [.inactive, .background])

    let web = WebHostAdapter()
    #expect(web.scenePhase == .active)
    web.deliverDOMEvent(.visibilityChange(isVisible: false))
    #expect(web.scenePhase == .background)
    web.deliverDOMEvent(.visibilityChange(isVisible: true))
    #expect(web.scenePhase == .inactive)
    web.deliverDOMEvent(.focus)
    #expect(web.scenePhase == .active)
    web.deliverDOMEvent(.blur)
    #expect(web.scenePhase == .inactive)

    let webPhases = web.pollEvents().compactMap { event -> ScenePhase? in
      if case .scenePhaseChange(let phase) = event { return phase }
      return nil
    }
    #expect(webPhases == [.background, .inactive, .active, .inactive])
  }
}
