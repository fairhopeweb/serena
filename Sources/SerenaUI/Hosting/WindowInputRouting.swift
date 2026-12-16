private import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaRuntime

extension CommitTableIndex {
  internal func registerInput(_ action: ActionRecord, id: NodeID) {
    actionsByNodeID[id] = action
    if action.onVirtualScroll != nil { virtualScrollNodeIDs.append(id) }
    guard !action.disabled else { return }
    if action.hasHover
      || action.textLinkRanges.contains(where: {
        $0.hover != nil || $0.hasHoverPaint
      })
    {
      hasHoverHandlers = true
    }
    if action.onScrollSwipe != nil { hasSwipeHandlers = true }
    guard let handlers = action.interactionExtras?.inputHandlers else { return }
    if handlers.hasWindowHandlers { orderedWindowInputNodeIDs.append(id) }
    if handlers.hasHover { hasHoverHandlers = true }
    if !handlers.scroll.isEmpty { hasScrollHandlers = true }
  }

  internal func visitWindowInput(
    session: AppSession, subtreeCache: SubtreeCacheStore,
    until consumed: (InputHandlers) -> Bool
  ) -> Bool {
    for id in orderedWindowInputNodeIDs {
      guard
        isEffectivelyInteractive(
          SemanticNodeID(id.rawValue), session: session, subtreeCache: subtreeCache
        ), let action = actionsByNodeID[id], !action.disabled
      else { continue }
      if consumed(action.inputHandlers) { return true }
    }
    return false
  }
}

extension SerenaAppHost {
  package var interceptsScrollEvents: Bool { tables.hasScrollHandlers || tables.hasSwipeHandlers }

  internal func updateHeldModifiers(_ flags: KeyModifiers) {
    guard environment.heldModifiers != flags else { return }
    environment.heldModifiers = flags
    subtreeCache.tracker.markRootDirty()
    _ = tables.visitWindowInput(session: session, subtreeCache: subtreeCache) { handlers in
      for action in handlers.modifiers { action(flags) }
      return false
    }
    notifyWakeNeeded()
  }

  internal func interceptsPointerDown(_ event: PointerEvent) -> Bool {
    tables.visitWindowInput(session: session, subtreeCache: subtreeCache) { handlers in
      handlers.pointers.contains { $0(event) == .consume }
    }
  }
}
