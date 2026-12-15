internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

/// `@AppActor` collaborator owning editable `TextField`/`TextEditor` pointer selection drags,
/// read-only `Text` selection state, and glyph-accurate inline link click tracking.
@AppActor
internal final class TextSelectionCoordinator {
  /// Survives focus changes, including a different controller at the same structural path.
  internal var inputSessionID: UInt64 = 0
  internal var navigationCache: TextNavigation.Cache?
  internal var editableDragState: TextSelectionDragState = .idle
  internal weak var scrollHost: ScrollHostBucket?
  internal var selectionPins: [ListSelectionPins] = []
  internal var readOnlySelection: ReadOnlyTextSelectionState? {
    didSet {
      if oldValue?.anchor.nodeID != readOnlySelection?.anchor.nodeID
        || oldValue?.focus.nodeID != readOnlySelection?.focus.nodeID
        || oldValue?.isDragging != readOnlySelection?.isDragging
      {
        syncSelectionPins()
      }
    }
  }
  internal var pendingInlineLink: PendingInlineLinkClick?

  internal func cancelAllDrags() {
    editableDragState = .idle
    pendingInlineLink = nil
    readOnlySelection?.isDragging = false
  }

  internal func endEditableDragIfPrimary(_ button: PointerButton) {
    if button == .primary {
      editableDragState = .idle
    }
  }

  internal func clearEditableDragIfFocusLost(focusedNodeID: SemanticNodeID?) {
    guard case .active(let fieldNodeID, _, _, _) = editableDragState else {
      return
    }
    if focusedNodeID != SemanticNodeID(fieldNodeID.rawValue) {
      editableDragState = .idle
    }
  }

  internal func handleEditablePointerDown(
    _ pointer: PointerEvent,
    fieldNodeID: NodeID,
    hits: [PickHit], presented: [HitEntry],
    actions: [NodeID: ActionRecord],
    session: AppSession,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else { return }
    guard let record = actions[fieldNodeID], !record.disabled,
      let binding = record.textEditBinding
    else { return }

    guard
      let leaf = Self.hitLeaf(
        record.editableTextLeaves, at: pointer.position, hits: hits, presented: presented,
        session: session)
    else { return }
    let textNodeID = leaf.nodeID
    guard
      let transform = Self.windowToLayout(
        textNodeID: textNodeID, fieldNodeID: fieldNodeID, hits: hits, presented: presented,
        session: session
      ),
      let localPoint = Self.textPoint(
        pointer.position, transform: transform, textNodeID: textNodeID,
        fieldNodeID: fieldNodeID, session: session
      )
    else { return }

    let preCancelText = binding.controller.edit.text
    let markedRange = binding.controller.edit.imeState.markedRange
    if markedRange != nil {
      mutateTextEdit(binding, fieldNodeID, false) { $0.resetIMEComposition() }
    }

    let documentText = binding.controller.edit.text
    let isSecure = record.textFieldBinding?.isSecure == true
    let committed = session.committedText(for: textNodeID)
    let expectedCommitted =
      isSecure
      ? Self.maskedBulletString(for: documentText)
      : Self.utf8Slice(of: documentText, range: leaf.range)
    let leaves = record.editableTextLeaves
    let projection = record.textFieldBinding?.pendingBlocks(
      for: binding.controller.edit, leaves: leaves
    ).map { blocks in
      let index = leaves.firstIndex { $0.nodeID == textNodeID } ?? 0
      return blocks[min(index, blocks.count - 1)]
    }
    let isSynced =
      projection == nil && committed?.utf8.elementsEqual(expectedCommitted.utf8) == true
      && (isSecure || record.editableTextLeaves.last?.range.upperBound == documentText.utf8.count)
    let granularity = resolveAndApplyPointerClick(
      pointer: pointer,
      localPoint: localPoint,
      documentText: documentText,
      committedText: committed,
      leaf: leaves.count > 1 ? leaf : nil, projection: projection,
      preCancelText: preCancelText,
      pendingSpans: record.textFieldBinding?.pendingSpans,
      markedRange: markedRange,
      isSynced: isSynced,
      isSecure: isSecure,
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      binding: binding,
      session: session,
      mutateTextEdit: mutateTextEdit
    )
    if isSynced {
      editableDragState = .active(
        fieldNodeID: fieldNodeID,
        textNodeID: textNodeID,
        windowToLayout: transform,
        granularity: granularity
      )
    }
  }

