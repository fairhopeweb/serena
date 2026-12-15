import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Testing

@testable import SerenaUI

@Suite("Modal and timed UI interaction machines")
struct ModalInteractionMachineTests {
  @Test("Sheet actions are fenced across presentations; inspection does not consume dismissal")
  @AppActor
  func sheetDismissFencing() {
    let tracker = PresentationDismissTracker()
    let cache = SubtreeCacheStore()
    var session = LoweringSession(environment: .init(), focusedNodeID: nil, cache: cache)
    var inspection = LoweringSession(
      environment: .init(), focusedNodeID: nil, cache: cache, isCommit: false
    )
    var presented = true
    var notifications: [String] = []
    tracker.reconcile(
      contentPath: .root, onDismiss: { notifications.append("first") }, in: &session)
    let dismiss = tracker.dismissAction(
      isCurrentlyPresented: { presented }, setDismissed: { presented = false }
    )
    tracker.reconcile(
      contentPath: .root, onDismiss: { notifications.append("latest") }, in: &session)
    tracker.reconcile(contentPath: nil, onDismiss: nil, in: &inspection)
    dismiss()
    #expect(!presented)
    #expect(notifications == ["latest"])
    #expect(inspection.collectedPostCommitCallbacks.isEmpty)

    presented = true
    tracker.reconcile(
      contentPath: .root, onDismiss: { notifications.append("second") }, in: &session)
    dismiss()
    #expect(presented)
    #expect(notifications == ["latest"])
    PresentationPortalHelpers.enqueuePrunedDismissIfNeeded(tracker, into: &session)
    PresentationPortalHelpers.enqueuePrunedDismissIfNeeded(tracker, into: &session)
    #expect(session.collectedPostCommitCallbacks.count == 1)
    #expect(notifications == ["latest"])
    for callback in session.collectedPostCommitCallbacks { callback() }
    #expect(notifications == ["latest", "second"])
  }

  @Test("A retained sheet backdrop cannot dismiss a different item before the next commit")
  @AppActor
  func sheetBindingSwapBeforeCommit() throws {
    struct Item: Identifiable, Sendable { let id: Int }
    var item: Item? = Item(id: 1)
    var dismissals = 0
    let binding = Binding(get: { item }, set: { item = $0 })
    let view = Text("Host").sheet(
      item: binding, onDismiss: { dismissals += 1 }, content: { Text("Sheet \($0.id)") }
    )
    var session = LoweringSession(environment: .init(), focusedNodeID: nil, cache: .init())
    _ = session.lowerView(view, path: .root, overlayPatch: nil)
    let overlay = try #require(session.collectedPresentationOverlays.first)
    let dismiss = try #require(overlay.node.children.first?.action?.onPress)
    binding.wrappedValue = Item(id: 2)
    dismiss()
    #expect(overlay.escapeHandler.onEscape?() == false)
    #expect(item?.id == 2)
    #expect(dismissals == 0)
    _ = session.lowerView(view, path: .root, overlayPatch: nil)
    let second = try #require(session.collectedPresentationOverlays.last)
    #expect(second.escapeHandler.onEscape?() == true)
    #expect(item == nil)
    #expect(dismissals == 1)
  }

  @Test("Item swaps invalidate the outgoing dismiss action without firing a callback")
  func sheetItemFencing() {
    var machine = StateMachineRunner<PresentationSessionMachine>(initialState: .hidden)
    machine.send(.present(.root.child(0)))
    let first = machine.attempts.current
    let swap = machine.send(.present(.root.child(1)))
    #expect(swap.isEmpty)
    #expect(machine.attempts.current != first)
    let staleDismiss = machine.send(.dismiss(first))
    #expect(staleDismiss.isEmpty)
    let withdrawal = machine.send(.withdraw)
    #expect(withdrawal == .one(.didDismiss))
    #expect(machine.state == .hidden)
  }

