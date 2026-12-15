/// High-level editing, navigation, multi-caret, history, and formatting commands for `TextEdit`.
public enum EditCommand: Sendable, Equatable {
  case insertText(String)
  case insertParagraph
  case setBlockStyle(BlockStyle)
  case moveUp(extend: Bool)
  case moveDown(extend: Bool)
  case copy
  case cut
  case paste(String)
  case deleteBackward
  case deleteForward
  case deleteWordBackward
  case moveLeft(extend: Bool)
  case moveRight(extend: Bool)
  case moveWordLeft(extend: Bool)
  case moveWordRight(extend: Bool)
  case moveLineStart(extend: Bool)
  case moveLineEnd(extend: Bool)
  case moveDocumentStart(extend: Bool)
  case moveDocumentEnd(extend: Bool)
  case selectAll
  case undo
  case redo
  case toggleMark(InlineMarkKind)
  case addCaret(offset: Int)
}

extension TextEdit {
  /// Executes an `EditCommand` on this document, updating selections, marks, blocks, IME state,
  /// and bounded coalescing undo/redo history.
  public mutating func apply(_ command: EditCommand, timestamp: Duration? = nil) {
    switch command {
    case .insertParagraph:
      applyInsertText("\n", timestamp: timestamp)
    case .setBlockStyle(let style):
      _ = interruptCompositionForExternalEdit()
      setBlockStyle(style, forParagraph: UTF8Boundary.paragraphIndex(of: selection.head, in: text))
    case .moveUp(let extend):
      moveVisually(.vertical(down: false), extend: extend)
    case .moveDown(let extend):
      moveVisually(.vertical(down: true), extend: extend)
    case .copy: break  // The host serializes selections before applying cut or copy.
    case .cut:
      if selections.contains(where: { !$0.isCollapsed }) {
        applyInsertText("", timestamp: timestamp)
      }
    case .paste(let text):
      history.breakGroup()
      applyInsertText(text, timestamp: timestamp)
      history.breakGroup()
    case .insertText(let inserted):
      applyInsertText(inserted, timestamp: timestamp)
    case .deleteBackward:
      applyDeleteBackward(timestamp: timestamp)
    case .deleteForward:
      applyDeleteForward(timestamp: timestamp)
    case .deleteWordBackward:
      applyDeleteWordBackward(timestamp: timestamp)
    case .moveLeft(let extend):
      moveVisually(.horizontal(right: false), extend: extend)
    case .moveRight(let extend):
      moveVisually(.horizontal(right: true), extend: extend)
    case .moveWordLeft(let extend):
      applyMove(extend: extend) { edit, offset in
        edit.stepWordLeft(from: offset)
      }
    case .moveWordRight(let extend):
      applyMove(extend: extend) { edit, offset in
        edit.stepWordRight(from: offset)
      }
    case .moveLineStart(let extend):
      applyMove(extend: extend) { edit, offset in
        let pos = UTF8Boundary.lineStart(for: offset, in: edit.text)
        return edit.pillContaining(pos)?.lowerBound ?? pos
      }
    case .moveLineEnd(let extend):
      applyMove(extend: extend) { edit, offset in
        let pos = UTF8Boundary.lineEnd(for: offset, in: edit.text)
        return edit.pillContaining(pos)?.upperBound ?? pos
      }
    case .moveDocumentStart(let extend):
      applyMove(extend: extend) { _, _ in 0 }
    case .moveDocumentEnd(let extend):
      applyMove(extend: extend) { edit, _ in edit.text.utf8.count }
    case .selectAll:
      _ = interruptCompositionForExternalEdit()
      history.breakGroup()
      selectionSet = SelectionSet(primary: TextSelection(anchor: 0, head: text.utf8.count))
    case .undo:
      applyUndo()
    case .redo:
      applyRedo()
    case .toggleMark(let kind):
      applyToggleMark(kind, timestamp: timestamp)
    case .addCaret(let offset):
      applyAddCaret(offset: offset)
    }
  }

  // MARK: - Edit Execution Helpers

  private mutating func applyInsertText(_ inserted: String, timestamp: Duration?) {
    _ = interruptCompositionForExternalEdit()
    let before = snapshot()
    let wasSingleCollapsed = selectionSet.isSingleCaret
    let caretBefore = wasSingleCollapsed ? selection.head : nil
    let coalescingKind: EditCoalescingKind =
      (wasSingleCollapsed && Self.isCoalescableTyping(inserted))
      ? .singleCharacterTyping
      : .none

    let edits = selectionSet.selections.enumerated().map { idx, sel in
      BatchEdit(
        range: coverPills(sel.range),
        replacement: inserted,
        isPrimary: idx == selectionSet.primaryIndex
      )
    }
    applyBatchEdits(edits, updateSelection: true)
    syncInvariants()

    let caretAfter = selectionSet.isSingleCaret ? selection.head : nil
    history.record(
      before: before,
      after: snapshot(),
      kind: coalescingKind,
      caretBefore: caretBefore,
      caretAfter: caretAfter,
      timestamp: timestamp
    )
  }

