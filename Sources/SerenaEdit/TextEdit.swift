internal import SerenaCore
package import SerenaText

/// Pure-Swift rich-text editing model supporting multi-caret selection, inline marks, atomic
/// `.pill` objects, bounded coalescing undo/redo, and explicit `IMEStateMachine` composition.
public struct TextEdit: Sendable, Equatable {
  public static let defaultMaxHistoryEntries = 200
  public static let defaultCoalescingWindow: Duration = .milliseconds(750)

  public internal(set) var text: String
  public internal(set) var selectionSet: SelectionSet
  public internal(set) var marks: [InlineMark]
  public internal(set) var blocks: [BlockKind]
  package internal(set) var imeState: IMEState

  internal var imeAttemptSequence: AttemptSequence
  internal var preCompositionSnapshot: DocumentSnapshot?
  internal var history: EditHistory

  /// Creates a `TextEdit` initialized with optional text, marks, blocks, selection, and limits.
  public init(
    text: String = "",
    marks: [InlineMark] = [],
    blocks: [BlockKind] = [],
    selection: TextSelection? = nil,
    maxHistoryEntries: Int = Self.defaultMaxHistoryEntries,
    coalescingWindow: Duration = Self.defaultCoalescingWindow
  ) {
    self.text = text
    let initialSelection = selection ?? .caret(text.utf8.count)
    self.selectionSet = SelectionSet(selections: [initialSelection], clampingTo: text)
    self.marks = marks
    self.blocks = blocks
    self.imeState = .idle
    self.imeAttemptSequence = AttemptSequence()
    self.preCompositionSnapshot = nil
    self.history = EditHistory(
      maxEntries: maxHistoryEntries,
      coalescingWindow: coalescingWindow
    )
    self.syncInvariants()
  }

  /// UTF-8 byte length of the current document text.
  public var utf8Count: Int {
    text.utf8.count
  }

  /// Primary active selection or caret.
  public var selection: TextSelection {
    selectionSet.primary
  }

  /// All active selections/carets in ascending document order.
  public var selections: [TextSelection] {
    selectionSet.selections
  }

  /// True while an IME composition session is active.
  public var isComposing: Bool {
    imeState.isComposing
  }

  /// True when at least one undo entry is available.
  public var canUndo: Bool {
    history.canUndo
  }

  /// True when at least one redo entry is available.
  public var canRedo: Bool {
    history.canRedo
  }

  /// Number of entries currently stored in the undo stack.
  package var undoCount: Int {
    history.undoCount
  }

  /// Number of entries currently stored in the redo stack.
  package var redoCount: Int {
    history.redoCount
  }

  /// Maximum number of undo entries retained before evicting oldest entries.
  public var maxHistoryEntries: Int {
    get { history.maxEntries }
    set { history.maxEntries = newValue }
  }

  /// Time window within which rapid single-character typing coalesces into one undo step.
  public var coalescingWindow: Duration {
    get { history.coalescingWindow }
    set { history.coalescingWindow = newValue }
  }

  /// Text selected by the primary selection.
  public var selectedText: String {
    UTF8Boundary.slice(text, range: selection.range)
  }

  /// Texts selected by each active selection in document order.
  public var selectedTexts: [String] {
    selections.map { UTF8Boundary.slice(text, range: $0.range) }
  }

  /// Projects all inline marks into sorted, non-overlapping `SerenaText.TextSpan`s.
  package func textSpans(theme: MarkRenderTheme = .default) -> [TextSpan] {
    InlineMark.toTextSpans(marks, theme: theme)
  }

  /// Captures an immutable snapshot of the current text, selections, marks, and blocks.
  package func snapshot() -> DocumentSnapshot {
    DocumentSnapshot(
      text: text,
      selectionSet: selectionSet,
      marks: marks,
      blocks: blocks
    )
  }

  /// Explicitly ends the active typing coalescing group.
  public mutating func breakUndoGroup() {
    history.breakGroup()
  }

  /// Collapses to a single caret at UTF-8 byte `offset`, clamped to grapheme/pill boundaries.
  public mutating func setCaret(_ offset: Int) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let snapped = snapCaretToDocument(offset)
    selectionSet = SelectionSet(primary: .caret(snapped))
  }

  /// Replaces all selections with a single `selection`, clamped to grapheme/pill boundaries.
  public mutating func setSelection(_ selection: TextSelection) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let snapped = snapSelectionToDocument(selection)
    selectionSet = SelectionSet(primary: snapped)
  }

  /// Replaces the full multi-caret selection set, clamped to grapheme/pill boundaries.
  public mutating func setSelections(_ newSelections: SelectionSet) {
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let adjusted = newSelections.selections.map { snapSelectionToDocument($0) }
    selectionSet = SelectionSet(selections: adjusted, primaryIndex: newSelections.primaryIndex)
  }

  /// Sets the `BlockKind` of paragraph `index` (no-op if out of bounds).
  public mutating func setBlockKind(_ kind: BlockKind, forParagraph index: Int) {
    _ = interruptCompositionForExternalEdit()
    guard blocks.indices.contains(index) else { return }
    history.breakGroup()
    let before = snapshot()
    blocks[index] = kind.normalized
    history.record(
      before: before,
      after: snapshot(),
      kind: .none,
      caretBefore: nil,
      caretAfter: nil,
      timestamp: nil
    )
  }

  /// Inserts an atomic `.pill(id:label:)` at every active selection as one undo step.
  public mutating func insertPill(id: String, label: String, timestamp: Duration? = nil) {
    let sanitized = Self.sanitizePillLabel(label)
    guard !sanitized.isEmpty else { return }
    _ = interruptCompositionForExternalEdit()
    history.breakGroup()
    let before = snapshot()
    let edits = selectionSet.selections.enumerated().map { idx, sel in
      BatchEdit(
        range: coverPills(sel.range),
        replacement: sanitized,
        isPrimary: idx == selectionSet.primaryIndex
      )
    }
    let insertedRanges = applyBatchEdits(edits, updateSelection: true)
    for inserted in insertedRanges where !inserted.isEmpty {
      marks.append(InlineMark(range: inserted, kind: .pill(id: id, label: sanitized)))
    }
    syncInvariants()
    history.record(
      before: before,
      after: snapshot(),
      kind: .none,
      caretBefore: nil,
      caretAfter: nil,
      timestamp: timestamp
    )
  }
}
