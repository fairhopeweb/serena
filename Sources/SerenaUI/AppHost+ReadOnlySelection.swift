import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaRuntime
import SerenaText

// MARK: - TextSelectionMode & View Modifier

/// Enables or disables interactive read-only text selection on descendant `Text` views.
@frozen
public enum TextSelectionMode:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case disabled = 0
  case enabled = 1
}

extension View {
  /// Controls whether descendant read-only `Text` views can be selected and copied.
  public func textSelection(_ mode: TextSelectionMode) -> some View {
    environment(\.textSelectionEnabled, mode == .enabled)
  }
}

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
  var onOpen: (@AppActor (String) -> Void)?
  var downPosition: SIMD2<Float>
}

// MARK: - SerenaAppHost Read-Only Selection & Glyph-Accurate Inline Links

extension SerenaAppHost {
  /// Writes `text` to the active `ClipboardStore`, if attached.
  public func setClipboardText(_ text: String) {
    clipboard?.write(.plainText(text))
  }

  /// Currently selected read-only text across one or more sibling selectable `Text` nodes,
  /// joined with `"\n"` across paragraphs, or `nil` when no non-empty read-only selection exists.
  public var selectedReadOnlyText: String? {
    let ranges = resolvedReadOnlySelectionRanges()
    guard !ranges.isEmpty else { return nil }
    var parts: [String] = []
    parts.reserveCapacity(ranges.count)
    for entry in ranges {
      guard let text = session.committedText(for: entry.nodeID) else { continue }
      let slice = Self.utf8Slice(of: text, range: entry.range)
      if !slice.isEmpty {
        parts.append(slice)
      }
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n")
  }

  internal func inlineLink(
    at windowPoint: SIMD2<Float>,
    in nodeID: NodeID,
    hits: [PickHit]
  ) -> TextLinkRange? {
    guard windowPoint.x.isFinite && windowPoint.y.isFinite,
      let record = actionsByNodeID[nodeID],
      !record.disabled,
      !record.textLinkRanges.isEmpty
    else {
      return nil
    }
    let origin = readOnlyTextOrigin(for: nodeID, hits: hits)
    let localPoint = windowPoint - origin
    guard let byteOffset = session.hitTestTextCharacter(nodeID: nodeID, localPoint: localPoint)
    else {
      return nil
    }
    return record.textLinkRanges.first { $0.range.contains(byteOffset) }
  }

  internal func handleReadOnlyAndLinkPointerDown(
    _ pointer: PointerEvent,
    hits: [PickHit]
  ) {
    pendingInlineLink = nil
    let button = pointer.button ?? .primary
    guard button == .primary, pointer.position.x.isFinite && pointer.position.y.isFinite else {
      return
    }

    for hit in hits {
      guard let record = actionsByNodeID[hit.nodeID], !record.disabled else { continue }
      if !record.textLinkRanges.isEmpty,
        let link = inlineLink(at: pointer.position, in: hit.nodeID, hits: hits)
      {
        pendingInlineLink = PendingInlineLinkClick(
          nodeID: hit.nodeID,
          range: link.range,
          url: link.url,
          onOpen: link.onOpen,
          downPosition: pointer.position
        )
        break
      }
    }

    var selectableNodeID: NodeID?
    for hit in hits {
      if let record = actionsByNodeID[hit.nodeID], !record.disabled, record.isTextSelectable {
        selectableNodeID = hit.nodeID
        break
      }
    }
    guard let nodeID = selectableNodeID else {
      if !pointer.modifiers.contains(.shift) {
        clearReadOnlyTextSelection()
      }
      return
    }

    let origin = readOnlyTextOrigin(for: nodeID, hits: hits)
    let localPoint = pointer.position - origin
    let offset = session.hitTestText(nodeID: nodeID, localPoint: localPoint) ?? 0
    applyReadOnlySelectionDown(
      nodeID: nodeID,
      offset: offset,
      clickCount: pointer.clickCount,
      shiftHeld: pointer.modifiers.contains(.shift),
      position: pointer.position
    )
    syncReadOnlySelectionHighlights()
  }

  internal func handleReadOnlySelectionPointerMove(
    _ pointer: PointerEvent,
    hits: [PickHit]
  ) async {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite,
      var state = readOnlyTextSelection,
      state.isDragging
    else {
      return
    }
    if let button = pointer.button, button != .primary {
      return
    }

    let directID = directSelectableNode(in: hits)
    let presentedRects: [NodeID: LayoutRect]
    if directID == nil {
      presentedRects = await liveSelectablePresentedRects()
    } else {
      presentedRects = [:]
    }
    guard
      let targetNodeID = directID
        ?? resolveSelectableNodeForDrag(at: pointer.position, presentedRects: presentedRects)
    else {
      return
    }
    let origin = readOnlyTextOrigin(
      for: targetNodeID, hits: hits, presentedRects: presentedRects
    )
    let localPoint = pointer.position - origin
    guard let liveOffset = session.hitTestText(nodeID: targetNodeID, localPoint: localPoint) else {
      return
    }

    let delta = pointer.position - state.downPosition
    if delta.x * delta.x + delta.y * delta.y > 9.0 {
      state.didDrag = true
    }

    applyDraggedReadOnlyFocus(
      targetNodeID: targetNodeID,
      liveOffset: liveOffset,
      into: &state
    )
    readOnlyTextSelection = state
    syncReadOnlySelectionHighlights()
  }

  internal func handleReadOnlyAndLinkPointerUp(
    _ pointer: PointerEvent,
    hits: [PickHit]
  ) {
    let button = pointer.button ?? .primary
    let hadDragSelection: Bool
    if var state = readOnlyTextSelection, button == .primary {
      hadDragSelection = state.didDrag && selectedReadOnlyText != nil
      state.isDragging = false
      readOnlyTextSelection = state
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
    if let upLink = inlineLink(at: pointer.position, in: pending.nodeID, hits: hits),
      upLink.range == pending.range && upLink.url == pending.url
    {
      pending.onOpen?(pending.url)
    }
  }

  internal func handleReadOnlySelectionKey(_ key: KeyEvent) -> Bool {
    guard readOnlyTextSelection != nil else { return false }
    let mods = key.modifiers
    let cmdOrCtrl = (mods.contains(.meta) || mods.contains(.control)) && !mods.contains(.alt)
    if cmdOrCtrl && key.code == .c && !mods.contains(.shift) && !key.isRepeat {
      if let selected = selectedReadOnlyText, !selected.isEmpty {
        setClipboardText(selected)
        return true
      }
      return false
    }
    if key.code == .escape {
      let hadSelection = !resolvedReadOnlySelectionRanges().isEmpty
      clearReadOnlyTextSelection()
      return hadSelection
    }
    return false
  }

  internal func clearReadOnlyTextSelection() {
    readOnlyTextSelection = nil
    if session.clearReadOnlySelectionHighlights() {
      subtreeCache.tracker.markRootDirty()
      needsPresent = true
    }
  }

  internal func pruneReadOnlySelection(keeping liveNodeIDs: Set<NodeID>) {
    guard let state = readOnlyTextSelection else {
      _ = session.clearReadOnlySelectionHighlights()
      return
    }
    let selectableSet = Set(orderedSelectableTextNodeIDs)
    guard liveNodeIDs.contains(state.anchor.nodeID),
      liveNodeIDs.contains(state.focus.nodeID),
      selectableSet.contains(state.anchor.nodeID),
      selectableSet.contains(state.focus.nodeID)
    else {
      readOnlyTextSelection = nil
      _ = session.clearReadOnlySelectionHighlights()
      return
    }
    syncReadOnlySelectionHighlights(markDirty: false)
  }

  internal func resolvedReadOnlySelectionRanges() -> [(nodeID: NodeID, range: Range<Int>)] {
    guard let state = readOnlyTextSelection else { return [] }
    let ordered = orderedSelectableTextNodeIDs
    guard let aIdx = ordered.firstIndex(of: state.anchor.nodeID),
      let fIdx = ordered.firstIndex(of: state.focus.nodeID)
    else {
      return []
    }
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
      let nid = ordered[idx]
      let len = session.committedText(for: nid)?.utf8.count ?? 0
      guard len > 0 else { continue }
      let lo = idx == startIdx ? min(max(startOff, 0), len) : 0
      let hi = idx == endIdx ? min(max(endOff, 0), len) : len
      if lo < hi {
        out.append((nid, lo..<hi))
      }
    }
    return out
  }

  internal func syncReadOnlySelectionHighlights(markDirty: Bool = true) {
    let ranges = resolvedReadOnlySelectionRanges()
    let color = environment.theme.palette.accent.scaledOpacity(by: 0.32)
    var map: [NodeID: (range: Range<Int>, color: Color)] = [:]
    map.reserveCapacity(ranges.count)
    for entry in ranges {
      map[entry.nodeID] = (entry.range, color)
    }
    if session.setReadOnlySelectionHighlights(map), markDirty {
      subtreeCache.tracker.markRootDirty()
      needsPresent = true
    }
  }
}

extension SerenaAppHost {
  private func applyReadOnlySelectionDown(
    nodeID: NodeID,
    offset: Int,
    clickCount: Int,
    shiftHeld: Bool,
    position: SIMD2<Float>
  ) {
    if shiftHeld, let existing = readOnlyTextSelection {
      readOnlyTextSelection = ReadOnlyTextSelectionState(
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
      let line = session.textLineRange(nodeID: nodeID, byteOffset: offset) ?? offset..<offset
      readOnlyTextSelection = ReadOnlyTextSelectionState(
        anchor: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: line.lowerBound),
        focus: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: line.upperBound),
        isDragging: true,
        granularity: .line(originRange: line),
        downPosition: position,
        didDrag: false
      )
    } else if clickCount == 2 {
      let word = session.textWordRange(nodeID: nodeID, byteOffset: offset) ?? offset..<offset
      readOnlyTextSelection = ReadOnlyTextSelectionState(
        anchor: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: word.lowerBound),
        focus: ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: word.upperBound),
        isDragging: true,
        granularity: .word(originRange: word),
        downPosition: position,
        didDrag: false
      )
    } else {
      let anchor = ReadOnlyTextSelectionAnchor(nodeID: nodeID, byteOffset: offset)
      readOnlyTextSelection = ReadOnlyTextSelectionState(
        anchor: anchor,
        focus: anchor,
        isDragging: true,
        granularity: .character(anchor: offset),
        downPosition: position,
        didDrag: false
      )
    }
  }

  private func applyDraggedReadOnlyFocus(
    targetNodeID: NodeID,
    liveOffset: Int,
    into state: inout ReadOnlyTextSelectionState
  ) {
    if targetNodeID == state.anchor.nodeID {
      switch state.granularity {
      case .character(let anchorOff):
        state.anchor = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: anchorOff)
        state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: liveOffset)
      case .word(let origin):
        let liveWord =
          session.textWordRange(nodeID: targetNodeID, byteOffset: liveOffset)
          ?? liveOffset..<liveOffset
        let lo = min(origin.lowerBound, liveWord.lowerBound)
        let hi = max(origin.upperBound, liveWord.upperBound)
        state.anchor = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: lo)
        state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: hi)
      case .line(let origin):
        let liveLine =
          session.textLineRange(nodeID: targetNodeID, byteOffset: liveOffset)
          ?? liveOffset..<liveOffset
        let lo = min(origin.lowerBound, liveLine.lowerBound)
        let hi = max(origin.upperBound, liveLine.upperBound)
        state.anchor = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: lo)
        state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: hi)
      }
      return
    }
    state.focus = ReadOnlyTextSelectionAnchor(nodeID: targetNodeID, byteOffset: liveOffset)
  }

  private func directSelectableNode(in hits: [PickHit]) -> NodeID? {
    for hit in hits {
      if actionsByNodeID[hit.nodeID]?.isTextSelectable == true,
        actionsByNodeID[hit.nodeID]?.disabled != true
      {
        return hit.nodeID
      }
    }
    return nil
  }

  private func liveSelectablePresentedRects() async -> [NodeID: LayoutRect] {
    guard !orderedSelectableTextNodeIDs.isEmpty else { return [:] }
    let selectableSet = Set(orderedSelectableTextNodeIDs)
    let entries = await session.pipeline.hitEntries
    var rects: [NodeID: LayoutRect] = [:]
    rects.reserveCapacity(selectableSet.count)
    for entry in entries where selectableSet.contains(entry.nodeID) {
      rects[entry.nodeID] = entry.rect
    }
    return rects
  }

  private func resolveSelectableNodeForDrag(
    at position: SIMD2<Float>,
    presentedRects: [NodeID: LayoutRect]
  ) -> NodeID? {
    guard !orderedSelectableTextNodeIDs.isEmpty else { return nil }
    var bestID: NodeID?
    var bestDist = Float.greatestFiniteMagnitude
    for nodeID in orderedSelectableTextNodeIDs {
      guard let rect = presentedRects[nodeID] ?? session.lastLayoutRect(for: nodeID),
        rect.height > 0
      else { continue }
      let dy: Float
      if position.y < rect.y {
        dy = rect.y - position.y
      } else if position.y > rect.y + rect.height {
        dy = position.y - (rect.y + rect.height)
      } else {
        dy = 0
      }
      let dx: Float
      if position.x < rect.x {
        dx = rect.x - position.x
      } else if position.x > rect.x + rect.width {
        dx = position.x - (rect.x + rect.width)
      } else {
        dx = 0
      }
      let dist = dy * 1000.0 + dx
      if dist < bestDist {
        bestDist = dist
        bestID = nodeID
      }
    }
    return bestID
  }

  private func readOnlyTextOrigin(
    for nodeID: NodeID,
    hits: [PickHit],
    presentedRects: [NodeID: LayoutRect] = [:]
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

  internal static func utf8Slice(of text: String, range: Range<Int>) -> String {
    let utf8 = text.utf8
    let total = utf8.count
    let lo = min(max(range.lowerBound, 0), total)
    let hi = min(max(range.upperBound, lo), total)
    guard lo < hi else { return "" }
    let startIdx = utf8.index(utf8.startIndex, offsetBy: lo)
    let endIdx = utf8.index(utf8.startIndex, offsetBy: hi)
    return String(decoding: utf8[startIdx..<endIdx], as: UTF8.self)
  }

  internal func resolveEffectiveLifecycleDiff(
    liveNodeIDs: Set<NodeID>
  ) -> (mounted: [NodeID], unmounted: [NodeID], hidden: Set<NodeID>) {
    let diff = session.lastLifecycleDiff
    let rawMountedSet = Set(diff.mounted)
    let currentlyHidden = session.hiddenCustomNodeIDs
    let prevHidden = hiddenLifecycleNodeIDs

    var effectiveMounted: [NodeID] = []
    for nodeID in diff.mounted where !currentlyHidden.contains(nodeID) {
      effectiveMounted.append(nodeID)
    }
    if !prevHidden.isEmpty {
      for nodeID in prevHidden
      where !currentlyHidden.contains(nodeID) && liveNodeIDs.contains(nodeID)
        && !rawMountedSet.contains(nodeID)
      {
        effectiveMounted.append(nodeID)
      }
    }
    var effectiveUnmounted: [NodeID] = []
    for nodeID in diff.unmounted where !prevHidden.contains(nodeID) {
      effectiveUnmounted.append(nodeID)
    }
    if !currentlyHidden.isEmpty {
      for nodeID in currentlyHidden
      where !prevHidden.contains(nodeID) && !rawMountedSet.contains(nodeID) {
        effectiveUnmounted.append(nodeID)
      }
    }
    hiddenLifecycleNodeIDs = currentlyHidden
    return (effectiveMounted, effectiveUnmounted, currentlyHidden)
  }

  internal static func inlineLinkSemanticID(parent: NodeID, index: Int) -> SemanticNodeID {
    var hash: UInt64 = 14_695_981_039_346_656_037
    hash ^= parent.rawValue
    hash &*= 1_099_511_628_211
    hash ^= UInt64(bitPattern: Int64(index)) &+ 0x9E37_79B9_7F4A_7C15
    hash &*= 1_099_511_628_211
    return SemanticNodeID(hash | 0x8000_0000_0000_0000)
  }
}
