internal import SerenaA11y
internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

// MARK: - Read-Only Selection & Inline Link State

internal struct ReadOnlyTextSelectionAnchor: Equatable {
  var nodeID: NodeID
  var byteOffset: Int
}

internal struct ReadOnlyTextSelectionState: Equatable {
  var anchor: ReadOnlyTextSelectionAnchor
  var focus: ReadOnlyTextSelectionAnchor
  var isDragging: Bool
  var granularity: TextSelectionDragGranularity
  var downPosition: SIMD2<Float>
  var didDrag: Bool
}

internal struct PendingInlineLinkClick {
  var nodeID: NodeID
  var range: Range<Int>
  var url: String
  var downPosition: SIMD2<Float>
}

// MARK: - Read-Only Text Selection & Inline Links

extension TextSelectionCoordinator {
  internal func selectedReadOnlyText(
    orderedSelectableNodeIDs: [NodeID],
    session: AppSession
  ) -> String? {
    let ranges = resolvedReadOnlySelectionRanges(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs,
      session: session
    )
    guard !ranges.isEmpty else { return nil }
    var parts: [String] = []
    parts.reserveCapacity(ranges.count)
    for entry in ranges {
      guard let text = session.committedText(for: entry.nodeID) else { continue }
      let slice = Self.utf8Slice(of: text, range: entry.range)
      if !slice.isEmpty { parts.append(slice) }
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n")
  }

  internal func inlineLink(
    at windowPoint: SIMD2<Float>,
    in nodeID: NodeID,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession
  ) -> TextLinkRange? {
    guard windowPoint.x.isFinite && windowPoint.y.isFinite,
      let record = actions[nodeID],
      !record.disabled,
      !record.textLinkRanges.isEmpty
    else { return nil }
    let origin = Self.readOnlyTextOrigin(for: nodeID, hits: hits, session: session)
    let localPoint = windowPoint - origin
    guard let byteOffset = session.hitTestTextCharacter(nodeID: nodeID, localPoint: localPoint)
    else { return nil }
    return record.textLinkRanges.first { $0.range.contains(byteOffset) }
  }

  internal func handleReadOnlyAndLinkPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    orderedSelectableNodeIDs: [NodeID],
    accentColor: Color,
    session: AppSession,
    markHighlightChanged: () -> Void
  ) -> NodeID? {
    pendingInlineLink = nil
    let button = pointer.button ?? .primary
    guard button == .primary, pointer.position.x.isFinite && pointer.position.y.isFinite else {
      return nil
    }

    for hit in hits {
      guard let record = actions[hit.nodeID], !record.disabled else { continue }
      if !record.textLinkRanges.isEmpty,
        let link = inlineLink(
          at: pointer.position, in: hit.nodeID, hits: hits, actions: actions, session: session
        )
      {
        pendingInlineLink = PendingInlineLinkClick(
          nodeID: hit.nodeID,
          range: link.range,
          url: link.url,
          downPosition: pointer.position
        )
        break
      }
    }

    var selectableNodeID: NodeID?
    for hit in hits {
      if let record = actions[hit.nodeID], !record.disabled, record.isTextSelectable {
        selectableNodeID = hit.nodeID
        break
      }
    }
    guard let nodeID = selectableNodeID else {
      if !pointer.modifiers.contains(.shift) {
        clearReadOnlySelection(session: session, markChanged: markHighlightChanged)
      }
      return nil
    }

    let origin = Self.readOnlyTextOrigin(for: nodeID, hits: hits, session: session)
    let localPoint = pointer.position - origin
    let caret =
      session.hitTestText(nodeID: nodeID, localPoint: localPoint) ?? TextCaret(byteOffset: 0)
    applyReadOnlySelectionDown(
      nodeID: nodeID,
      caret: caret,
      clickCount: pointer.clickCount,
      shiftHeld: pointer.modifiers.contains(.shift),
      position: pointer.position,
      session: session
    )
    syncReadOnlySelectionHighlights(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs,
      accentColor: accentColor,
      session: session,
      markDirty: true,
      markChanged: markHighlightChanged
    )
    return nodeID
  }