  internal func handleEditablePointerMove(
    _ pointer: PointerEvent, presented: [HitEntry],
    hits: [PickHit],
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else { return }
    guard
      case .active(let fieldNodeID, let previousID, let storedTransform, let granularity) =
        editableDragState
    else { return }
    if let button = pointer.button, button != .primary { return }

    guard
      tables.isEffectivelyInteractive(
        SemanticNodeID(fieldNodeID.rawValue), session: session, subtreeCache: subtreeCache
      ),
      let record = tables.actionsByNodeID[fieldNodeID],
      record.editableTextLeaves.contains(where: { $0.nodeID == previousID }),
      let leaf = Self.hitLeaf(
        record.editableTextLeaves, at: pointer.position, hits: hits, presented: presented,
        session: session),
      !record.disabled,
      let binding = record.textEditBinding,
      record.textFieldBinding?.matchesMappedDocument == true
    else {
      editableDragState = .idle
      return
    }
    let textNodeID = leaf.nodeID
    guard
      let transform = Self.windowToLayout(
        textNodeID: textNodeID, fieldNodeID: fieldNodeID, hits: hits, presented: presented,
        session: session, fallback: storedTransform
      ),
      let localPoint = Self.textPoint(
        pointer.position, transform: transform, textNodeID: textNodeID,
        fieldNodeID: fieldNodeID, session: session
      )
    else { return }
    if transform != storedTransform || previousID != textNodeID {
      editableDragState = .active(
        fieldNodeID: fieldNodeID, textNodeID: textNodeID, windowToLayout: transform,
        granularity: granularity
      )
    }

    applyDraggedSelection(
      localPoint: localPoint,
      fieldNodeID: fieldNodeID,
      leaf: leaf,
      granularity: granularity,
      isSecure: record.textFieldBinding?.isSecure == true,
      binding: binding,
      session: session,
      subtreeCache: subtreeCache,
      tables: tables
    )
  }

}

