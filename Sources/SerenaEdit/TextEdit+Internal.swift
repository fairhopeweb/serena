package import SerenaCore

extension TextEdit {
  // MARK: - IMEStateMachine Integration

  /// The binding's document excludes provisional text, including when it replaces a selection.
  public var committedText: String { preCompositionSnapshot?.text ?? text }

  /// Replacement range for incoming text in the committed document.
  public var insertionRange: Range<Int> {
    preCompositionSnapshot?.selectionSet.primary.range ?? selection.range
  }

  /// Discard any preedit, restore the committed selection and request a fresh native session.
  public mutating func resetIMEComposition() {
    if !imeState.isComposing { requestPlatformReset() }
    _ = interruptCompositionForExternalEdit()
  }

  /// Updates or starts IME marked text composition via `IMEStateMachine`.
  ///
  /// When `attempt` is non-nil, the update is accepted only if composing with that exact `Attempt`.
  @discardableResult
  package mutating func setMarkedText(
    _ markedText: String,
    selectedRange: Range<Int>? = nil,
    attempt: Attempt? = nil
  ) -> Effects<IMEEffect> {
    let selInMarked = selectedRange ?? (markedText.utf8.count..<markedText.utf8.count)
    if !imeState.isComposing {
      guard attempt == nil, !markedText.isEmpty else { return .none }
      history.breakGroup()
      preCompositionSnapshot = snapshot()
      if selectionSet.hasMultipleCarets {
        selectionSet.collapseToPrimary()
      }
      if !selection.isCollapsed {
        let replaceRange = coverPills(selection.range)
        applyRawReplacement(range: replaceRange, replacement: "")
        selectionSet = SelectionSet(primary: .caret(replaceRange.lowerBound))
      }
    } else if let attempt, attempt != imeState.activeAttempt {
      return .none
    }

    let insertionOffset = selection.lowerBound
    let effects = IMEStateMachine.step(
      state: &imeState,
      sequence: &imeAttemptSequence,
      event: .setMarkedText(markedText, selectedRange: selInMarked, attempt: attempt),
      insertionOffset: insertionOffset
    )
    guard !effects.isEmpty else { return .none }
    applyIMEEffects(effects)
    if case .composing(_, let markedRange, _, let selectedInMarked) = imeState {
      let lo = markedRange.lowerBound + selectedInMarked.lowerBound
      let hi = markedRange.lowerBound + selectedInMarked.upperBound
      selectionSet = SelectionSet(primary: TextSelection(anchor: lo, head: hi))
    } else {
      restorePreCompositionIfNeeded()
    }
    return effects
  }

  /// Commits composed text via `IMEStateMachine`, recording a single undo entry.
  ///
  /// When `attempt` is non-nil, the commit is accepted only if composing with that exact `Attempt`.
  @discardableResult
  package mutating func commitComposition(
    _ committedText: String? = nil,
    attempt: Attempt? = nil,
    timestamp: Duration? = nil
  ) -> Effects<IMEEffect> {
    if let attempt {
      guard imeState.isComposing, attempt == imeState.activeAttempt else { return .none }
    }
    let textToCommit = committedText ?? imeState.markedText ?? ""
    if !imeState.isComposing && textToCommit.isEmpty {
      return .none
    }
    let before = preCompositionSnapshot ?? snapshot()
    if !imeState.isComposing && !selection.isCollapsed {
      let replaceRange = coverPills(selection.range)
      applyRawReplacement(range: replaceRange, replacement: "")
      selectionSet = SelectionSet(primary: .caret(replaceRange.lowerBound))
    }

    let insertionOffset = selection.lowerBound
    let effects = IMEStateMachine.step(
      state: &imeState,
      sequence: &imeAttemptSequence,
      event: .commitText(textToCommit, attempt: attempt),
      insertionOffset: insertionOffset
    )
    guard !effects.isEmpty else { return .none }
    preCompositionSnapshot = nil
    applyIMEEffects(effects)
    syncInvariants()
    history.record(
      before: before,
      after: snapshot(),
      kind: .none,
      caretBefore: nil,
      caretAfter: nil,
      timestamp: timestamp
    )
    return effects
  }

  /// Cancels any active IME composition via `IMEStateMachine` without recording undo history.
  ///
  /// When `attempt` is non-nil, cancellation applies only if composing with that exact `Attempt`.
  @discardableResult
  package mutating func cancelComposition(attempt: Attempt? = nil) -> Effects<IMEEffect> {
    guard imeState.isComposing else { return .none }
    if let attempt, attempt != imeState.activeAttempt {
      return .none
    }
    let effects = IMEStateMachine.step(
      state: &imeState,
      sequence: &imeAttemptSequence,
      event: .cancel(attempt: attempt),
      insertionOffset: selection.lowerBound
    )
    guard !effects.isEmpty else { return .none }
    if let saved = preCompositionSnapshot {
      restore(snapshot: saved)
      preCompositionSnapshot = nil
    } else {
      applyIMEEffects(effects)
    }
    return effects
  }