  internal func handleReadOnlyPointerMove(
    _ pointer: PointerEvent,
    hits: [PickHit],
    tables: CommitTableIndex,
    accentColor: Color,
    session: AppSession,
    markHighlightChanged: () -> Void
  ) async {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite,
      var state = readOnlySelection,
      state.isDragging
    else { return }
    if let button = pointer.button, button != .primary { return }

    let directID = Self.directSelectableNode(in: hits, actions: tables.actionsByNodeID)
    let presentedRects: [NodeID: LayoutRect] =
      directID == nil
      ? await Self.liveSelectablePresentedRects(tables: tables, session: session)
      : [:]
    guard readOnlySelection == state else { return }
    let orderedSelectableNodeIDs = tables.orderedSelectableTextNodeIDs
    guard
      let targetNodeID = directID
        ?? Self.resolveSelectableNodeForDrag(
          at: pointer.position,
          orderedSelectableNodeIDs: orderedSelectableNodeIDs,
          presentedRects: presentedRects,
          session: session
        )
    else { return }

    let origin = Self.readOnlyTextOrigin(
      for: targetNodeID, hits: hits, presentedRects: presentedRects, session: session
    )
    let localPoint = pointer.position - origin
    guard let caret = session.hitTestText(nodeID: targetNodeID, localPoint: localPoint) else {
      return
    }
    let delta = pointer.position - state.downPosition
    if delta.x * delta.x + delta.y * delta.y > 9.0 {
      state.didDrag = true
    }
    Self.applyDraggedReadOnlyFocus(
      targetNodeID: targetNodeID, caret: caret, session: session, into: &state
    )
    readOnlySelection = state
    syncReadOnlySelectionHighlights(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs,
      accentColor: accentColor,
      session: session,
      markDirty: true,
      markChanged: markHighlightChanged
    )
  }

  internal func handleReadOnlyAndLinkPointerUp(
    _ pointer: PointerEvent,
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    orderedSelectableNodeIDs: [NodeID],
    session: AppSession
  ) {
    let button = pointer.button ?? .primary
    let hadDragSelection: Bool
    if var state = readOnlySelection, button == .primary {
      let hasText =
        selectedReadOnlyText(orderedSelectableNodeIDs: orderedSelectableNodeIDs, session: session)
        != nil
      hadDragSelection = state.didDrag && hasText
      state.isDragging = false
      readOnlySelection = state
    } else {
      hadDragSelection = false
    }

    guard button == .primary, let pending = pendingInlineLink else {
      pendingInlineLink = nil
      return
    }
    pendingInlineLink = nil
    guard !hadDragSelection else { return }

    let delta = pointer.position - pending.downPosition
    guard delta.x * delta.x + delta.y * delta.y <= 36.0 else { return }
    if let upLink = inlineLink(
      at: pointer.position, in: pending.nodeID, hits: hits, actions: actions, session: session
    ),
      upLink.range == pending.range && upLink.url == pending.url
    {
      upLink.onOpen?(upLink.url)
    }
  }

  internal func handleReadOnlySelectionKey(
    _ key: KeyEvent,
    orderedSelectableNodeIDs: [NodeID],
    session: AppSession,
    serialize: (SelectedTextRange) -> ClipboardPayload,
    writeClipboard: (ClipboardPayload) -> Void,
    markHighlightChanged: () -> Void
  ) -> Bool {
    guard readOnlySelection != nil else { return false }
    let mods = key.modifiers
    let cmdOrCtrl = (mods.contains(.meta) || mods.contains(.control)) && !mods.contains(.alt)
    if cmdOrCtrl && key.code == .c && !mods.contains(.shift) && !key.isRepeat {
      if let selected = selectedReadOnlyText(
        orderedSelectableNodeIDs: orderedSelectableNodeIDs, session: session
      ), !selected.isEmpty {
        let segments = resolvedReadOnlySelectionRanges(
          orderedSelectableNodeIDs: orderedSelectableNodeIDs, session: session
        )
        writeClipboard(serialize(.init(text: selected, segments: segments)))
        return true
      }
      return false
    }
    if key.code == .escape {
      let hadSelection = !resolvedReadOnlySelectionRanges(
        orderedSelectableNodeIDs: orderedSelectableNodeIDs, session: session
      ).isEmpty
      clearReadOnlySelection(session: session, markChanged: markHighlightChanged)
      return hadSelection
    }
    return false
  }
}

// MARK: - Selection Ranges & Highlights

extension TextSelectionCoordinator {
  internal func clearReadOnlySelection(session: AppSession, markChanged: () -> Void) {
    readOnlySelection = nil
    if session.clearReadOnlySelectionHighlights() {
      markChanged()
    }
  }