extension TextSelectionCoordinator {
  private func resolveAndApplyPointerClick(
    pointer: PointerEvent,
    localPoint: SIMD2<Float>,
    documentText: String,
    committedText: String?,
    leaf: EditableLeafMapping?, projection: EditableBlockPresentation?,
    preCancelText: String,
    pendingSpans: (@AppActor (String) -> [TextSpan])?,
    markedRange: Range<Int>?,
    isSynced: Bool,
    isSecure: Bool,
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    binding: TextEditBinding,
    session: AppSession,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) -> TextSelectionDragGranularity {
    if documentText.isEmpty {
      mutateTextEdit(binding, fieldNodeID, false) { $0.setCaret(0) }
      return .character(anchor: 0)
    }
    let displayedPreedit =
      isSecure
      ? Self.maskedBulletString(for: preCancelText)
      : leaf.map { Self.utf8Slice(of: preCancelText, range: $0.range) } ?? preCancelText
    let mapPreedit =
      markedRange != nil && committedText?.utf8.elementsEqual(displayedPreedit.utf8) == true
    let pending = !isSynced && !mapPreedit
    let activeLeaf =
      mapPreedit
      ? leaf
      : projection.map {
        EditableLeafMapping(nodeID: textNodeID, range: $0.range)
      } ?? leaf
    let source =
      isSecure
      ? Self.maskedBulletString(for: documentText)
      : activeLeaf.map { Self.utf8Slice(of: documentText, range: $0.range) } ?? documentText
    let layout = session.textLayout(
      for: textNodeID, editing: pending ? source : nil,
      spans: pending && !isSecure
        ? projection?.spans ?? pendingSpans?(documentText) ?? binding.controller.edit.textSpans()
        : []
    )
    let hit = layout?.hitTestCaret(point: localPoint)
    // Decode a displayed bullet against the marked document before removing its preedit.
    let hitText = mapPreedit ? preCancelText : documentText
    let rawOffset =
      if isSecure, let hit {
        Self.plaintextOffset(fromMaskedByteOffset: hit.byteOffset, in: hitText)
      } else {
        hit.map { $0.byteOffset + (activeLeaf?.range.lowerBound ?? 0) } ?? hitText.utf8.count
      }
    let offset = Self.resolvedClickOffset(
      rawOffset: rawOffset, preCancelText: preCancelText,
      markedRange: mapPreedit ? markedRange : nil, postCancelText: documentText)
    return applyTextPointerClick(
      clickCount: pointer.clickCount,
      shiftHeld: pointer.modifiers.contains(.shift),
      caret: TextCaret(
        byteOffset: offset,
        affinity: !mapPreedit && !isSecure ? hit?.affinity ?? .downstream : .downstream),
      line: mapPreedit
        ? nil
        : hit.flatMap { caret in
          layout.map { $0.lineRange(for: caret) }.map { activeLeaf?.global($0) ?? $0 }
        },
      documentText: documentText,
      isSecure: isSecure,
      fieldNodeID: fieldNodeID,
      binding: binding,
      mutateTextEdit: mutateTextEdit
    )
  }

  private func applyDraggedSelection(
    localPoint: SIMD2<Float>,
    fieldNodeID: NodeID,
    leaf: EditableLeafMapping,
    granularity: TextSelectionDragGranularity,
    isSecure: Bool,
    binding: TextEditBinding,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    tables: CommitTableIndex
  ) {
    let textNodeID = leaf.nodeID
    let documentText = binding.controller.edit.text
    let expectedCommitted =
      isSecure
      ? Self.maskedBulletString(for: documentText)
      : Self.utf8Slice(of: documentText, range: leaf.range)
    guard !documentText.isEmpty,
      session.committedText(for: textNodeID)?.utf8.elementsEqual(expectedCommitted.utf8) == true
    else {
      return
    }
    guard let layout = session.textLayout(for: textNodeID) else { return }
    let hit = layout.hitTestCaret(point: localPoint)
    let offset =
      isSecure
      ? Self.plaintextOffset(fromMaskedByteOffset: hit.byteOffset, in: documentText)
      : hit.byteOffset + leaf.range.lowerBound
    let selection = Self.extendedDragSelection(
      granularity: granularity,
      caret: isSecure ? TextCaret(byteOffset: offset) : hit,
      layout: layout,
      isSecure: isSecure,
      documentLength: documentText.utf8.count,
      leaf: leaf,
      session: session
    )
    Self.mutateTextEdit(
      binding: binding, nodeID: fieldNodeID, notifyOnChange: false,
      tables: tables, subtreeCache: subtreeCache
    ) {
      let affinity: TextCaretAffinity
      if case .line = granularity, !isSecure {
        affinity = selection.head > selection.anchor ? .upstream : .downstream
      } else {
        affinity = !isSecure && selection.head == offset ? hit.affinity : .downstream
      }
      $0.setSelection(selection, headAffinity: affinity)
    }
  }

