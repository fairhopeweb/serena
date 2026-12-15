/// Immutable snapshot of a `TextEdit` document's editable state for undo/redo history.
package struct DocumentSnapshot: Sendable, Equatable {
  package var text: String
  package var selectionSet: SelectionSet
  internal var visualPositions: [TextSelection: TextEdit.VisualPosition] = [:]
  package var marks: [InlineMark]
  package var blocks: [BlockStyle]

  package init(
    text: String,
    selectionSet: SelectionSet,
    marks: [InlineMark],
    blocks: [BlockStyle]
  ) {
    self.text = text
    self.selectionSet = selectionSet
    self.marks = marks
    self.blocks = blocks
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.selectionSet == rhs.selectionSet && lhs.visualPositions == rhs.visualPositions
      && lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.marks == rhs.marks
      && lhs.blocks == rhs.blocks
  }
}

/// Classification determining whether consecutive edits may coalesce into one undo step.
package enum EditCoalescingKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case singleCharacterTyping = 1
}

/// Bounded coalescing undo/redo history stack.
///
/// Rapid single-grapheme non-whitespace typing at consecutive caret positions within
/// `coalescingWindow` merges into a single undo entry. Whitespace, newlines, multi-character
/// pastes, deletions, mark toggles, and selection jumps break coalescing groups cleanly.
package struct EditHistory: Sendable, Equatable {
  private struct Entry: Sendable, Equatable {
    var before: DocumentSnapshot
    var after: DocumentSnapshot
    var kind: EditCoalescingKind
    var lastTimestamp: Duration?
    var lastCaretOffset: Int?
  }

  package var maxEntries: Int {
    didSet {
      maxEntries = max(maxEntries, 0)
      trimToCapacity()
    }
  }

  package var coalescingWindow: Duration

  private var undoStack: [Entry] = []
  private var redoStack: [Entry] = []
  private var coalescingOpen = false

  package init(
    maxEntries: Int = TextEdit.defaultMaxHistoryEntries,
    coalescingWindow: Duration = TextEdit.defaultCoalescingWindow
  ) {
    self.maxEntries = max(maxEntries, 0)
    self.coalescingWindow = coalescingWindow
  }

  package var canUndo: Bool {
    !undoStack.isEmpty
  }

  package var canRedo: Bool {
    !redoStack.isEmpty
  }

  package var undoCount: Int {
    undoStack.count
  }

  package var redoCount: Int {
    redoStack.count
  }

  /// Explicitly closes the active coalescing group (called on navigation, selection jumps, etc.).
  package mutating func breakGroup() {
    coalescingOpen = false
  }

  /// Clears all undo and redo entries.
  package mutating func clear() {
    undoStack.removeAll()
    redoStack.removeAll()
    coalescingOpen = false
  }

  /// Records a document change, coalescing rapid single-character typing when eligible.
  package mutating func record(
    before: DocumentSnapshot,
    after: DocumentSnapshot,
    kind: EditCoalescingKind,
    caretBefore: Int?,
    caretAfter: Int?,
    timestamp: Duration?
  ) {
    guard before != after else { return }
    redoStack.removeAll()
    guard maxEntries > 0 else {
      coalescingOpen = false
      return
    }

    if canCoalesce(kind: kind, caretBefore: caretBefore, timestamp: timestamp),
      !undoStack.isEmpty
    {
      let lastIndex = undoStack.count - 1
      undoStack[lastIndex].after = after
      undoStack[lastIndex].lastTimestamp = timestamp
      undoStack[lastIndex].lastCaretOffset = caretAfter
      coalescingOpen = true
      return
    }

    undoStack.append(
      Entry(
        before: before,
        after: after,
        kind: kind,
        lastTimestamp: timestamp,
        lastCaretOffset: caretAfter
      )
    )
    coalescingOpen = (kind == .singleCharacterTyping)
    trimToCapacity()
  }

  /// Pops the most recent undo entry and returns the snapshot to restore.
  package mutating func undo() -> DocumentSnapshot? {
    guard let entry = undoStack.popLast() else { return nil }
    redoStack.append(entry)
    coalescingOpen = false
    return entry.before
  }

  /// Pops the most recent redo entry and returns the snapshot to restore.
  package mutating func redo() -> DocumentSnapshot? {
    guard let entry = redoStack.popLast() else { return nil }
    undoStack.append(entry)
    trimToCapacity()
    coalescingOpen = false
    return entry.after
  }

  private func canCoalesce(
    kind: EditCoalescingKind,
    caretBefore: Int?,
    timestamp: Duration?
  ) -> Bool {
    guard coalescingOpen,
      kind == .singleCharacterTyping,
      let last = undoStack.last,
      last.kind == .singleCharacterTyping,
      let expectedCaret = last.lastCaretOffset,
      let actualCaret = caretBefore,
      expectedCaret == actualCaret
    else {
      return false
    }
    if let now = timestamp, let prev = last.lastTimestamp {
      guard now >= prev else { return false }
      return (now - prev) <= coalescingWindow
    }
    return true
  }

  private mutating func trimToCapacity() {
    if undoStack.count > maxEntries {
      undoStack.removeFirst(undoStack.count - maxEntries)
    }
  }
}
