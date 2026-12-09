internal import SerenaA11y
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension SerenaAppHost {
  internal func collectGestureAndInteractionTables(
    from rootNode: LoweredNode,
    matchedEntries: inout [(nodeID: NodeID, spec: MatchedGeometrySpec)]
  ) {
    gestureHost.resetForCommit()
    var stack: [LoweredNode] = [rootNode]
    while let node = stack.popLast() {
      let id = node.descriptor.id
      if let matched = node.matchedGeometry {
        matchedEntries.append((nodeID: id, spec: matched))
      }
      if let reorderContainer = node.reorderContainer {
        gestureHost.reorderContainersByID[reorderContainer.containerID] = reorderContainer
      }
      if let action = node.action {
        if let reorderItem = action.reorderItem {
          gestureHost.reorderItemsByContainerID[reorderItem.containerID, default: []].append(
            (nodeID: id, index: reorderItem.index)
          )
        }
        if !action.disabled, let shortcut = action.keyboardShortcut {
          if let handler = action.onPress ?? Self.firstDescendantPressAction(in: node) {
            gestureHost.orderedKeyboardShortcuts.append((nodeID: id, shortcut: shortcut))
            gestureHost.shortcutActionByNodeID[id] = handler
          }
        }
      }
      for maskNode in node.maskNodes.reversed() {
        stack.append(maskNode)
      }
      for child in node.children.reversed() {
        stack.append(child)
      }
    }
  }

  private static func firstDescendantPressAction(in root: LoweredNode) -> (@AppActor () -> Void)? {
    var stack = Array(root.children.reversed())
    while let node = stack.popLast() {
      if let onPress = node.action?.onPress, node.action?.disabled != true {
        return onPress
      }
      for child in node.children.reversed() {
        stack.append(child)
      }
    }
    return nil
  }

  // MARK: - Keyboard Shortcut Dispatch

  internal func dispatchKeyboardShortcutIfMatched(_ key: KeyEvent) -> Bool {
    guard key.isDown && !key.isRepeat else { return false }
    for entry in gestureHost.orderedKeyboardShortcuts {
      guard entry.shortcut.matches(key) else { continue }
      let semID = SemanticNodeID(entry.nodeID.rawValue)
      guard isEffectivelyInteractive(semID),
        actionsByNodeID[entry.nodeID]?.disabled != true,
        let handler = gestureHost.shortcutActionByNodeID[entry.nodeID]
      else { continue }
      handler()
      return true
    }
    return false
  }

  // MARK: - Drag & Drop Routing

  internal func handleDragDropPointerDown(_ pointer: PointerEvent, hits: [PickHit]) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let draggable = record.draggable
      else { continue }
      gestureHost.dragDropSession = .armed(
        sourceNodeID: hit.nodeID,
        startPos: pointer.position,
        produce: draggable.produce
      )
      return
    }
  }

  internal func handleDragDropPointerMoved(_ pointer: PointerEvent, hits: [PickHit]) {
    switch gestureHost.dragDropSession {
    case .idle:
      return
    case .armed(let src, let startPos, let produce):
      let d = pointer.position - startPos
      guard (d.x * d.x + d.y * d.y) >= 16.0 else { return }
      let payload = produce()
      let targeted = updateDropTargets(payload: payload, previous: [], hits: hits)
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targetedNodeIDs: targeted
      )
    case .dragging(let src, let payload, let previous):
      let targeted = updateDropTargets(payload: payload, previous: previous, hits: hits)
      gestureHost.dragDropSession = .dragging(
        sourceNodeID: src,
        payload: payload,
        targetedNodeIDs: targeted
      )
    }
  }

  internal func handleDragDropPointerUp(_ pointer: PointerEvent, hits: [PickHit]) {
    guard case .dragging(_, let payload, let targeted) = gestureHost.dragDropSession else {
      gestureHost.dragDropSession = .idle
      return
    }
    gestureHost.dragDropSession = .idle
    for id in targeted {
      actionsByNodeID[id]?.dropDestination?.isTargeted?(false)
    }
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      let local = SIMD2<Float>(pointer.position.x - hit.rect.x, pointer.position.y - hit.rect.y)
      if dest.perform([payload], local) {
        return
      }
    }
  }

  private func updateDropTargets(
    payload: AnyDragPayload,
    previous: Set<NodeID>,
    hits: [PickHit]
  ) -> Set<NodeID> {
    var next: Set<NodeID> = []
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
        let dest = record.dropDestination,
        dest.acceptsTypeID == payload.typeID
      else { continue }
      next.insert(hit.nodeID)
    }
    for exited in previous where !next.contains(exited) {
      actionsByNodeID[exited]?.dropDestination?.isTargeted?(false)
    }
    for entered in next where !previous.contains(entered) {
      actionsByNodeID[entered]?.dropDestination?.isTargeted?(true)
    }
    return next
  }

  // MARK: - Reorder Routing

  internal func handleReorderPointerDown(_ pointer: PointerEvent, hits: [PickHit]) {
    guard (pointer.button ?? .primary) == .primary else { return }
    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled,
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

  internal func handleReorderPointerMoved(_ pointer: PointerEvent) {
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

  internal func handleReorderPointerUp(_ pointer: PointerEvent) {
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
      container.onMove(IndexSet(integer: sourceIndex), destination)
    }
  }

  internal func pruneStaleHostInteractionState(keeping liveNodeIDs: Set<NodeID>) {
    hoveredNodeIDs = hoveredNodeIDs.filter { id in
      liveNodeIDs.contains(id) && actionsByNodeID[id]?.onHover != nil
        && actionsByNodeID[id]?.disabled != true
    }
    lastHoverHitNodeIDs = lastHoverHitNodeIDs.filter { liveNodeIDs.contains($0) }
    if let captured = activePointerCaptureNodeID,
      !liveNodeIDs.contains(captured) || actionsByNodeID[captured]?.onPointer == nil
        || actionsByNodeID[captured]?.disabled == true
    {
      activePointerCaptureNodeID = nil
    }
    if let captured = activeScrollGestureNodeID,
      !liveNodeIDs.contains(captured) || actionsByNodeID[captured]?.scrollEnabled != true
        || actionsByNodeID[captured]?.disabled == true
    {
      activeScrollGestureNodeID = nil
    }
    lastVirtualSyncTargetByNodeID = lastVirtualSyncTargetByNodeID.filter { nodeID, target in
      guard liveNodeIDs.contains(nodeID),
        let record = actionsByNodeID[nodeID],
        record.onVirtualScroll != nil
      else { return false }
      return abs(record.virtualScrollBaseOffset - target) <= 1.0
    }
    if case .active(let fieldNodeID, _, _, _) = textSelectionDragState,
      !liveNodeIDs.contains(fieldNodeID) || actionsByNodeID[fieldNodeID]?.textEditBinding == nil
        || actionsByNodeID[fieldNodeID]?.disabled == true
    {
      textSelectionDragState = .idle
    }
  }
}