  private func applyTextPointerClick(
    clickCount: Int,
    shiftHeld: Bool,
    caret: TextCaret,
    line: Range<Int>?,
    documentText: String,
    isSecure: Bool,
    fieldNodeID: NodeID,
    binding: TextEditBinding,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) -> TextSelectionDragGranularity {
    let byteOffset = caret.byteOffset
    if isSecure && clickCount >= 2 {
      let fullRange = 0..<documentText.utf8.count
      mutateTextEdit(binding, fieldNodeID, false) { $0.setSelection(.range(fullRange)) }
      return .line(originRange: fullRange)
    }
    if clickCount >= 3 {
      let lineRange =
        line ?? Self.lineRange(atByteOffset: byteOffset, in: documentText)
      var resolvedRange = lineRange
      mutateTextEdit(binding, fieldNodeID, false) { edit in
        edit.setSelection(.range(lineRange), headAffinity: .upstream)
        resolvedRange = edit.selection.range
      }
      return .line(originRange: resolvedRange)
    }
    if clickCount == 2 {
      let wordRange =
        TextLayout.wordRange(atByteOffset: byteOffset, in: documentText)
      var resolvedRange = wordRange
      mutateTextEdit(binding, fieldNodeID, false) { edit in
        edit.setSelection(.range(wordRange))
        resolvedRange = edit.selection.range
      }
      return .word(originRange: resolvedRange)
    }
    var resolvedAnchor = byteOffset
    mutateTextEdit(binding, fieldNodeID, false) { edit in
      let anchor = shiftHeld ? edit.selection.anchor : byteOffset
      edit.setSelection(
        TextSelection(anchor: anchor, head: byteOffset), headAffinity: caret.affinity)
      resolvedAnchor = edit.selection.anchor
    }
    return .character(anchor: resolvedAnchor)
  }
}

// MARK: - Editable Selection Pure Helpers

extension TextSelectionCoordinator {
  /// Prefer an actual glyph leaf. In a gutter or outside the editor, choose the closest
  /// visual row, accounting for live scroll and the transform of each presented leaf.
  private static func hitLeaf(
    _ leaves: [EditableLeafMapping], at point: SIMD2<Float>, hits: [PickHit],
    presented: [HitEntry], session: AppSession
  ) -> EditableLeafMapping? {
    guard leaves.count > 1 else { return leaves.first }
    for hit in hits {
      if let leaf = leaves.first(where: { $0.nodeID == hit.nodeID }) { return leaf }
    }
    var distances: [NodeID: Float] = [:]
    for hit in presented {
      guard let local = hit.transform.inverse?.apply(to: point) else { continue }
      distances[hit.nodeID] = max(0, hit.rect.y - local.y, local.y - hit.rect.y - hit.rect.height)
    }
    return leaves.min { a, b in
      (distances[a.nodeID] ?? .infinity) < (distances[b.nodeID] ?? .infinity)
    }
  }

  /// Undo scale/rotation in window space before undoing the presentation offset of the leaf.
  private static func windowToLayout(
    textNodeID: NodeID, fieldNodeID: NodeID, hits: [PickHit], presented: [HitEntry],
    session: AppSession, fallback: HitTransform? = nil
  ) -> HitTransform? {
    let leaf =
      hits.first { $0.nodeID == textNodeID }
      ?? presented.last { $0.nodeID == textNodeID }.map(PickHit.init)
    guard let hit = leaf ?? presented.last(where: { $0.nodeID == fieldNodeID }).map(PickHit.init),
      let layout = session.lastLayoutRect(for: hit.nodeID)
    else { return fallback }
    guard var inverse = hit.transform.inverse else { return nil }
    inverse.tx -= hit.rect.x - layout.x
    inverse.ty -= hit.rect.y - layout.y
    return inverse
  }

  private static func textPoint(
    _ point: SIMD2<Float>, transform: HitTransform, textNodeID: NodeID, fieldNodeID: NodeID,
    session: AppSession
  ) -> SIMD2<Float>? {
    guard
      let origin = session.textContentOrigin(for: textNodeID)
        ?? session.textContentOrigin(for: fieldNodeID)
    else { return nil }
    let local = transform.apply(to: point) - origin
    return local.x.isFinite && local.y.isFinite ? local : nil
  }

