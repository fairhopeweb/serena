import SerenaCore
import SerenaHostSPI
import Testing

@testable import SerenaUI

@Suite("PointerInteractionMachine State Machine Tests")
struct PointerInteractionMachineTests {
  @Test("Pointer down advances Attempt fencing token and sets capture and swipe candidates")
  func pointerDownClaimsOwnershipAndAttempt() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    let effects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: SIMD2(10, 20),
        button: .primary,
        captureNodeID: NodeID(100),
        swipeCandidates: [NodeID(200), NodeID(201)]
      )
    )

    #expect(effects == .none)
    #expect(state.activeAttempt == Attempt(rawValue: 1))
    #expect(
      state.phase == .down(attempt: Attempt(rawValue: 1), button: .primary, position: SIMD2(10, 20))
    )
    #expect(state.pointerCaptureNodeID == NodeID(100))
    #expect(state.swipeCandidates == [NodeID(200), NodeID(201)])
    #expect(state.swipeOwnerNodeID == nil)
    #expect(!state.suppressChildPress)
  }

  @Test("Secondary pointer down ignores capture and swipe candidates")
  func secondaryButtonDoesNotCaptureOrArmSwipe() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    let effects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: SIMD2(5, 5),
        button: .secondary,
        captureNodeID: NodeID(100),
        swipeCandidates: [NodeID(200)]
      )
    )

    #expect(effects == .none)
    #expect(state.pointerCaptureNodeID == nil)
    #expect(state.swipeCandidates.isEmpty)
  }

  @Test("Swipe preemption cancels unowned candidates, clears pointer capture, and cancels drag")
  func swipePreemptionCancelsCompetingPipelines() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: SIMD2(50, 50),
        button: .primary,
        captureNodeID: NodeID(10),
        swipeCandidates: [NodeID(20), NodeID(21), NodeID(22)]
      )
    )

    let effects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .claimSwipe(nodeID: NodeID(21))
    )

    #expect(state.activeAttempt == Attempt(rawValue: 2))
    #expect(state.phase == .swipeCaptured(attempt: Attempt(rawValue: 2), owner: NodeID(21)))
    #expect(state.swipeOwnerNodeID == NodeID(21))
    #expect(state.swipeCandidates.isEmpty)
    #expect(state.pointerCaptureNodeID == nil)
    #expect(
      effects
        == .three(
          .cancelSwipeNodes([NodeID(20), NodeID(22)]), .cancelDrag, .clearTextSelectionDrag
        )
    )
  }

  @Test("High-priority gesture claim sets suppressChildPress and resets on next down")
  func highPriorityGestureSuppressesChildPressUntilNextDown() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: .zero, button: .primary, captureNodeID: nil, swipeCandidates: [])
    )
    let claimEffects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .claimHighPriorityGesture(nodeID: NodeID(42))
    )
    #expect(claimEffects == .none)
    #expect(state.suppressChildPress)
    #expect(state.phase == .highPriorityGesture(attempt: Attempt(rawValue: 2), owner: NodeID(42)))

    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: .zero, button: .primary, captureNodeID: nil, swipeCandidates: [])
    )
    #expect(!state.suppressChildPress)
    #expect(state.activeAttempt == Attempt(rawValue: 3))
  }

  @Test("Multi-tap tracking fires within 0.4s window and resets after timeout or trigger")
  func multiTapWindowAndReset() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()
    let target = NodeID(77)

    let e1 = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .recordMultiTap(nodeID: target, requiredCount: 2, timestamp: 1.0)
    )
    #expect(e1 == .none)
    #expect(state.tapTrackerByNodeID[target] == .init(count: 1, lastTimestamp: 1.0))

    // Timeout (> 0.4s) resets count back to 1 instead of firing.
    let e2 = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .recordMultiTap(nodeID: target, requiredCount: 2, timestamp: 1.5)
    )
    #expect(e2 == .none)
    #expect(state.tapTrackerByNodeID[target] == .init(count: 1, lastTimestamp: 1.5))

    // Second tap within 0.4s triggers multi-tap and clears tracker.
    let e3 = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .recordMultiTap(nodeID: target, requiredCount: 2, timestamp: 1.8)
    )
    #expect(e3 == .one(.triggerMultiTap(target)))
    #expect(state.tapTrackerByNodeID[target] == nil)
  }

  @Test("Cancel clears all ownership and emits swipe, drag, and text selection cancellation")
  func cancelClearsAllOwnership() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: SIMD2(1, 2),
        button: .primary,
        captureNodeID: NodeID(1),
        swipeCandidates: [NodeID(2)]
      )
    )
    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .claimSwipe(nodeID: NodeID(2))
    )

    let cancelEffects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .cancel
    )

    #expect(state.phase == .idle)
    #expect(state.pointerCaptureNodeID == nil)
    #expect(state.swipeOwnerNodeID == nil)
    #expect(state.swipeCandidates.isEmpty)
    #expect(!state.suppressChildPress)
    #expect(
      cancelEffects
        == .three(.cancelSwipeNodes([NodeID(2)]), .cancelDrag, .clearTextSelectionDrag)
    )
  }

  @Test("Prune removes dead or capability-stripped nodes across capture, swipe, and multi-tap")
  func pruneRemovesStaleNodes() {
    var state = PointerInteractionMachine.State()
    var seq = AttemptSequence()

    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .pointerDown(
        position: .zero,
        button: .primary,
        captureNodeID: NodeID(1),
        swipeCandidates: [NodeID(2), NodeID(3)]
      )
    )
    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .recordMultiTap(nodeID: NodeID(4), requiredCount: 3, timestamp: 0.1)
    )

    let effects = PointerInteractionMachine.step(
      state: &state,
      sequence: &seq,
      event: .prune(
        liveNodeIDs: [NodeID(1), NodeID(2), NodeID(4)],
        pointerCapableIDs: [],
        swipeCapableIDs: [NodeID(2)],
        multiTapCapableIDs: []
      )
    )

    #expect(effects == .none)
    #expect(state.pointerCaptureNodeID == nil)
    #expect(state.swipeCandidates == [NodeID(2)])
    #expect(state.tapTrackerByNodeID.isEmpty)
  }
}
