internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Gesture, Drag-Drop, & Reorder Routing on PointerArena

extension PointerArena {
  internal func advanceGestures(at resolvedTime: Double, session: AppSession) {
    guard !gestureHost.activeRecognizers.isEmpty else { return }
    let pos = gestureHost.lastPointerPosition
    let lookup = makeSpaceOriginLookup(session: session)
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      _ = entry.recognizer.handle(
        .tick(timestamp: resolvedTime, position: pos, nodeRect: rect),
        spaceOrigin: lookup
      )
      claimHighPriorityGestureIfRecognized(entry)
    }
    gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
  }

  internal func routeContinuousGesture(
    _ input: GestureInput,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession
  ) {
    let candidates = collectGestureCandidates(from: hits, actions: actions)
    let lookup = makeSpaceOriginLookup(session: session)
    for entry in candidates {
      _ = entry.recognizer.handle(input, spaceOrigin: lookup)
    }
  }

  internal func handleGesturesPointer(
    _ pointer: PointerEvent,
    hits: [PickHit],
    at timestamp: Double,
    actions: [NodeID: ActionRecord],
    session: AppSession
  ) {
    let event = PointerEvent(
      position: pointer.position,
      button: pointer.button,
      phase: pointer.phase,
      clickCount: pointer.clickCount,
      modifiers: pointer.modifiers,
      timestamp: timestamp
    )
    gestureHost.lastPointerPosition = event.position
    let lookup = makeSpaceOriginLookup(session: session)

    switch event.phase {
    case .down:
      gestureHost.suppressChildPress = false
      gestureHost.activeRecognizers = collectGestureCandidates(from: hits, actions: actions)
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      handleDragDropPointerDown(event, hits: hits, actions: actions)
      handleReorderPointerDown(event, hits: hits, actions: actions)
    case .moved:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      handleDragDropPointerMoved(event, hits: hits, actions: actions)
      handleReorderPointerMoved(event)
    case .up:
      dispatchPointerToActiveRecognizers(event, hits: hits, lookup: lookup, session: session)
      gestureHost.activeRecognizers.removeAll { $0.recognizer.isTerminal }
      handleDragDropPointerUp(event, hits: hits, actions: actions)
      handleReorderPointerUp(event, session: session)
    case .cancelled:
      for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
        let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
        _ = entry.recognizer.handle(
          .pointer(event, nodeRect: rect, hitNode: false),
          spaceOrigin: lookup
        )
      }
      gestureHost.cancelAll(actions: actions)
    case .entered, .exited:
      break
    }
  }

  private func dispatchPointerToActiveRecognizers(
    _ event: PointerEvent,
    hits: [PickHit],
    lookup: (CoordinateSpace) -> SIMD2<Float>,
    session: AppSession
  ) {
    for entry in gestureHost.activeRecognizers where !entry.recognizer.isTerminal {
      let rect = session.lastLayoutRect(for: entry.nodeID) ?? .zero
      let isHit = hits.contains(where: { $0.nodeID == entry.nodeID })
      _ = entry.recognizer.handle(
        .pointer(event, nodeRect: rect, hitNode: isHit),
        spaceOrigin: lookup
      )
      claimHighPriorityGestureIfRecognized(entry)
    }
  }

  private func claimHighPriorityGestureIfRecognized(_ entry: GestureHostState.ActiveRecognizerEntry)
  {
    guard entry.priority == .high, entry.recognizer.hasRecognized,
      !gestureHost.suppressChildPress
    else { return }
    gestureHost.suppressChildPress = true
    _ = PointerInteractionMachine.step(
      state: &state,
      sequence: &sequence,
      event: .claimHighPriorityGesture(nodeID: entry.nodeID)
    )
  }

  private func collectGestureCandidates(
    from hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) -> [GestureHostState.ActiveRecognizerEntry] {
    var high: [GestureHostState.ActiveRecognizerEntry] = []
    var normal: [GestureHostState.ActiveRecognizerEntry] = []
    var simultaneous: [GestureHostState.ActiveRecognizerEntry] = []

    var blockedDescendants = false
    for hit in hits.reversed() {
      guard let record = actions[hit.nodeID], !record.disabled,
        !record.gestures.isEmpty
      else { continue }
      for (idx, attachment) in record.gestures.enumerated() {
        let includeSelf = attachment.mask.contains(.gesture) && !blockedDescendants
        if includeSelf {
          let recognizer = obtainRecognizer(for: hit.nodeID, index: idx, attachment: attachment)
          let entry = GestureHostState.ActiveRecognizerEntry(
            nodeID: hit.nodeID,
            attachmentIndex: idx,
            priority: attachment.priority,
            recognizer: recognizer
          )
          switch attachment.priority {
          case .high: high.append(entry)
          case .normal: normal.insert(entry, at: 0)
          case .simultaneous: simultaneous.append(entry)
          }
        }
        if !attachment.mask.contains(.subviews) {
          blockedDescendants = true
        }
      }
    }

    var selected: [GestureHostState.ActiveRecognizerEntry] = []
    if let topHigh = high.first {
      selected.append(topHigh)
    } else if let topNormal = normal.first {
      selected.append(topNormal)
    }
    selected.append(contentsOf: simultaneous)
    return selected
  }

  private func obtainRecognizer(
    for nodeID: NodeID,
    index: Int,
    attachment: GestureAttachment
  ) -> any AnyGestureRecognizer {
    let key = GestureHostState.PersistentRecognizerKey(nodeID: nodeID, attachmentIndex: index)
    let fresh = attachment.buildRecognizer()
    if let existing = gestureHost.persistentRecognizers[key], !existing.isTerminal {
      fresh.adoptInFlightState(from: existing)
    }
    gestureHost.persistentRecognizers[key] = fresh
    return fresh
  }

  private func makeSpaceOriginLookup(session: AppSession) -> (CoordinateSpace) -> SIMD2<Float> {
    let spaces = gestureHost.coordinateSpaceNodeIDs
    return { space in
      guard let nodeID = spaces[space], let rect = session.lastLayoutRect(for: nodeID) else {
        return .zero
      }
      return SIMD2(rect.x, rect.y)
    }
  }

  // MARK: - Drag & Drop

  private func handleDragDropPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled, record.draggable != nil else {
        continue
      }
      gestureHost.dragDropSession = .armed(sourceNodeID: hit.nodeID, startPos: pointer.position)
      return
    }
  }

  private func handleDragDropPointerMoved(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    switch gestureHost.dragDropSession {
    case .idle:
      return
    case .armed(let src, let startPos):
      let d = pointer.position - startPos
      guard (d.x * d.x + d.y * d.y) >= 16.0 else { return }
      guard let source = actions[src], !source.disabled, let draggable = source.draggable else {
        gestureHost.dragDropSession = .idle
        return
      }
      let payload = draggable.produce()
      let targeted = updateDropTargets(
        payload: payload, previous: [], hits: hits, actions: actions
      )
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targetedNodeIDs: targeted
      )
    case .dragging(let src, let payload, let previous):
      let targeted = updateDropTargets(
        payload: payload, previous: previous, hits: hits, actions: actions
      )
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targetedNodeIDs: targeted
      )
    }
  }

  private func handleDragDropPointerUp(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    guard case .dragging(_, let payload, let targeted) = gestureHost.dragDropSession else {
      gestureHost.dragDropSession = .idle
      return
    }
    gestureHost.dragDropSession = .idle
    for id in targeted {
      actions[id]?.dropDestination?.isTargeted?(false)
    }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      let local = SIMD2<Float>(pointer.position.x - hit.rect.x, pointer.position.y - hit.rect.y)
      if dest.perform([payload], local) { return }
    }
  }

  private func updateDropTargets(
    payload: AnyDragPayload,
    previous: Set<NodeID>,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) -> Set<NodeID> {
    var next: Set<NodeID> = []
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      next.insert(hit.nodeID)
    }
    for exited in previous where !next.contains(exited) {
      actions[exited]?.dropDestination?.isTargeted?(false)
    }
    for entered in next where !previous.contains(entered) {
      actions[entered]?.dropDestination?.isTargeted?(true)
    }
    return next
  }

  // MARK: - Reorder Routing

  private func handleReorderPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled,
        let item = record.reorderItem,
        gestureHost.reorderContainersByID[item.containerID] != nil
      else { continue }
      gestureHost.reorderDragSession = .armed(
        containerID: item.containerID,
        sourceIndex: item.index,
        startPos: pointer.position
      )
      return
    }
  }

  private func handleReorderPointerMoved(_ pointer: PointerEvent) {
    switch gestureHost.reorderDragSession {
    case .idle:
      return
    case .armed(let cid, let srcIndex, let startPos):
      let d = pointer.position - startPos
      guard (d.x * d.x + d.y * d.y) >= 16.0 else { return }
      gestureHost.reorderDragSession = .dragging(
        containerID: cid,
        sourceIndex: srcIndex,
        currentPos: pointer.position
      )
    case .dragging(let cid, let srcIndex, _):
      gestureHost.reorderDragSession = .dragging(
        containerID: cid,
        sourceIndex: srcIndex,
        currentPos: pointer.position
      )
    }
  }

  private func handleReorderPointerUp(_ pointer: PointerEvent, session: AppSession) {
    guard case .dragging(let cid, let sourceIndex, _) = gestureHost.reorderDragSession else {
      gestureHost.reorderDragSession = .idle
      return
    }
    gestureHost.reorderDragSession = .idle
    guard let container = gestureHost.reorderContainersByID[cid],
      let items = gestureHost.reorderItemsByContainerID[cid],
      !items.isEmpty
    else { return }
    let sorted = items.sorted { $0.index < $1.index }
    let targetPos = pointer.position
    var destination = sorted.count
    for item in sorted {
      guard let rect = session.lastLayoutRect(for: item.nodeID) else { continue }
      let midY = rect.y + rect.height * 0.5
      if targetPos.y < midY {
        destination = item.index
        break
      }
    }
    if destination != sourceIndex && destination != sourceIndex + 1 {
      container.onMove([sourceIndex], destination)
    }
  }
}