  private static func extendedDragSelection(
    granularity: TextSelectionDragGranularity,
    caret: TextCaret,
    layout: TextLayout,
    isSecure: Bool,
    documentLength: Int,
    leaf: EditableLeafMapping,
    session: AppSession
  ) -> TextSelection {
    let liveOffset = caret.byteOffset
    switch granularity {
    case .character(let anchor):
      return TextSelection(anchor: anchor, head: liveOffset + leaf.range.lowerBound)
    case .word(let originRange):
      if isSecure { return .range(0..<documentLength) }
      let target =
        session.textWordRange(nodeID: leaf.nodeID, byteOffset: liveOffset)
        ?? (liveOffset..<liveOffset)
      return combinedRangeSelection(origin: originRange, target: leaf.global(target))
    case .line(let originRange):
      if isSecure { return .range(0..<documentLength) }
      let target = layout.lineRange(for: caret)
      return combinedRangeSelection(origin: originRange, target: leaf.global(target))
    }
  }

  private static func resolvedClickOffset(
    rawOffset: Int,
    preCancelText: String,
    markedRange: Range<Int>?,
    postCancelText: String
  ) -> Int {
    let postCount = postCancelText.utf8.count
    guard let markedRange else {
      return min(max(rawOffset, 0), postCount)
    }
    let preCount = preCancelText.utf8.count
    let restoredCount = max(postCount - max(preCount - markedRange.count, 0), 0)
    let mapped: Int
    if rawOffset <= markedRange.lowerBound {
      mapped = rawOffset
    } else if rawOffset < markedRange.upperBound {
      mapped = markedRange.lowerBound
    } else {
      mapped = rawOffset - markedRange.count + restoredCount
    }
    return min(max(mapped, 0), postCount)
  }

  private static func lineRange(atByteOffset offset: Int, in text: String) -> Range<Int> {
    let utf8 = Array(text.utf8)
    guard !utf8.isEmpty else { return 0..<0 }
    let clamped = min(max(offset, 0), utf8.count)
    let pivot = clamped == utf8.count ? clamped - 1 : clamped
    var start = pivot
    while start > 0 && utf8[start - 1] != 0x0A && utf8[start - 1] != 0x0D { start -= 1 }
    var end = pivot
    while end < utf8.count && utf8[end] != 0x0A && utf8[end] != 0x0D { end += 1 }
    return start..<end
  }

  private static func maskedBulletString(for text: String) -> String {
    String(repeating: "•", count: text.count)
  }

  private static func plaintextOffset(
    fromMaskedByteOffset rawOffset: Int,
    in documentText: String
  ) -> Int {
    let bulletBytes = "•".utf8.count
    guard rawOffset > 0, bulletBytes > 0, !documentText.isEmpty else { return 0 }
    let bulletIndex = rawOffset / bulletBytes
    var idx = documentText.startIndex
    var remaining = bulletIndex
    while remaining > 0 && idx < documentText.endIndex {
      idx = documentText.index(after: idx)
      remaining -= 1
    }
    return documentText.utf8.distance(from: documentText.startIndex, to: idx)
  }

  private static func combinedRangeSelection(
    origin: Range<Int>,
    target: Range<Int>
  ) -> TextSelection {
    if target.lowerBound < origin.lowerBound {
      return TextSelection(anchor: origin.upperBound, head: target.lowerBound)
    }
    return TextSelection(anchor: origin.lowerBound, head: max(origin.upperBound, target.upperBound))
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

  internal static func inlineLinkSemanticID(parent: NodeID, index: Int) -> SemanticNodeID {
    var hash: UInt64 = 14_695_981_039_346_656_037
    hash ^= parent.rawValue
    hash &*= 1_099_511_628_211
    hash ^= UInt64(bitPattern: Int64(index)) &+ 0x9E37_79B9_7F4A_7C15
    hash &*= 1_099_511_628_211
    return SemanticNodeID(hash | 0x8000_0000_0000_0000)
  }
}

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