  private mutating func applyDeleteBackward(timestamp: Duration?) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let before = snapshot()
    let edits = selectionSet.selections.enumerated().map { idx, sel in
      let range: Range<Int>
      if sel.isCollapsed {
        let start = stepLeft(from: sel.head)
        range = start..<sel.head
      } else {
        range = coverPills(sel.range)
      }
      return BatchEdit(range: range, replacement: "", isPrimary: idx == selectionSet.primaryIndex)
    }
    guard edits.contains(where: { !$0.range.isEmpty }) else { return }
    applyBatchEdits(edits, updateSelection: true)
    syncInvariants()
    recordNonCoalescingChange(before: before, timestamp: timestamp)
  }

  private mutating func applyDeleteForward(timestamp: Duration?) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let before = snapshot()
    let edits = selectionSet.selections.enumerated().map { idx, sel in
      let range: Range<Int>
      if sel.isCollapsed {
        let end = stepRight(from: sel.head)
        range = sel.head..<end
      } else {
        range = coverPills(sel.range)
      }
      return BatchEdit(range: range, replacement: "", isPrimary: idx == selectionSet.primaryIndex)
    }
    guard edits.contains(where: { !$0.range.isEmpty }) else { return }
    applyBatchEdits(edits, updateSelection: true)
    syncInvariants()
    recordNonCoalescingChange(before: before, timestamp: timestamp)
  }

  private mutating func applyDeleteWordBackward(timestamp: Duration?) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let before = snapshot()
    let edits = selectionSet.selections.enumerated().map { idx, sel in
      let range: Range<Int>
      if sel.isCollapsed {
        let start = stepWordLeft(from: sel.head)
        range = coverPills(start..<sel.head)
      } else {
        range = coverPills(sel.range)
      }
      return BatchEdit(range: range, replacement: "", isPrimary: idx == selectionSet.primaryIndex)
    }
    guard edits.contains(where: { !$0.range.isEmpty }) else { return }
    applyBatchEdits(edits, updateSelection: true)
    syncInvariants()
    recordNonCoalescingChange(before: before, timestamp: timestamp)
  }

  private mutating func applyUndo() {
    _ = interruptCompositionForExternalEdit()
    guard let restored = history.undo() else { return }
    restore(snapshot: restored)
  }

  private mutating func applyRedo() {
    _ = interruptCompositionForExternalEdit()
    guard let restored = history.redo() else { return }
    restore(snapshot: restored)
  }

  private mutating func applyAddCaret(offset: Int) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let snapped = snapCaretToDocument(offset)
    selectionSet.add(.caret(snapped), makePrimary: false)
  }

  private mutating func applyToggleMark(_ kind: InlineMarkKind, timestamp: Duration?) {
    if case .pill(let id, let label) = kind {
      applyTogglePill(id: id, label: label, timestamp: timestamp)
      return
    }
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let ranges = selectionSet.selections.map(\.range).filter { !$0.isEmpty }
    guard !ranges.isEmpty else { return }

    let before = snapshot()
    let allCovered = ranges.allSatisfy { range in
      marks.contains { mark in
        mark.kind == kind
          && mark.range.lowerBound <= range.lowerBound
          && mark.range.upperBound >= range.upperBound
      }
    }

    if allCovered {
      for range in ranges {
        removeMarks(matching: { $0 == kind }, in: range)
      }
    } else {
      for range in ranges {
        if Self.isMutuallyExclusiveCategory(kind) {
          removeMarks(matching: { $0.matchesCategory(of: kind) }, in: range)
        }
        marks.append(InlineMark(range: range, kind: kind))
      }
    }

    syncInvariants()
    recordNonCoalescingChange(before: before, timestamp: timestamp)
  }

  private mutating func applyTogglePill(id: String, label: String, timestamp: Duration?) {
    _ = interruptCompositionForExternalEdit()
    let exactKind: InlineMarkKind = .pill(id: id, label: label)
    let nonEmpty = selectionSet.selections.map(\.range).filter { !$0.isEmpty }
    if !nonEmpty.isEmpty,
      nonEmpty.allSatisfy({ range in
        marks.contains { $0.kind == exactKind && $0.range == range }
      })
    {
      history.breakGroup()
      let before = snapshot()
      for range in nonEmpty {
        removeMarks(matching: { $0 == exactKind }, in: range)
      }
      syncInvariants()
      recordNonCoalescingChange(before: before, timestamp: timestamp)
      return
    }
    insertPill(id: id, label: label, timestamp: timestamp)
  }

  private mutating func removeMarks(
    matching predicate: (InlineMarkKind) -> Bool,
    in range: Range<Int>
  ) {
    var updated: [InlineMark] = []
    updated.reserveCapacity(marks.count)
    for mark in marks {
      guard predicate(mark.kind),
        mark.range.lowerBound < range.upperBound,
        range.lowerBound < mark.range.upperBound
      else {
        updated.append(mark)
        continue
      }
      if mark.range.lowerBound < range.lowerBound {
        updated.append(InlineMark(range: mark.range.lowerBound..<range.lowerBound, kind: mark.kind))
      }
      if mark.range.upperBound > range.upperBound {
        updated.append(InlineMark(range: range.upperBound..<mark.range.upperBound, kind: mark.kind))
      }
    }
    marks = updated
  }

  private mutating func recordNonCoalescingChange(
    before: DocumentSnapshot,
    timestamp: Duration?
  ) {
    history.record(
      before: before,
      after: snapshot(),
      kind: .none,
      caretBefore: nil,
      caretAfter: nil,
      timestamp: timestamp
    )
  }

  private static func isCoalescableTyping(_ text: String) -> Bool {
    guard text.count == 1, let ch = text.first else { return false }
    return !ch.isWhitespace && !ch.isNewline
  }

  private static func isMutuallyExclusiveCategory(_ kind: InlineMarkKind) -> Bool {
    switch kind {
    case .link, .highlight:
      return true
    case .bold, .italic, .code, .underline, .strikethrough, .pill:
      return false
    }
  }
}