  internal func pruneReadOnlySelection(
    keeping liveNodeIDs: Set<NodeID>,
    orderedSelectableNodeIDs: [NodeID],
    accentColor: Color,
    session: AppSession
  ) {
    guard let state = readOnlySelection else {
      _ = session.clearReadOnlySelectionHighlights()
      return
    }
    let selectableSet = Set(orderedSelectableNodeIDs)
    guard liveNodeIDs.contains(state.anchor.nodeID),
      liveNodeIDs.contains(state.focus.nodeID),
      selectableSet.contains(state.anchor.nodeID),
      selectableSet.contains(state.focus.nodeID)
    else {
      readOnlySelection = nil
      _ = session.clearReadOnlySelectionHighlights()
      return
    }
    syncReadOnlySelectionHighlights(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs,
      accentColor: accentColor,
      session: session,
      markDirty: false,
      markChanged: {}
    )
  }

  internal func resolvedReadOnlySelectionRanges(
    orderedSelectableNodeIDs: [NodeID],
    session: AppSession
  ) -> [(nodeID: NodeID, range: Range<Int>)] {
    guard let state = readOnlySelection else { return [] }
    guard let aIdx = orderedSelectableNodeIDs.firstIndex(of: state.anchor.nodeID),
      let fIdx = orderedSelectableNodeIDs.firstIndex(of: state.focus.nodeID)
    else { return [] }
    if aIdx == fIdx {
      let len = session.committedText(for: state.anchor.nodeID)?.utf8.count ?? 0
      let lo = min(max(min(state.anchor.byteOffset, state.focus.byteOffset), 0), len)
      let hi = min(max(max(state.anchor.byteOffset, state.focus.byteOffset), lo), len)
      guard lo < hi else { return [] }
      return [(state.anchor.nodeID, lo..<hi)]
    }

    let (startIdx, startOff, endIdx, endOff): (Int, Int, Int, Int) =
      aIdx < fIdx
      ? (aIdx, state.anchor.byteOffset, fIdx, state.focus.byteOffset)
      : (fIdx, state.focus.byteOffset, aIdx, state.anchor.byteOffset)

    var out: [(nodeID: NodeID, range: Range<Int>)] = []
    out.reserveCapacity(endIdx - startIdx + 1)
    for idx in startIdx...endIdx {
      let nid = orderedSelectableNodeIDs[idx]
      let len = session.committedText(for: nid)?.utf8.count ?? 0
      guard len > 0 else { continue }
      let lo = idx == startIdx ? min(max(startOff, 0), len) : 0
      let hi = idx == endIdx ? min(max(endOff, 0), len) : len
      if lo < hi { out.append((nid, lo..<hi)) }
    }
    return out
  }

  private func syncReadOnlySelectionHighlights(
    orderedSelectableNodeIDs: [NodeID],
    accentColor: Color,
    session: AppSession,
    markDirty: Bool,
    markChanged: () -> Void
  ) {
    let ranges = resolvedReadOnlySelectionRanges(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs,
      session: session
    )
    let color = accentColor.scaledOpacity(by: 0.32)
    var map: [NodeID: (range: Range<Int>, color: Color)] = [:]
    map.reserveCapacity(ranges.count)
    for entry in ranges { map[entry.nodeID] = (entry.range, color) }
    if session.setReadOnlySelectionHighlights(map), markDirty {
      markChanged()
    }
  }
}

// MARK: - Pointer Anchors & Drag Targets

