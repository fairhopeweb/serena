private import Observation
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

/// Only presentation changes invalidate the owner. Passing over a hint does no layout work.
@AppActor
@Observable
internal final class HelpTooltipState {
  var anchor: LayoutRect?
}

internal enum HelpTooltipMachine: StateMachine {
  static let delay = 0.5

  enum State: Sendable {
    case idle
    case waiting(Attempt, origin: SIMD2<Float>, deadline: Double)
    case shown
  }

  enum Event: Sendable {
    case move(SIMD2<Float>, at: Double)
    case elapsed(Attempt)
    case dismiss
  }

  enum Effect: Sendable {
    case schedule(Attempt)
    case show
    case clear
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .move(let point, let time):
      switch state {
      case .shown: return .none
      case .waiting(_, let origin, _):
        // Tolerate hand jitter, but wait for a pause when traversing a wide control.
        let delta = point - origin
        if delta.x * delta.x + delta.y * delta.y <= 16 { return .none }
      case .idle: break
      }
      let token = sequence.next()
      state = .waiting(token, origin: point, deadline: time + delay)
      return .one(.schedule(token))
    case .elapsed(let token):
      guard case .waiting(token, _, _) = state else { return .none }
      state = .shown
      return .one(.show)
    case .dismiss:
      if case .idle = state { return .none }
      state = .idle
      return .one(.clear)
    }
  }
}

/// One owner per window. A stationary pick may invalidate the owner, never arm another one.
@AppActor
internal final class HelpTooltipController {
  private struct Target {
    let id: NodeID
    let anchor: LayoutRect
    let state: HelpTooltipState

    init?(_ hits: [PickHit], _ actions: [NodeID: ActionRecord]) {
      for hit in hits {
        guard let action = actions[hit.nodeID], !action.disabled, let hint = action.helpTooltip
        else { continue }
        id = hit.nodeID
        state = hint
        // Position in the actual presentation, including scroll translation and transforms.
        let t = hit.transform
        let size = hit.rect.size
        let center = t.apply(to: hit.rect.origin + size / 2)
        let w = abs(t.a) * size.x + abs(t.c) * size.y
        let h = abs(t.b) * size.x + abs(t.d) * size.y
        anchor = LayoutRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        return
      }
      return nil
    }

    func matches(_ other: Target) -> Bool {
      id == other.id && state === other.state
    }
  }

  private var target: Target?
  private var timer: Task<Void, Never>?
  private var machine = StateMachineRunner<HelpTooltipMachine>(initialState: .idle)

  deinit { timer?.cancel() }

  func dismissIfNeeded(for event: HostEvent) {
    guard target != nil else { return }
    switch event {
    case .pointer(let pointer) where pointer.phase == .moved || pointer.phase == .entered: break
    case .themeChange, .accessibilityDisplayChange, .safeAreaChange: break
    default: dismiss()
    }
  }

  func dismiss() {
    guard target != nil else { return }
    send(.dismiss)
  }

  func prune(actions: [NodeID: ActionRecord]) {
    guard let target else { return }
    guard let action = actions[target.id], !action.disabled, action.helpTooltip === target.state
    else { return dismiss() }
  }

  func validate(hits: [PickHit], actions: [NodeID: ActionRecord]) {
    guard let target else { return }
    guard let current = Target(hits, actions), target.matches(current) else { return dismiss() }
    refreshAnchor(current)
  }

  private func refreshAnchor(_ current: Target) {
    guard target?.anchor != current.anchor else { return }
    target = current
    if case .shown = machine.state { current.state.anchor = current.anchor }
  }

  func moved(
    _ point: SIMD2<Float>, hits: [PickHit], actions: [NodeID: ActionRecord],
    at time: Double, live: Bool
  ) {
    guard point.x.isFinite, point.y.isFinite, time.isFinite,
      let current = Target(hits, actions)
    else { return dismiss() }
    if target?.matches(current) != true {
      dismiss()
      target = current
    } else {
      refreshAnchor(current)
    }
    send(.move(point, at: time), live: live)
  }

  /// Explicit timestamps drive headless replay, even when no process clock time passes.
  @discardableResult
  func advance(to time: Double) -> Bool {
    guard case .waiting(let token, _, let deadline) = machine.state, time >= deadline else {
      return false
    }
    send(.elapsed(token))
    return true
  }

  private func send(_ event: HelpTooltipMachine.Event, live: Bool = false) {
    machine.send(event).forEachEffect { effect in
      timer?.cancel()
      timer = nil
      switch effect {
      case .schedule(let token):
        // A parked desktop loop has no frames to advance time. Observation wakes it once.
        guard live else { return }
        let deadline = ContinuousClock.now + .seconds(HelpTooltipMachine.delay)
        timer = Task { @AppActor [weak self] in
          do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
          self?.send(.elapsed(token))
        }
      case .show:
        if let target { target.state.anchor = target.anchor }
      case .clear:
        if target?.state.anchor != nil { target?.state.anchor = nil }
        target = nil
      }
    }
  }
}

extension SerenaAppHost {
  internal func updateHelp(_ pointer: PointerEvent, at time: Double) {
    guard pointer.phase == .moved || pointer.phase == .entered, pointer.button == nil,
      pointerArena.state.phase == .idle, pointerArena.lastPointerPosition == pointer.position
    else { return pointerArena.help.dismiss() }
    pointerArena.help.moved(
      pointer.position, hits: pointerArena.lastHoverHits, actions: tables.actionsByNodeID,
      at: time, live: onWakeNeeded != nil && !environment.isHeadlessSession
    )
  }
}