  /// Interrupts active composition due to an external edit and fences the old `Attempt`.
  @discardableResult
  internal mutating func interruptCompositionForExternalEdit() -> Effects<IMEEffect> {
    guard imeState.isComposing else { return .none }
    let effects = IMEStateMachine.step(
      state: &imeState,
      sequence: &imeAttemptSequence,
      event: .externalEdit,
      insertionOffset: selection.lowerBound
    )
    applyIMEEffects(effects)
    restorePreCompositionIfNeeded()
    return effects
  }

}

extension TextEdit {
  // MARK: - Internal Buffer & Invariant Helpers

  internal struct BatchEdit {
    var range: Range<Int>
    var replacement: String
    var isPrimary: Bool
  }

  internal mutating func restore(snapshot: DocumentSnapshot) {
    text = snapshot.text
    selectionSet = snapshot.selectionSet
    marks = snapshot.marks
    blocks = snapshot.blocks
    syncInvariants()
    visualPositions = snapshot.visualPositions
  }

  /// Applies disjoint or overlapping edits back-to-front, returning resulting inserted ranges.
  @discardableResult
  internal mutating func applyBatchEdits(
    _ rawEdits: [BatchEdit],
    updateSelection: Bool
  ) -> [Range<Int>] {
    let coalesced = Self.coalesceEdits(rawEdits)
    guard !coalesced.isEmpty else { return [] }

    for idx in coalesced.indices.reversed() {
      let edit = coalesced[idx]
      applyRawReplacement(range: edit.range, replacement: edit.replacement)
    }

    var insertedRanges: [Range<Int>] = []
    insertedRanges.reserveCapacity(coalesced.count)
    var newCarets: [TextSelection] = []
    newCarets.reserveCapacity(coalesced.count)
    var primaryIndex = 0
    var cumulativeDelta = 0

    for (idx, edit) in coalesced.enumerated() {
      let insertedLen = edit.replacement.utf8.count
      let newStart = edit.range.lowerBound + cumulativeDelta
      let newEnd = newStart + insertedLen
      insertedRanges.append(newStart..<newEnd)
      newCarets.append(.caret(newEnd))
      if edit.isPrimary {
        primaryIndex = idx
      }
      cumulativeDelta += insertedLen - edit.range.count
    }

    if updateSelection {
      selectionSet = SelectionSet(selections: newCarets, primaryIndex: primaryIndex)
    }
    return insertedRanges
  }

  internal mutating func applyRawReplacement(range: Range<Int>, replacement: String) {
    let lo = UTF8Boundary.snapToScalar(in: text, offset: range.lowerBound, roundUp: false)
    let hi = UTF8Boundary.snapToScalar(in: text, offset: max(range.upperBound, lo), roundUp: false)
    let removedLen = hi - lo
    let insertedLen = replacement.utf8.count

    let startLine = UTF8Boundary.paragraphIndex(of: lo, in: text)
    let endLine = UTF8Boundary.paragraphIndex(of: hi, in: text)
    let insertedBreaks = UTF8Boundary.lineBreakCount(in: replacement)

    UTF8Boundary.replace(in: &text, range: lo..<hi, with: replacement)

    var updatedMarks: [InlineMark] = []
    updatedMarks.reserveCapacity(marks.count)
    for mark in marks {
      if let adjusted = mark.adjust(
        forEditAt: lo,
        removedLength: removedLen,
        insertedLength: insertedLen
      ) {
        updatedMarks.append(adjusted)
      }
    }
    marks = updatedMarks
    adjustBlocks(startLine: startLine, endLine: endLine, insertedBreaks: insertedBreaks)
  }

  internal mutating func syncInvariants() {
    let expectedParagraphs = 1 + UTF8Boundary.lineBreakCount(in: text)
    if blocks.count < expectedParagraphs {
      blocks.append(
        contentsOf: repeatElement(.paragraph, count: expectedParagraphs - blocks.count)
      )
    } else if blocks.count > expectedParagraphs {
      blocks.removeLast(blocks.count - expectedParagraphs)
    }
    for idx in blocks.indices {
      blocks[idx] = blocks[idx].normalized
    }

    var scalarMarks: [InlineMark] = []
    scalarMarks.reserveCapacity(marks.count)
    for mark in marks {
      let lo = UTF8Boundary.snapToScalar(in: text, offset: mark.range.lowerBound, roundUp: false)
      let hi = UTF8Boundary.snapToScalar(in: text, offset: mark.range.upperBound, roundUp: false)
      if lo < hi {
        scalarMarks.append(InlineMark(range: lo..<hi, kind: mark.kind))
      }
    }
    marks = InlineMark.normalize(scalarMarks, documentLength: text.utf8.count)
    let snappedSelections = selectionSet.selections.map { snapSelectionToDocument($0) }
    selectionSet = SelectionSet(
      selections: snappedSelections,
      primaryIndex: selectionSet.primaryIndex
    )
  }

  internal func snapCaretToDocument(_ offset: Int) -> Int {
    let graphemeSnapped = UTF8Boundary.snapToGrapheme(in: text, offset: offset, roundUp: false)
    return snapCaretOutOfPill(graphemeSnapped)
  }