  @Test("Typeahead joins inclusive 600 ms input and resets on expiry, clock reversal and close")
  func typeaheadBoundaries() {
    var machine = StateMachineRunner<TypeaheadSelectionMachine>(initialState: .idle)
    #expect(machine.send(.type("A", timestamp: 0)) == .one(.search(prefix: "a", fallback: nil)))
    #expect(machine.send(.type("B", timestamp: 0.6)) == .one(.search(prefix: "ab", fallback: "b")))
    #expect(machine.send(.type("C", timestamp: 1.21)) == .one(.search(prefix: "c", fallback: nil)))
    #expect(machine.send(.type("D", timestamp: 0.5)) == .one(.search(prefix: "d", fallback: nil)))
    machine.send(.type(String(repeating: "Z", count: 100), timestamp: .nan))
    #expect(machine.state == .typing(String(repeating: "z", count: 64), timestamp: 0))
    machine.send(.reset)
    #expect(machine.state == .idle)
  }

  @Test("Picker cycles enabled matches and resumes prefix search from the cycled item")
  @AppActor
  func pickerCycles() {
    let interaction = PickerMenuInteractionState()
    let picker = Picker(selection: .constant(0), options: [])
    let options = ["Apple", "Aardvark", "Apricot", "Azalea"].enumerated().map { index, label in
      ResolvedPickerOption(value: index, labelView: nil, textLabel: label, isDisabled: index == 1)
    }
    let handle = picker.makeOpenMenuKeyHandler(
      options: options, expansion: .constant(true), interaction: interaction,
      onClose: { interaction.reset() }
    )
    #expect(!handle(KeyEvent(code: .a, modifiers: [.meta])))
    #expect(handle(KeyEvent(code: .a)))
    #expect(interaction.highlightedIndex == 0)
    #expect(handle(KeyEvent(code: .a, timestamp: 0.1)))
    #expect(interaction.highlightedIndex == 2)
    #expect(handle(KeyEvent(code: .z, timestamp: 0.2)))
    #expect(interaction.highlightedIndex == 3)
    #expect(interaction.typeahead.state == .typing("az", timestamp: 0.2))
    #expect(handle(KeyEvent(code: .escape)))
    #expect(interaction.highlightedIndex == nil)
    #expect(interaction.typeahead.state == .idle)
  }

  private func pointer(_ phase: PointerPhase, x: Float = 0, time: Double = 0) -> GestureInput {
    let event = PointerEvent(position: SIMD2(x, 0), phase: phase, timestamp: time)
    return .pointer(event, nodeRect: LayoutRect(x: 2), hitNode: true)
  }

  @Test("Tap retention preserves the inter-tap deadline and terminal effects fire once")
  @AppActor
  func tapDeadlines() {
    let first = TapGestureRecognizer(count: 2)
    let origin: (CoordinateSpace) -> SIMD2<Float> = { _ in .zero }
    _ = first.handle(pointer(.down), spaceOrigin: origin)
    _ = first.handle(pointer(.up), spaceOrigin: origin)
    let next = TapGestureRecognizer(count: 2)
    next.adoptInFlightState(from: first)
    let tick = GestureInput.tick(timestamp: 0.451, position: .zero, nodeRect: .init())
    guard case .failed = first.handle(tick, spaceOrigin: origin) else {
      Issue.record("Expected expired multi-tap")
      return
    }
    _ = next.handle(pointer(.down, time: 0.45), spaceOrigin: origin)
    guard case .ended = next.handle(pointer(.up, time: 0.6), spaceOrigin: origin),
      case .none = next.handle(pointer(.up, time: 0.7), spaceOrigin: origin)
    else {
      Issue.record("Expected one recognition at interval boundary")
      return
    }
    #expect(next.isTerminal && next.hasRecognized)
    next.reset()
    #expect(!next.isTerminal && !next.hasRecognized)
  }

  @Test("Long press checks distance before time and drag retains velocity across commits")
  @AppActor
  func pressAndDrag() {
    let origin: (CoordinateSpace) -> SIMD2<Float> = { _ in .zero }
    let press = LongPressGestureRecognizer(minimumDuration: 0.5, maximumDistance: 8)
    _ = press.handle(pointer(.down), spaceOrigin: origin)
    let tick = GestureInput.tick(timestamp: 0.5, position: SIMD2(9, 0), nodeRect: .init())
    guard case .failed = press.handle(tick, spaceOrigin: origin) else {
      Issue.record("An out-of-bounds press must not recognize")
      return
    }
    let drag = DragGestureRecognizer(minimumDistance: 5, coordinateSpace: .local)
    _ = drag.handle(pointer(.down, x: 2), spaceOrigin: origin)
    _ = drag.handle(pointer(.moved, x: 6, time: 0.01), spaceOrigin: origin)
    #expect(!drag.hasRecognized)
    let next = DragGestureRecognizer(minimumDistance: 5, coordinateSpace: .local)
    next.adoptInFlightState(from: drag)
    guard case .ended(let raw) = next.handle(pointer(.up, x: 10, time: 0.02), spaceOrigin: origin),
      let value = raw as? DragGesture.Value
    else {
      Issue.record("Expected drag to cross distance on release")
      return
    }
    #expect(value.startLocation == .zero)
    #expect(value.location == SIMD2(8, 0))
    #expect(abs(value.velocity.x - 400) < 0.01)
    #expect(value.predictedEndTranslation.x > value.translation.x)
  }

