package import SerenaText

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
}

package enum TextMovement {
  case horizontal(right: Bool)
  case vertical(down: Bool)
  case lineEdge(right: Bool)
}

extension TextEdit {
  internal struct VisualPosition: Sendable, Equatable {
    var affinity: TextCaretAffinity = .downstream
    var anchor: TextCaret?
    var runAnchor: Int?
    var preferredX: Float?
  }

  internal enum NavigationCache: Sendable {
    case simple
    case shaped(TextLayout)
  }

  package var caretAffinity: TextCaretAffinity { caretAffinity(for: selection) }

  package func caretAffinity(for selection: TextSelection) -> TextCaretAffinity {
    if let marked = imeState.markedRange, !marked.isEmpty, selection.head == marked.upperBound {
      return .upstream
    }
    return visualPositions[selection]?.affinity ?? .downstream
  }

  private mutating func standaloneLayout() -> NavigationCache {
    if let navigationCache { return navigationCache }
    // Inter's punctuation can shape into ligatures. Only skip shaping simple Latin prose.
    let simple = text.utf8.allSatisfy { byte in
      byte == 32 || (48...57).contains(byte) || (65...90).contains(byte)
        || (97...122).contains(byte)
    }
    let result: NavigationCache = simple ? .simple : .shaped(.unwrapped(text, spans: textSpans()))
    navigationCache = result
    return result
  }

  package mutating func setSelection(_ selection: TextSelection, headAffinity: TextCaretAffinity) {
    let previous = visualPositions[self.selection] ?? VisualPosition()
    let retainAnchor = !selection.isCollapsed && self.selection.anchor == selection.anchor
    setSelection(selection)
    if self.selection.head == selection.head && (headAffinity == .upstream || retainAnchor) {
      let fixed = TextCaret(byteOffset: selection.anchor, affinity: previous.affinity)
      visualPositions[self.selection] = VisualPosition(
        affinity: headAffinity, anchor: retainAnchor ? previous.anchor ?? fixed : nil)
    }
  }

  /// Use the displayed layout when available, retaining split-boundary affinity across key
  /// events. Deletion remains a logical operation, independent of glyph direction.
  package mutating func moveVisually(
    _ movement: TextMovement, extend: Bool, layout: TextLayout? = nil
  ) {
    _ = interruptCompositionForExternalEdit()
    let lines: TextLayout
    switch layout.map(NavigationCache.shaped) ?? standaloneLayout() {
    case .simple:
      switch movement {
      case .horizontal(let right): moveByGrapheme(forward: right, extend: extend)
      case .lineEdge(let right):
        apply(right ? .moveDocumentEnd(extend: extend) : .moveDocumentStart(extend: extend))
      case .vertical: break
      }
      return
    case .shaped(let value): lines = value
    }
    history.breakGroup()
    var positions: [TextSelection: VisualPosition] = [:]
    let moved = selections.map { current in
      let position = visualPositions[current] ?? VisualPosition()
      let from = TextCaret(byteOffset: current.head, affinity: position.affinity)
      var preferredX: Float?
      var target: TextCaret
      switch movement {
      case .horizontal(let right):
        if !extend && !current.isCollapsed {
          target =
            lines.selectionEdgeCaret(for: current.range, right: right)
            ?? TextCaret(byteOffset: right ? current.upperBound : current.lowerBound)
        } else {
          target = lines.visualCaret(from: from, movingRight: right)
        }
      case .vertical(let down):
        preferredX = position.preferredX ?? lines.caretRect(for: from).x
        target = lines.verticalCaret(from: from, movingDown: down, preferredX: preferredX)
      case .lineEdge(let right):
        target = lines.lineEdgeCaret(from: from, right: right)
      }
      let fixed = TextCaret(byteOffset: current.anchor, affinity: position.affinity)
      let anchor = extend ? position.anchor ?? fixed : nil
      var runAnchor = extend ? position.runAnchor : nil
      var anchorByte = anchor?.byteOffset ?? current.anchor
      if let anchor {
        if !current.isCollapsed && Self.coincident(target, anchor, in: lines) {
          target = anchor
          runAnchor = nil
        } else if current.isCollapsed, case .horizontal(let right) = movement, target != from {
          // At a run boundary two logical positions share the same physical edge. Select
          // the cell just crossed, but remember the original caret for Shift reversal.
          let adjacent = lines.visualCaret(from: target, movingRight: !right)
          if Self.coincident(adjacent, anchor, in: lines) { runAnchor = adjacent.byteOffset }
        }
        // Inside a reversed run, extend from the other logical edge. Once the head leaves
        // that run the original anchor covers both the run and the following cells.
        if let runAnchor, target.byteOffset != runAnchor,
          min(anchorByte, runAnchor) <= target.byteOffset,
          target.byteOffset <= max(anchorByte, runAnchor)
        {
          anchorByte = runAnchor
        }
      }
      if let pill = pillContaining(target.byteOffset) {
        target =
          current.head <= pill.lowerBound
          ? TextCaret(byteOffset: pill.upperBound, affinity: .upstream)
          : TextCaret(byteOffset: pill.lowerBound)
      }
      let head = snapCaretToDocument(target.byteOffset)
      let next = TextSelection(anchor: extend ? snapCaretToDocument(anchorByte) : head, head: head)
      if target.affinity == .upstream || preferredX != nil || anchor != nil {
        positions[next] = VisualPosition(
          affinity: target.affinity, anchor: anchor, runAnchor: runAnchor, preferredX: preferredX
        )
      }
      return next
    }
    selectionSet = SelectionSet(selections: moved, primaryIndex: selectionSet.primaryIndex)
    visualPositions = positions
  }

  private static func coincident(_ a: TextCaret, _ b: TextCaret, in layout: TextLayout) -> Bool {
    !layout.visuallyPrecedes(a, b) && !layout.visuallyPrecedes(b, a)
  }

  package mutating func moveByGrapheme(forward: Bool, extend: Bool) {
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