extension TextSelectionCoordinator {
  private func applyReadOnlySelectionDown(
    nodeID: NodeID,
    caret: TextCaret,
    clickCount: Int,
    shiftHeld: Bool,
    position: SIMD2<Float>,
    session: AppSession
  ) {
    let offset = caret.byteOffset
    if shiftHeld, let existing = readOnlySelection {
      readOnlySelection = ReadOnlyTextSelectionState(
        anchor: existing.anchor,
        focus: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: offset),
        isDragging: true,
        granularity: .character(anchor: existing.anchor.byteOffset),
        downPosition: position,
        didDrag: false
      )
      return
    }
    if clickCount >= 3 {
      let line = session.textLineRange(nodeID: nodeID, caret: caret) ?? offset..<offset
      readOnlySelection = ReadOnlyTextSelectionState(
        anchor: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: line.lowerBound),
        focus: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: line.upperBound),
        isDragging: true,
        granularity: .line(originRange: line),
        downPosition: position,
        didDrag: false
      )
    } else if clickCount == 2 {
      let word = session.textWordRange(nodeID: nodeID, byteOffset: offset) ?? offset..<offset
      readOnlySelection = ReadOnlyTextSelectionState(
        anchor: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: word.lowerBound),
        focus: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: word.upperBound),
        isDragging: true,
        granularity: .word(originRange: word),
        downPosition: position,
        didDrag: false
      )
    } else {
      let anchor = ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: offset)
      readOnlySelection = ReadOnlyTextSelectionState(
        anchor: anchor,
        focus: anchor,
        isDragging: true,
        granularity: .character(anchor: offset),
        downPosition: position,
        didDrag: false
      )
    }
  }

  private static func applyDraggedReadOnlyFocus(
    targetNodeID: NodeID,
    caret: TextCaret,
    session: AppSession,
    into state: inout ReadOnlyTextSelectionState
  ) {
    let liveOffset = caret.byteOffset
    if targetNodeID == state.anchor.nodeID {
      switch state.granularity {
      case .character(let anchorOff):
        state.anchor = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: anchorOff)
        state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: liveOffset)
      case .word(let origin):
        let liveWord =
          session.textWordRange(nodeID: targetNodeID, byteOffset: liveOffset)
          ?? liveOffset..<liveOffset
        state.anchor = ReadOnlyTextSelectionAnchor(
          nodeID: targetNodeID, byteOffset: min(origin.lowerBound, liveWord.lowerBound)
        )
        state.focus = ReadOnlyTextSelectionAnchor(
          nodeID: targetNodeID, byteOffset: max(origin.upperBound, liveWord.upperBound)
        )
      case .line(let origin):
        let liveLine =
          session.textLineRange(nodeID: targetNodeID, caret: caret)
          ?? liveOffset..<liveOffset
        state.anchor = ReadOnlyTextSelectionAnchor(
          nodeID: targetNodeID, byteOffset: min(origin.lowerBound, liveLine.lowerBound)
        )
        state.focus = ReadOnlyTextSelectionAnchor(
          nodeID: targetNodeID, byteOffset: max(origin.upperBound, liveLine.upperBound)
        )
      }
      return
    }
    state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: liveOffset)
  }

  private static func directSelectableNode(
    in hits: [PickHit],
    actions: [NodeID: ActionRecord]
  ) -> NodeID? {
    for hit in hits {
      if actions[hit.nodeID]?.isTextSelectable == true, actions[hit.nodeID]?.disabled != true {
        return hit.nodeID
      }
    }
    return nil
  }

  private static func liveSelectablePresentedRects(
    tables: CommitTableIndex,
    session: AppSession
  ) async -> [NodeID: LayoutRect] {
    guard !tables.orderedSelectableTextNodeIDs.isEmpty else { return [:] }
    let entries = await session.pipeline.hitEntries
    let selectableSet = Set(tables.orderedSelectableTextNodeIDs)
    var rects: [NodeID: LayoutRect] = [:]
    rects.reserveCapacity(selectableSet.count)
    for entry in entries where selectableSet.contains(entry.nodeID) {
      rects[entry.nodeID] = entry.rect
    }
    return rects
  }

  private static func resolveSelectableNodeForDrag(
    at position: SIMD2<Float>,
    orderedSelectableNodeIDs: [NodeID],
    presentedRects: [NodeID: LayoutRect],
    session: AppSession
  ) -> NodeID? {
    guard !orderedSelectableNodeIDs.isEmpty else { return nil }
    var bestID: NodeID?
    var bestDist = Float.greatestFiniteMagnitude
    for nodeID in orderedSelectableNodeIDs {
      guard let rect = presentedRects[nodeID] ?? session.lastLayoutRect(for: nodeID),
        rect.height > 0
      else { continue }
      let dy: Float =
        if position.y < rect.y {
          rect.y - position.y
        } else if position.y > rect.y + rect.height {
          position.y - (rect.y + rect.height)
        } else {
          0
        }
      let dx: Float =
        if position.x < rect.x {
          rect.x - position.x
        } else if position.x > rect.x + rect.width {
          position.x - (rect.x + rect.width)
        } else {
          0
        }
      let dist = dy * 1000.0 + dx
      if dist < bestDist {
        bestDist = dist
        bestID = nodeID
      }
    }
    return bestID
  }

  private static func readOnlyTextOrigin(
    for nodeID: NodeID,
    hits: [PickHit],
    presentedRects: [NodeID: LayoutRect] = [:],
    session: AppSession
  ) -> SIMD2<Float> {
    let baseOrigin = session.textContentOrigin(for: nodeID) ?? .zero
    if let presented = hits.first(where: { $0.nodeID == nodeID })?.rect ?? presentedRects[nodeID],
      let layoutRect = session.lastLayoutRect(for: nodeID)
    {
      let dx = presented.x - layoutRect.x
      let dy = presented.y - layoutRect.y
      if dx.isFinite && dy.isFinite {
        return SIMD2(baseOrigin.x + dx, baseOrigin.y + dy)
      }
    }
    return baseOrigin
  }
}
