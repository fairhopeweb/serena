import SerenaCore
import SerenaRender
import Testing

@Suite("Surface presentation and bounded window recovery")
struct SurfaceLifecycleTests {
  @Test("Only an optimal presentation establishes a retained baseline")
  func retainedContents() {
    var state = SurfaceLifecycleMachine.State.unconfigured
    state.send(.frame(.presented))
    #expect(!state.isConfigured)
    #expect(state.needsFreshPresent)
    state.send(.configured(width: 64, height: 48))
    #expect(state.needsFreshPresent)
    for status: SurfaceFrameStatus in [.skippedOccluded, .suboptimalPresented, .needsReconfigure] {
      state.send(.frame(.presented))
      #expect(!state.needsFreshPresent)
      state.send(.frame(status))
      #expect(state.needsFreshPresent)
      #expect(state.isConfigured)
      #expect(state.width == 64 && state.height == 48)
    }
    state.send(.frame(.presented))
    state.send(.configured(width: 64, height: 48))
    #expect(state.needsFreshPresent)
    state.send(.frame(.presented))
    state.send(.invalidate)
    #expect(state.needsFreshPresent)
  }

  @Test("Consuming a resize does not reset the consecutive retry budget")
  func retryBudget() {
    var state = SurfaceLifecycleMachine.State.window(paused: false, recovery: .idle)
    for count in 1...8 {
      let effects = state.send(.frame(.needsReconfigure))
      #expect(effects == .one(.retryReconfigure(count)))
      #expect(state.pendingReconfigure)
      state.send(.visibility(paused: false))
      state.send(.reconfigureConsumed)
      #expect(!state.pendingReconfigure)
    }
    let exhausted = state.send(.frame(.needsReconfigure))
    #expect(exhausted.isEmpty)
    #expect(!state.pendingReconfigure)
    state.send(.resetRetries)
    let retry = state.send(.frame(.needsReconfigure))
    #expect(retry == .one(.retryReconfigure(1)))
  }

  @Test("Pause, software frames and successful or occluded presents end recovery")
  func windowRecovery() {
    var state = SurfaceLifecycleMachine.State.window(paused: false, recovery: .idle)
    for status: SurfaceFrameStatus in [.skippedOccluded, .suboptimalPresented, .presented] {
      let retry = state.send(.frame(.needsReconfigure))
      #expect(retry == .one(.retryReconfigure(1)))
      state.send(.frame(status))
      #expect(!state.pendingReconfigure)
    }
    state.send(.frame(.needsReconfigure))
    state.send(.visibility(paused: true))
    #expect(state.isPaused && !state.pendingReconfigure)
    let paused = state.send(.frame(.needsReconfigure))
    #expect(paused.isEmpty)
    state.send(.visibility(paused: false))
    let software = state.send(.frame(.needsReconfigure, hardware: false))
    #expect(software.isEmpty && !state.pendingReconfigure)
    let resumed = state.send(.frame(.needsReconfigure))
    #expect(resumed == .one(.retryReconfigure(1)))
  }
}
