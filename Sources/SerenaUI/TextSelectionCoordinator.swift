internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

/// `@AppActor` collaborator owning editable `TextField`/`TextEditor` pointer selection drags,
/// read-only `Text` selection state, and glyph-accurate inline link click tracking.
@AppActor
internal final class TextSelectionCoordinator {
  internal var editableDragState: TextSelectionDragState = .idle
  internal var readOnlySelection: ReadOnlyTextSelectionState?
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
    hits: [PickHit],
    actions: [NodeID: ActionRecord],
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else { return }
    guard let record = actions[fieldNodeID], !record.disabled,
      let binding = record.textEditBinding
    else { return }

    let textNodeID = record.textContentNodeID ?? fieldNodeID
    let presentationDelta =
      Self.presentationDelta(for: textNodeID, fieldNodeID: fieldNodeID, in: hits, session: session)
      ?? .zero
    let contentOrigin = Self.currentTextOrigin(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      presentationDelta: presentationDelta,
      session: session
    )

    let (preCancelText, markedRange) = Self.currentEditState(
      for: binding, subtreeCache: subtreeCache
    )
    if markedRange != nil {
      mutateTextEdit(binding, fieldNodeID, false) { _ = $0.cancelComposition() }
    }

    let documentText = Self.currentEditState(for: binding, subtreeCache: subtreeCache).text
    let isSecure = record.textFieldBinding?.isSecure == true
    let committed = session.committedText(for: textNodeID)
    let expectedCommitted = isSecure ? Self.maskedBulletString(for: documentText) : documentText
    let isSynced = committed == expectedCommitted
    let granularity = resolveAndApplyPointerClick(
      pointer: pointer,
      contentOrigin: contentOrigin,
      documentText: documentText,
      committedText: committed,
      preCancelText: preCancelText,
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
        presentationDelta: presentationDelta,
        granularity: granularity
      )
    }
  }

  internal func handleEditablePointerMove(
    _ pointer: PointerEvent,
    hits: [PickHit],
    tables: CommitTableIndex,
    session: AppSession,
    subtreeCache: SubtreeCacheStore
  ) async {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else { return }
    guard
      case .active(let fieldNodeID, let textNodeID, let storedDelta, let granularity) =
        editableDragState
    else { return }
    if let button = pointer.button, button != .primary { return }

    let liveDelta = await Self.resolveLivePresentationDelta(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      hits: hits,
      fallback: storedDelta,
      session: session
    )
    guard
      case .active(let activeField, let activeText, _, let activeGranularity) = editableDragState,
      activeField == fieldNodeID,
      activeText == textNodeID,
      activeGranularity == granularity
    else { return }
    guard
      tables.isEffectivelyInteractive(
        SemanticNodeID(fieldNodeID.rawValue), session: session, subtreeCache: subtreeCache
      ),
      let record = tables.actionsByNodeID[fieldNodeID],
      (record.textContentNodeID ?? fieldNodeID) == textNodeID,
      !record.disabled,
      let binding = record.textEditBinding
    else {
      editableDragState = .idle
      return
    }
    if liveDelta != storedDelta {
      editableDragState = .active(
        fieldNodeID: fieldNodeID,
        textNodeID: textNodeID,
        presentationDelta: liveDelta,
        granularity: granularity
      )
    }

    applyDraggedSelection(
      pointer: pointer,
      fieldNodeID: fieldNodeID,
      textNodeID: textNodeID,
      liveDelta: liveDelta,
      granularity: granularity,
      isSecure: record.textFieldBinding?.isSecure == true,
      binding: binding,
      session: session,
      subtreeCache: subtreeCache,
      tables: tables
    )
  }

  private func resolveAndApplyPointerClick(
    pointer: PointerEvent,
    contentOrigin: SIMD2<Float>,
    documentText: String,
    committedText: String?,
    preCancelText: String,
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
    let localPoint = pointer.position - contentOrigin
    let offset: Int
    if isSecure {
      let fallback = documentText.count * "•".utf8.count
      let rawOffset = session.hitTestText(nodeID: textNodeID, localPoint: localPoint) ?? fallback
      offset = Self.plaintextOffset(fromMaskedByteOffset: rawOffset, in: documentText)
    } else {
      let rawOffset =
        session.hitTestText(nodeID: textNodeID, localPoint: localPoint) ?? documentText.utf8.count
      offset = Self.resolvedClickOffset(
        rawOffset: rawOffset,
        committedText: committedText,
        preCancelText: preCancelText,
        markedRange: markedRange,
        postCancelText: documentText
      )
    }
    return applyTextPointerClick(
      clickCount: pointer.clickCount,
      shiftHeld: pointer.modifiers.contains(.shift),
      byteOffset: offset,
      documentText: documentText,
      isSynced: isSynced,
      isSecure: isSecure,
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      binding: binding,
      session: session,
      mutateTextEdit: mutateTextEdit
    )
  }

  private func applyDraggedSelection(
    pointer: PointerEvent,
    fieldNodeID: NodeID,
    textNodeID: NodeID,
    liveDelta: SIMD2<Float>,
    granularity: TextSelectionDragGranularity,
    isSecure: Bool,
    binding: TextEditBinding,
    session: AppSession,
    subtreeCache: SubtreeCacheStore,
    tables: CommitTableIndex
  ) {
    let documentText = Self.currentEditState(for: binding, subtreeCache: subtreeCache).text
    let expectedCommitted = isSecure ? Self.maskedBulletString(for: documentText) : documentText
    guard !documentText.isEmpty, session.committedText(for: textNodeID) == expectedCommitted else {
      return
    }
    let contentOrigin = Self.currentTextOrigin(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      presentationDelta: liveDelta,
      session: session
    )
    let localPoint = pointer.position - contentOrigin
    guard let rawOffset = session.hitTestText(nodeID: textNodeID, localPoint: localPoint) else {
      return
    }
    let offset =
      isSecure
      ? Self.plaintextOffset(fromMaskedByteOffset: rawOffset, in: documentText)
      : rawOffset
    let selection = Self.extendedDragSelection(
      granularity: granularity,
      liveOffset: offset,
      isSecure: isSecure,
      documentLength: documentText.utf8.count,
      textNodeID: textNodeID,
      session: session
    )
    Self.mutateTextEdit(
      binding: binding, nodeID: fieldNodeID, notifyOnChange: false,
      tables: tables, subtreeCache: subtreeCache
    ) { $0.setSelection(selection) }
  }

  private func applyTextPointerClick(
    clickCount: Int,
    shiftHeld: Bool,
    byteOffset: Int,
    documentText: String,
    isSynced: Bool,
    isSecure: Bool,
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    binding: TextEditBinding,
    session: AppSession,
    mutateTextEdit: (TextEditBinding, NodeID, Bool, (inout TextEdit) -> Void) -> Void
  ) -> TextSelectionDragGranularity {
    if isSecure && clickCount >= 2 {
      let fullRange = 0..<documentText.utf8.count
      mutateTextEdit(binding, fieldNodeID, false) { $0.setSelection(.range(fullRange)) }
      return .line(originRange: fullRange)
    }
    if clickCount >= 3 {
      let lineRange =
        (isSynced ? session.textLineRange(nodeID: textNodeID, byteOffset: byteOffset) : nil)
        ?? Self.lineRange(atByteOffset: byteOffset, in: documentText)
      var resolvedRange = lineRange
      mutateTextEdit(binding, fieldNodeID, false) { edit in
        edit.setSelection(.range(lineRange))
        resolvedRange = edit.selection.range
      }
      return .line(originRange: resolvedRange)
    }
    if clickCount == 2 {
      let wordRange =
        (isSynced ? session.textWordRange(nodeID: textNodeID, byteOffset: byteOffset) : nil)
        ?? TextLayout.wordRange(atByteOffset: byteOffset, in: documentText)
      var resolvedRange = wordRange
      mutateTextEdit(binding, fieldNodeID, false) { edit in
        edit.setSelection(.range(wordRange))
        resolvedRange = edit.selection.range
      }
      return .word(originRange: resolvedRange)
    }
    var resolvedAnchor = byteOffset
    mutateTextEdit(binding, fieldNodeID, false) { edit in
      if shiftHeld {
        let anchor = edit.selection.anchor
        edit.setSelection(TextSelection(anchor: anchor, head: byteOffset))
        resolvedAnchor = edit.selection.anchor
      } else {
        edit.setCaret(byteOffset)
        resolvedAnchor = edit.selection.anchor
      }
    }
    return .character(anchor: resolvedAnchor)
  }
}

