/// High-level editing, navigation, multi-caret, history, and formatting commands for `TextEdit`.
public enum EditCommand: Sendable, Equatable {
  case insertText(String)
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
    case .insertText(let inserted):
      applyInsertText(inserted, timestamp: timestamp)
    case .deleteBackward:
      applyDeleteBackward(timestamp: timestamp)
    case .deleteForward:
      applyDeleteForward(timestamp: timestamp)
    case .deleteWordBackward:
      applyDeleteWordBackward(timestamp: timestamp)
    case .moveLeft(let extend):
      applyMoveHorizontal(forward: false, extend: extend)
    case .moveRight(let extend):
      applyMoveHorizontal(forward: true, extend: extend)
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

  // MARK: - Navigation Helpers

  private mutating func applyMoveHorizontal(forward: Bool, extend: Bool) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    var moved: [TextSelection] = []
    moved.reserveCapacity(selectionSet.count)
    for sel in selectionSet.selections {
      if !extend && !sel.isCollapsed {
        let edge = forward ? sel.upperBound : sel.lowerBound
        moved.append(.caret(edge))
      } else {
        let target = forward ? stepRight(from: sel.head) : stepLeft(from: sel.head)
        moved.append(extend ? TextSelection(anchor: sel.anchor, head: target) : .caret(target))
      }
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
  }

  private mutating func applyMove(
    extend: Bool,
    target: (TextEdit, Int) -> Int
  ) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    var moved: [TextSelection] = []
    moved.reserveCapacity(selectionSet.count)
    for sel in selectionSet.selections {
      let nextPos = target(self, sel.head)
      moved.append(extend ? TextSelection(anchor: sel.anchor, head: nextPos) : .caret(nextPos))
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
  }

  internal func stepLeft(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.lowerBound
    }
    if let pill = pillEnding(at: offset) {
      return pill.lowerBound
    }
    let prev = UTF8Boundary.previousGrapheme(before: offset, in: text)
    return pillContaining(prev)?.lowerBound ?? prev
  }

  internal func stepRight(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.upperBound
    }
    if let pill = pillStarting(at: offset) {
      return pill.upperBound
    }
    let next = UTF8Boundary.nextGrapheme(after: offset, in: text)
    return pillContaining(next)?.upperBound ?? next
  }

  internal func stepWordLeft(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.lowerBound
    }
    if let pill = pillEnding(at: offset) {
      return pill.lowerBound
    }
    let prev = UTF8Boundary.previousWord(before: offset, in: text)
    if let pill = pillContaining(prev) {
      return pill.lowerBound
    }
    if let crossed = marks.last(where: {
      $0.kind.isAtomic && $0.range.lowerBound >= prev && $0.range.upperBound <= offset
    }) {
      return crossed.range.lowerBound
    }
    return prev
  }

  internal func stepWordRight(from offset: Int) -> Int {
    if let pill = pillContaining(offset) {
      return pill.upperBound
    }
    if let pill = pillStarting(at: offset) {
      return pill.upperBound
    }
    let next = UTF8Boundary.nextWord(after: offset, in: text)
    if let pill = pillContaining(next) {
      return pill.upperBound
    }
    if let crossed = marks.first(where: {
      $0.kind.isAtomic && $0.range.lowerBound >= offset && $0.range.upperBound <= next
    }) {
      return crossed.range.upperBound
    }
    return next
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