  @Test(
    "Continuous gestures retain recognition below threshold and reset after end or cancellation")
  @AppActor
  func continuousGestures() {
    let origin: (CoordinateSpace) -> SIMD2<Float> = { _ in .zero }
    let zoom = MagnifyGestureRecognizer(minimumScaleDelta: 0.25)
    let start = GestureInput.magnify(
      delta: 0.25, position: SIMD2(3, 4), phase: .began, timestamp: 0)
    let end = GestureInput.magnify(delta: -0.25, position: .zero, phase: .ended, timestamp: 1)
    _ = zoom.handle(start, spaceOrigin: origin)
    #expect(zoom.hasRecognized)
    let next = MagnifyGestureRecognizer(minimumScaleDelta: 0.25)
    next.adoptInFlightState(from: zoom)
    guard case .ended(let raw) = next.handle(end, spaceOrigin: origin),
      let value = raw as? MagnifyGesture.Value
    else {
      Issue.record("Expected accumulated magnification")
      return
    }
    #expect(value.magnification == 0.9375)
    #expect(value.startLocation == SIMD2(3, 4))
    #expect(!next.hasRecognized && !next.isTerminal)
    let rotate = RotateGestureRecognizer(minimumAngleDelta: .radians(1))
    let change = GestureInput.rotate(
      delta: .radians(1), position: .zero, phase: .changed, timestamp: 0
    )
    let cancel = GestureInput.rotate(delta: .zero, position: .zero, phase: .cancelled, timestamp: 1)
    _ = rotate.handle(change, spaceOrigin: origin)
    #expect(rotate.hasRecognized)
    _ = rotate.handle(cancel, spaceOrigin: origin)
    #expect(!rotate.hasRecognized && !rotate.isTerminal)
  }

  @Test("Swipe tracks only after slop, cancels to settled offset and closes before a full action")
  @AppActor
  func swipeOwnership() {
    let row = SwipeRowState()
    let coordinator = SwipeContainerCoordinator()
    let config = SwipeRowMachine.Configuration(edge: .leading, width: 240, canPerformPrimary: true)
    func pointerEvent(_ phase: PointerPhase, _ x: Float) -> SwipeRowMachine.Event {
      .pointer(PointerEvent(position: SIMD2(x, 0), phase: phase), config)
    }
    #expect(!row.send(pointerEvent(.down, 0)))
    #expect(!row.send(pointerEvent(.moved, 3)))
    #expect(row.send(pointerEvent(.moved, 4)))
    #expect(row.send(pointerEvent(.up, 44), coordinator: coordinator))
    #expect(row.state.offsetX == 96 && coordinator.openRow === row)
    let scroll = ScrollEvent(position: .zero, delta: SIMD2(25, 0), phase: .began)
    #expect(row.send(.scroll(scroll, config)))
    #expect(row.state.offsetX == 71 && row.state.isTracking)
    let cancel = ScrollEvent(position: .zero, delta: .zero, phase: .cancelled)
    #expect(row.send(.scroll(cancel, config)))
    #expect(row.state.offsetX == 96 && !row.state.isTracking)
    let swipe = ScrollEvent(position: .zero, delta: SIMD2(-60, 0), phase: .discrete)
    var calls = 0
    row.send(.scroll(swipe, config), coordinator: coordinator) {
      #expect(coordinator.openRow == nil && !row.state.isRevealed)
      calls += 1
    }
    #expect(calls == 1)
    #expect(!row.send(.scroll(cancel, config)))
  }
}