// MARK: - Editable Selection Pure Helpers

extension TextSelectionCoordinator {
  private static func resolveLivePresentationDelta(
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    hits: [PickHit],
    fallback: SIMD2<Float>,
    session: AppSession
  ) async -> SIMD2<Float> {
    if let fromHits = presentationDelta(
      for: textNodeID, fieldNodeID: fieldNodeID, in: hits, session: session
    ) {
      return fromHits
    }
    let entries = await session.pipeline.hitEntries
    return presentationDelta(
      for: textNodeID, fieldNodeID: fieldNodeID, in: entries, session: session
    ) ?? fallback
  }

  private static func currentTextOrigin(
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    presentationDelta: SIMD2<Float>,
    session: AppSession
  ) -> SIMD2<Float> {
    let baseOrigin =
      session.textContentOrigin(for: textNodeID)
      ?? session.textContentOrigin(for: fieldNodeID)
      ?? .zero
    return baseOrigin + presentationDelta
  }

  private static func extendedDragSelection(
    granularity: TextSelectionDragGranularity,
    liveOffset: Int,
    isSecure: Bool,
    documentLength: Int,
    textNodeID: NodeID,
    session: AppSession
  ) -> TextSelection {
    switch granularity {
    case .character(let anchor):
      return TextSelection(anchor: anchor, head: liveOffset)
    case .word(let originRange):
      if isSecure { return .range(0..<documentLength) }
      let target =
        session.textWordRange(nodeID: textNodeID, byteOffset: liveOffset)
        ?? (liveOffset..<liveOffset)
      return combinedRangeSelection(origin: originRange, target: target)
    case .line(let originRange):
      if isSecure { return .range(0..<documentLength) }
      let target =
        session.textLineRange(nodeID: textNodeID, byteOffset: liveOffset)
        ?? (liveOffset..<liveOffset)
      return combinedRangeSelection(origin: originRange, target: target)
    }
  }

