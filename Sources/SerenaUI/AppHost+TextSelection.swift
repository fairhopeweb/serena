import SerenaA11y
import SerenaEdit
import SerenaHost
import SerenaLayout
import SerenaRuntime
import SerenaText

/// Interactive pointer click, shift-click, double/triple-click, and drag selection for `TextField`.
extension SerenaAppHost {
  internal func clearTextSelectionDragIfFocusLost() {
    guard case .active(let fieldNodeID, _, _, _) = textSelectionDragState else {
      return
    }
    if focusState.focusedNodeID != SemanticNodeID(fieldNodeID.rawValue) {
      textSelectionDragState = .idle
    }
  }

  internal func handleTextFieldPointerDown(
    _ pointer: PointerEvent,
    fieldNodeID: NodeID,
    hits: [PickHit]
  ) {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else {
      return
    }
    guard let record = actionsByNodeID[fieldNodeID],
      !record.disabled,
      let binding = record.textEditBinding
    else {
      return
    }
    let textNodeID = record.textContentNodeID ?? fieldNodeID
    let presentationDelta =
      Self.presentationDelta(
        for: textNodeID,
        fieldNodeID: fieldNodeID,
        in: hits,
        session: session
      ) ?? .zero
    let contentOrigin = currentTextOrigin(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      presentationDelta: presentationDelta
    )

    let (preCancelText, markedRange) = currentEditState(for: binding)
    if markedRange != nil {
      mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
        _ = edit.cancelComposition()
      }
    }

    let documentText = currentDocumentText(for: binding)
    let committed = session.committedText(for: textNodeID)
    let isSynced = committed == documentText
    let granularity = resolveAndApplyPointerClick(
      pointer: pointer,
      contentOrigin: contentOrigin,
      documentText: documentText,
      committedText: committed,
      preCancelText: preCancelText,
      markedRange: markedRange,
      isSynced: isSynced,
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      binding: binding
    )
    if isSynced {
      textSelectionDragState = .active(
        fieldNodeID: fieldNodeID,
        textNodeID: textNodeID,
        presentationDelta: presentationDelta,
        granularity: granularity
      )
    }
  }

  private func resolveAndApplyPointerClick(
    pointer: PointerEvent,
    contentOrigin: SIMD2<Float>,
    documentText: String,
    committedText: String?,
    preCancelText: String,
    markedRange: Range<Int>?,
    isSynced: Bool,
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    binding: TextEditBinding
  ) -> TextSelectionDragGranularity {
    if documentText.isEmpty {
      mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
        edit.setCaret(0)
      }
      return .character(anchor: 0)
    }
    let localPoint = pointer.position - contentOrigin
    let rawOffset =
      session.hitTestText(nodeID: textNodeID, localPoint: localPoint) ?? documentText.utf8.count
    let offset = Self.resolvedClickOffset(
      rawOffset: rawOffset,
      committedText: committedText,
      preCancelText: preCancelText,
      markedRange: markedRange,
      postCancelText: documentText
    )
    return applyTextPointerClick(
      clickCount: pointer.clickCount,
      shiftHeld: pointer.modifiers.contains(.shift),
      byteOffset: offset,
      documentText: documentText,
      isSynced: isSynced,
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      binding: binding
    )
  }

  internal func handleTextFieldPointerMove(_ pointer: PointerEvent, hits: [PickHit]) async {
    guard pointer.position.x.isFinite && pointer.position.y.isFinite else {
      return
    }
    guard
      case .active(
        let fieldNodeID,
        let textNodeID,
        let storedDelta,
        let granularity
      ) = textSelectionDragState
    else {
      return
    }
    if let button = pointer.button, button != .primary {
      return
    }

    let liveDelta = await resolveLivePresentationDelta(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      hits: hits,
      fallback: storedDelta
    )
    guard
      case .active(
        let activeField,
        let activeText,
        _,
        let activeGranularity
      ) = textSelectionDragState,
      activeField == fieldNodeID,
      activeText == textNodeID,
      activeGranularity == granularity
    else {
      return
    }
    guard isEffectivelyInteractive(SemanticNodeID(fieldNodeID.rawValue)),
      let record = actionsByNodeID[fieldNodeID],
      !record.disabled,
      let binding = record.textEditBinding
    else {
      textSelectionDragState = .idle
      return
    }
    if liveDelta != storedDelta {
      textSelectionDragState = .active(
        fieldNodeID: fieldNodeID,
        textNodeID: textNodeID,
        presentationDelta: liveDelta,
        granularity: granularity
      )
    }

    let documentText = currentDocumentText(for: binding)
    guard !documentText.isEmpty, session.committedText(for: textNodeID) == documentText else {
      return
    }
    let contentOrigin = currentTextOrigin(
      textNodeID: textNodeID,
      fieldNodeID: fieldNodeID,
      presentationDelta: liveDelta
    )
    let localPoint = pointer.position - contentOrigin
    guard let offset = session.hitTestText(nodeID: textNodeID, localPoint: localPoint) else {
      return
    }
    let selection = extendedDragSelection(
      granularity: granularity,
      liveOffset: offset,
      textNodeID: textNodeID
    )
    mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
      edit.setSelection(selection)
    }
  }

  private func resolveLivePresentationDelta(
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    hits: [PickHit],
    fallback: SIMD2<Float>
  ) async -> SIMD2<Float> {
    if let fromHits = Self.presentationDelta(
      for: textNodeID,
      fieldNodeID: fieldNodeID,
      in: hits,
      session: session
    ) {
      return fromHits
    }
    let entries = await session.pipeline.hitEntries
    return Self.presentationDelta(
      for: textNodeID,
      fieldNodeID: fieldNodeID,
      in: entries,
      session: session
    ) ?? fallback
  }

  private func currentTextOrigin(
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    presentationDelta: SIMD2<Float>
  ) -> SIMD2<Float> {
    let baseOrigin =
      session.textContentOrigin(for: textNodeID)
      ?? session.textContentOrigin(for: fieldNodeID)
      ?? .zero
    return baseOrigin + presentationDelta
  }

  private func applyTextPointerClick(
    clickCount: Int,
    shiftHeld: Bool,
    byteOffset: Int,
    documentText: String,
    isSynced: Bool,
    textNodeID: NodeID,
    fieldNodeID: NodeID,
    binding: TextEditBinding
  ) -> TextSelectionDragGranularity {
    if clickCount >= 3 {
      let lineRange =
        (isSynced ? session.textLineRange(nodeID: textNodeID, byteOffset: byteOffset) : nil)
        ?? Self.lineRange(atByteOffset: byteOffset, in: documentText)
      var resolvedRange = lineRange
      mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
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
      mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
        edit.setSelection(.range(wordRange))
        resolvedRange = edit.selection.range
      }
      return .word(originRange: resolvedRange)
    }
    var resolvedAnchor = byteOffset
    mutateTextEdit(binding: binding, nodeID: fieldNodeID, notifyOnChange: false) { edit in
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

  private func extendedDragSelection(
    granularity: TextSelectionDragGranularity,
    liveOffset: Int,
    textNodeID: NodeID
  ) -> TextSelection {
    switch granularity {
    case .character(let anchor):
      return TextSelection(anchor: anchor, head: liveOffset)
    case .word(let originRange):
      let target =
        session.textWordRange(nodeID: textNodeID, byteOffset: liveOffset)
        ?? (liveOffset..<liveOffset)
      return Self.combinedRangeSelection(origin: originRange, target: target)
    case .line(let originRange):
      let target =
        session.textLineRange(nodeID: textNodeID, byteOffset: liveOffset)
        ?? (liveOffset..<liveOffset)
      return Self.combinedRangeSelection(origin: originRange, target: target)
    }
  }

  private func currentEditState(for binding: TextEditBinding) -> (text: String, marked: Range<Int>?)
  {
    switch binding {
    case .controller(let controller, _):
      return (controller.edit.text, controller.edit.imeState.markedRange)
    case .retained(let id, _):
      guard let edit = subtreeCache.retainedTextEdits[id] else {
        return ("", nil)
      }
      return (edit.text, edit.imeState.markedRange)
    }
  }

  private func currentDocumentText(for binding: TextEditBinding) -> String {
    currentEditState(for: binding).text
  }
}

