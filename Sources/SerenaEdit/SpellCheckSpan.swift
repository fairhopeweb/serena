/// Visual diagnostic span marking a misspelled word inside a `TextEdit` UTF-8 document.
public struct SpellCheckSquiggleSpan: Sendable, Equatable, Hashable {
  public let byteRange: Range<Int>
  public let word: String
  public let suggestions: [String]

  public init(byteRange: Range<Int>, word: String, suggestions: [String] = []) {
    let lo = max(byteRange.lowerBound, 0)
    let hi = max(byteRange.upperBound, lo)
    self.byteRange = lo..<hi
    self.word = word
    self.suggestions = suggestions
  }
}

extension TextEdit {
  /// Replaces a misspelled UTF-8 `byteRange` with `replacement`, updating inline marks, blocks,
  /// caret/selection positions, and undo history as one atomic reversible edit.
  @discardableResult
  public mutating func applySpellCorrection(
    byteRange: Range<Int>,
    replacement: String,
    at timestamp: Duration? = nil
  ) -> Bool {
    guard !byteRange.isEmpty,
      byteRange.lowerBound >= 0,
      byteRange.upperBound <= text.utf8.count
    else {
      return false
    }
    _ = interruptCompositionForExternalEdit()
    let snappedLo = UTF8Boundary.snapToScalar(
      in: text, offset: byteRange.lowerBound, roundUp: false
    )
    let snappedHi = UTF8Boundary.snapToScalar(
      in: text, offset: byteRange.upperBound, roundUp: true
    )
    guard snappedLo < snappedHi else { return false }
    let targetRange = coverPills(snappedLo..<snappedHi)

    history.breakGroup()
    let before = snapshot()
    let caretBefore = selectionSet.isSingleCaret ? selection.head : nil
    let delta = replacement.utf8.count - targetRange.count
    let replacementEnd = targetRange.lowerBound + replacement.utf8.count

    applyRawReplacement(range: targetRange, replacement: replacement)

    let adjustedSelections = selectionSet.selections.map { sel in
      Self.adjustSelectionForSpellReplacement(
        sel,
        replacedRange: targetRange,
        replacementEnd: replacementEnd,
        delta: delta
      )
    }
    selectionSet = SelectionSet(
      selections: adjustedSelections,
      primaryIndex: selectionSet.primaryIndex
    )
    syncInvariants()

    let caretAfter = selectionSet.isSingleCaret ? selection.head : nil
    history.record(
      before: before,
      after: snapshot(),
      kind: .none,
      caretBefore: caretBefore,
      caretAfter: caretAfter,
      timestamp: timestamp
    )
    return true
  }

  private static func adjustSelectionForSpellReplacement(
    _ selection: TextSelection,
    replacedRange: Range<Int>,
    replacementEnd: Int,
    delta: Int
  ) -> TextSelection {
    if selection.isCollapsed {
      let pos = selection.head
      if pos < replacedRange.lowerBound {
        return .caret(pos)
      }
      if pos > replacedRange.upperBound {
        return .caret(pos + delta)
      }
      return .caret(replacementEnd)
    }
    let lo = selection.lowerBound
    let hi = selection.upperBound
    if hi <= replacedRange.lowerBound {
      return selection
    }
    if lo >= replacedRange.upperBound {
      return TextSelection(anchor: selection.anchor + delta, head: selection.head + delta)
    }
    return .caret(replacementEnd)
  }
}