  private static func currentEditState(
    for binding: TextEditBinding,
    subtreeCache: SubtreeCacheStore
  ) -> (text: String, marked: Range<Int>?) {
    switch binding {
    case .controller(let controller, _):
      return (controller.edit.text, controller.edit.imeState.markedRange)
    case .retained(let id, _):
      guard let edit = subtreeCache.retainedTextEdits[id] else { return ("", nil) }
      return (edit.text, edit.imeState.markedRange)
    }
  }

  private static func presentationDelta(
    for textNodeID: NodeID,
    fieldNodeID: NodeID,
    in hits: [PickHit],
    session: AppSession
  ) -> SIMD2<Float>? {
    if let hit = hits.first(where: { $0.nodeID == textNodeID }),
      let layout = session.lastLayoutRect(for: textNodeID),
      let delta = rectDelta(from: layout, to: hit.rect)
    {
      return delta
    }
    if let hit = hits.first(where: { $0.nodeID == fieldNodeID }),
      let layout = session.lastLayoutRect(for: fieldNodeID),
      let delta = rectDelta(from: layout, to: hit.rect)
    {
      return delta
    }
    return nil
  }

  private static func presentationDelta(
    for textNodeID: NodeID,
    fieldNodeID: NodeID,
    in entries: [HitEntry],
    session: AppSession
  ) -> SIMD2<Float>? {
    if let entry = entries.last(where: { $0.nodeID == textNodeID }),
      let layout = session.lastLayoutRect(for: textNodeID),
      let delta = rectDelta(from: layout, to: entry.rect)
    {
      return delta
    }
    if let entry = entries.last(where: { $0.nodeID == fieldNodeID }),
      let layout = session.lastLayoutRect(for: fieldNodeID),
      let delta = rectDelta(from: layout, to: entry.rect)
    {
      return delta
    }
    return nil
  }

  private static func rectDelta(from layout: LayoutRect, to presented: LayoutRect) -> SIMD2<Float>?
  {
    let dx = presented.x - layout.x
    let dy = presented.y - layout.y
    guard dx.isFinite && dy.isFinite else { return nil }
    return SIMD2(dx, dy)
  }

  private static func resolvedClickOffset(
    rawOffset: Int,
    committedText: String?,
    preCancelText: String,
    markedRange: Range<Int>?,
    postCancelText: String
  ) -> Int {
    let postCount = postCancelText.utf8.count
    guard let markedRange, committedText == preCancelText else {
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