extension SerenaAppHost {
  private static func presentationDelta(
    for textNodeID: NodeID,
    fieldNodeID: NodeID,
    in hits: [PickHit],
    session: AppSession
  ) -> SIMD2<Float>? {
    if let hit = hits.first(where: { $0.nodeID == textNodeID }),
      let layout = session.lastLayoutRect(for: textNodeID),
      let delta = Self.rectDelta(from: layout, to: hit.rect)
    {
      return delta
    }
    if let hit = hits.first(where: { $0.nodeID == fieldNodeID }),
      let layout = session.lastLayoutRect(for: fieldNodeID),
      let delta = Self.rectDelta(from: layout, to: hit.rect)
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
      let delta = Self.rectDelta(from: layout, to: entry.rect)
    {
      return delta
    }
    if let entry = entries.last(where: { $0.nodeID == fieldNodeID }),
      let layout = session.lastLayoutRect(for: fieldNodeID),
      let delta = Self.rectDelta(from: layout, to: entry.rect)
    {
      return delta
    }
    return nil
  }

  private static func rectDelta(from layout: LayoutRect, to presented: LayoutRect) -> SIMD2<Float>?
  {
    let dx = presented.x - layout.x
    let dy = presented.y - layout.y
    guard dx.isFinite && dy.isFinite else {
      return nil
    }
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
    guard !utf8.isEmpty else {
      return 0..<0
    }
    let clamped = min(max(offset, 0), utf8.count)
    let pivot = clamped == utf8.count ? clamped - 1 : clamped
    var start = pivot
    while start > 0 && utf8[start - 1] != 0x0A && utf8[start - 1] != 0x0D {
      start -= 1
    }
    var end = pivot
    while end < utf8.count && utf8[end] != 0x0A && utf8[end] != 0x0D {
      end += 1
    }
    return start..<end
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
}