  internal func snapSelectionToDocument(_ selection: TextSelection) -> TextSelection {
    let graphemeSnapped = selection.snappedToGrapheme(in: text)
    return snapSelectionOutOfPills(graphemeSnapped)
  }

  internal func pillContaining(_ offset: Int) -> Range<Int>? {
    marks.first {
      $0.kind.isAtomic && $0.range.lowerBound < offset && offset < $0.range.upperBound
    }?
    .range
  }

  internal func pillEnding(at offset: Int) -> Range<Int>? {
    marks.first { $0.kind.isAtomic && $0.range.upperBound == offset }?.range
  }

  internal func pillStarting(at offset: Int) -> Range<Int>? {
    marks.first { $0.kind.isAtomic && $0.range.lowerBound == offset }?.range
  }

  internal func coverPills(_ range: Range<Int>) -> Range<Int> {
    if range.isEmpty {
      let snapped = snapCaretOutOfPill(range.lowerBound)
      return snapped..<snapped
    }
    let lo = pillContaining(range.lowerBound)?.lowerBound ?? range.lowerBound
    let hi = pillContaining(range.upperBound)?.upperBound ?? range.upperBound
    return lo..<max(hi, lo)
  }

  internal func snapCaretOutOfPill(_ offset: Int) -> Int {
    guard let pill = pillContaining(offset) else { return offset }
    return (offset - pill.lowerBound) < (pill.upperBound - offset)
      ? pill.lowerBound
      : pill.upperBound
  }

  internal func snapSelectionOutOfPills(_ selection: TextSelection) -> TextSelection {
    if selection.isCollapsed {
      return .caret(snapCaretOutOfPill(selection.head))
    }
    let covered = coverPills(selection.range)
    return selection.isBackward
      ? TextSelection(anchor: covered.upperBound, head: covered.lowerBound)
      : TextSelection(anchor: covered.lowerBound, head: covered.upperBound)
  }

  internal static func sanitizePillLabel(_ label: String) -> String {
    var result = ""
    result.reserveCapacity(label.utf8.count)
    for scalar in label.unicodeScalars {
      if scalar.value < 0x20 || scalar.value == 0x7F
        || scalar.value == 0x2028 || scalar.value == 0x2029
      {
        result.append(" ")
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  private mutating func applyIMEEffects(_ effects: Effects<IMEEffect>) {
    effects.forEachEffect { effect in
      switch effect {
      case .replaceMarkedRange(let range, let replacement, _):
        applyRawReplacement(range: range, replacement: replacement)
      case .commitRange(let range, let committed, _):
        applyRawReplacement(range: range, replacement: committed)
        let end = range.lowerBound + committed.utf8.count
        selectionSet = SelectionSet(primary: .caret(end))
      case .clearMarkedRange(let range, _):
        applyRawReplacement(range: range, replacement: "")
        selectionSet = SelectionSet(primary: .caret(range.lowerBound))
      case .notifyPlatformCancel:
        requestPlatformReset()
      }
    }
  }

  private mutating func restorePreCompositionIfNeeded() {
    if let saved = preCompositionSnapshot {
      restore(snapshot: saved)
      preCompositionSnapshot = nil
    }
  }

  private mutating func adjustBlocks(startLine: Int, endLine: Int, insertedBreaks: Int) {
    if blocks.isEmpty {
      blocks = [.paragraph]
    }
    let clampedStart = min(max(startLine, 0), blocks.count - 1)
    let clampedEnd = min(max(endLine, clampedStart), blocks.count - 1)
    if clampedEnd > clampedStart {
      blocks.removeSubrange((clampedStart + 1)...clampedEnd)
    }
    if insertedBreaks > 0 {
      let insertAt = min(clampedStart + 1, blocks.count)
      blocks.insert(contentsOf: repeatElement(.paragraph, count: insertedBreaks), at: insertAt)
    }
  }

  private static func coalesceEdits(_ edits: [BatchEdit]) -> [BatchEdit] {
    guard edits.count > 1 else { return edits }
    let sorted = edits.sorted { lhs, rhs in
      if lhs.range.lowerBound != rhs.range.lowerBound {
        return lhs.range.lowerBound < rhs.range.lowerBound
      }
      return lhs.range.upperBound < rhs.range.upperBound
    }
    var merged: [BatchEdit] = []
    merged.reserveCapacity(sorted.count)
    for edit in sorted {
      if let last = merged.last,
        (last.range.isEmpty && edit.range.isEmpty && last.range.lowerBound == edit.range.lowerBound)
          || (!last.range.isEmpty && edit.range.lowerBound < last.range.upperBound)
          || (last.range.isEmpty && !edit.range.isEmpty
            && edit.range.lowerBound <= last.range.lowerBound)
      {
        let lo = min(last.range.lowerBound, edit.range.lowerBound)
        let hi = max(last.range.upperBound, edit.range.upperBound)
        merged[merged.count - 1] = BatchEdit(
          range: lo..<hi,
          replacement: last.isPrimary ? last.replacement : edit.replacement,
          isPrimary: last.isPrimary || edit.isPrimary
        )
      } else {
        merged.append(edit)
      }
    }
    return merged
  }
}
