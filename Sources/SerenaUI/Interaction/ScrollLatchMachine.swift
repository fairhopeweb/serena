private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime

/// A contact retains its listener through a native momentum tail. A fresh gesture always re-picks.
internal enum ScrollLatchMachine: PureStateMachine {
  struct Owner: Sendable {
    let id: NodeID
    let index: Int
  }
  struct State: Sendable {
    var owner: Owner?
    var phase: ScrollInputPhase?
    var unphasedTime: Double?
  }
  enum Event: Sendable {
    case sample(ScrollEvent)
    case latch(Owner, ScrollEvent)
    case reset
  }

  static func step(state: inout State, event: Event) -> Effects<Owner> {
    switch event {
    case .reset:
      state = State()
      return .none
    case .latch(let owner, let scroll):
      state.owner = owner
      settle(&state, after: scroll)
      return .none
    case .sample(let scroll):
      // Some SDL trackpads emit only wheel updates. Use the same idle interval as
      // the host classifier so one sequence cannot claim every later gesture.
      let stale = state.unphasedTime.map { scroll.timestamp - $0 > 0.25 } ?? false
      if stale || scroll.phase == .mayBegin || scroll.phase == .discrete
        || (scroll.phase == .began && state.phase != .mayBegin)
        || (state.phase == .ended && scroll.phase != .momentum)
      {
        state = State()
      }
      guard let owner = state.owner else { return .none }
      settle(&state, after: scroll)
      return .one(owner)
    }
  }

  private static func settle(_ state: inout State, after scroll: ScrollEvent) {
    if scroll.phase == .cancelled || scroll.phase == .discrete
      || (scroll.phase == .ended && !scroll.hasNativePhases)
      || scroll.momentumPhase == .ended || scroll.momentumPhase == .cancelled
    {
      state = State()
    } else {
      if scroll.phase == .changed, !scroll.hasNativePhases,
        state.phase == nil || state.unphasedTime != nil
      {
        state.unphasedTime = scroll.timestamp
      } else {
        state.unphasedTime = nil
      }
      state.phase = scroll.phase
    }
  }
}

extension PointerArena {
  /// Track the touch-down separately so a following begin belongs to that same contact.
  internal enum ScrollContact {
    case tracking(ScrollTargets)
    case dragging(ScrollTargets)

    var targets: ScrollTargets {
      switch self {
      case .tracking(let targets), .dragging(let targets): targets
      }
    }

    var primary: NodeID { targets.primary }
  }

  internal func interceptScroll(
    _ scroll: ScrollEvent, at timestamp: Double, tables: CommitTableIndex,
    session: AppSession, subtreeCache: SubtreeCacheStore, markNeedsPresent: () -> Void
  ) async -> Bool {
    if case .one(let owner) = ScrollLatchMachine.step(state: &scrollLatch, event: .sample(scroll)) {
      if let handlers = tables.actionsByNodeID[owner.id]?.inputHandlers.scroll,
        handlers.indices.contains(owner.index),
        tables.isEffectivelyInteractive(
          SemanticNodeID(owner.id.rawValue), session: session, subtreeCache: subtreeCache
        )
      {
        _ = handlers[owner.index](scroll)
        return true
      }
      _ = ScrollLatchMachine.step(state: &scrollLatch, event: .reset)
    }
    let result = await session.pipeline.pick(at: scroll.position)
    let hits = tables.effectiveHits(from: result.hits, session: session, subtreeCache: subtreeCache)
    for hit in hits {
      guard let action = tables.actionsByNodeID[hit.nodeID], !action.disabled else { continue }
      for (index, handler) in action.inputHandlers.scroll.enumerated() {
        switch handler(scroll) {
        case .passThrough: continue
        case .consume: break
        case .latchToSelf:
          let owner = ScrollLatchMachine.Owner(id: hit.nodeID, index: index)
          _ = ScrollLatchMachine.step(state: &scrollLatch, event: .latch(owner, scroll))
        }
        await cancelBuiltInScroll(
          at: timestamp, tables: tables, session: session, subtreeCache: subtreeCache,
          markNeedsPresent: markNeedsPresent
        )
        return true
      }
    }
    return false
  }

  internal func cancelLatchedScroll(at timestamp: Double, tables: CommitTableIndex) {
    guard let owner = scrollLatch.owner else { return }
    _ = ScrollLatchMachine.step(state: &scrollLatch, event: .reset)
    guard let handlers = tables.actionsByNodeID[owner.id]?.inputHandlers.scroll,
      handlers.indices.contains(owner.index)
    else { return }
    _ = handlers[owner.index](
      ScrollEvent(
        position: lastPointerPosition ?? .zero, delta: .zero, phase: .cancelled,
        timestamp: timestamp
      ))
  }

  internal func cancelBuiltInScroll(
    at resolvedTime: Double, tables: CommitTableIndex, session: AppSession,
    subtreeCache: SubtreeCacheStore, markNeedsPresent: () -> Void
  ) async {
    if let id = activeSwipeScrollNodeID {
      activeSwipeScrollNodeID = nil
      if cancelSwipeScroll(id, at: resolvedTime, tables: tables, session: session) {
        markNeedsPresent()
      }
    }
    let scrollBucket = subtreeCache.scrollHost
    let previousMomentum = scrollBucket.activeMomentumScrollNodeID
    scrollBucket.activeMomentumScrollNodeID = nil
    if let activeScroll = activeScrollGesture?.primary {
      activeScrollGesture = nil
      await cancelCapturedScrollGesture(
        nodeID: activeScroll, at: resolvedTime, session: session, markNeedsPresent: markNeedsPresent
      )
    }
    if let previousMomentum {
      await cancelActiveMomentumScroll(
        nodeID: previousMomentum, at: resolvedTime,
        session: session, markNeedsPresent: markNeedsPresent
      )
    }
  }
}
