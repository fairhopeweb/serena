import SerenaCore
import SerenaEdit
import Testing

@Suite("SerenaEdit History & IME")
struct SerenaEditHistoryIMEHTMLTests {
  @Test("Bounded coalescing undo/redo groups typing, splits boundaries, invalidates redo, caps")
  func boundedCoalescingUndoRedo() {
    var edit = TextEdit(coalescingWindow: .milliseconds(500))

    // Rapid single-char typing within coalescing window groups into one undo step.
    edit.apply(.insertText("h"), timestamp: .milliseconds(0))
    edit.apply(.insertText("i"), timestamp: .milliseconds(100))
    #expect(edit.text == "hi")
    #expect(edit.undoCount == 1)

    // Whitespace breaks coalescing group.
    edit.apply(.insertText(" "), timestamp: .milliseconds(200))
    #expect(edit.undoCount == 2)

    // Next word coalesces into its own group.
    edit.apply(.insertText("a"), timestamp: .milliseconds(250))
    edit.apply(.insertText("b"), timestamp: .milliseconds(350))
    #expect(edit.text == "hi ab")
    #expect(edit.undoCount == 3)

    // Exceeding coalescing window breaks into a new undo step.
    edit.apply(.insertText("c"), timestamp: .milliseconds(1_200))
    #expect(edit.text == "hi abc")
    #expect(edit.undoCount == 4)

    // Selection jump breaks coalescing even within the window.
    edit.apply(.moveLeft(extend: false))
    edit.apply(.moveRight(extend: false))
    edit.apply(.insertText("d"), timestamp: .milliseconds(1_250))
    #expect(edit.text == "hi abcd")
    #expect(edit.undoCount == 5)

    // Multi-char paste creates its own distinct undo step.
    edit.apply(.insertText("!!"), timestamp: .milliseconds(1_300))
    #expect(edit.text == "hi abcd!!")
    #expect(edit.undoCount == 6)

    // Undo and redo step accurately; new edit invalidates redo stack.
    edit.apply(.undo)
    #expect(edit.text == "hi abcd")
    edit.apply(.undo)
    #expect(edit.text == "hi abc")
    #expect(edit.redoCount == 2)

    edit.apply(.redo)
    #expect(edit.text == "hi abcd")
    #expect(edit.redoCount == 1)

    edit.apply(.insertText("?"), timestamp: .milliseconds(2_000))
    #expect(!edit.canRedo)
    #expect(edit.redoCount == 0)
  }

  @Test("History enforces default 200 cap and evicts oldest entries under custom cap")
  func historyCapacityBounds() {
    let defaultEdit = TextEdit()
    #expect(defaultEdit.maxHistoryEntries == 200)

    var bounded = TextEdit(maxHistoryEntries: 3)
    for step in 1...6 {
      bounded.apply(.insertText("\(step) "))
    }
    #expect(bounded.undoCount == 3)
    bounded.apply(.undo)
    bounded.apply(.undo)
    bounded.apply(.undo)
    #expect(!bounded.canUndo)
    #expect(bounded.text == "1 2 3 ")
  }

  @Test("IMEStateMachine enforces Attempt fencing and emits exact effects")
  func imeStateMachineStandalone() {
    var state: IMEState = .idle
    var sequence = AttemptSequence()

    let startEffects = IMEStateMachine.step(
      state: &state,
      sequence: &sequence,
      event: .setMarkedText("にほ", selectedRange: 1..<5),
      insertionOffset: 4
    )
    #expect(state.activeAttempt == Attempt(rawValue: 1))
    // Mid-scalar selectedRange (1..<5) snaps cleanly to scalar boundaries (0..<3).
    #expect(
      state
        == .composing(
          attempt: Attempt(rawValue: 1),
          markedRange: 4..<10,
          markedText: "にほ",
          selectedInMarked: 0..<3
        )
    )
    #expect(
      startEffects == .one(.replaceMarkedRange(4..<4, with: "にほ", attempt: Attempt(rawValue: 1)))
    )

    let extEffects = IMEStateMachine.step(
      state: &state,
      sequence: &sequence,
      event: .externalEdit
    )
    #expect(state == .idle)
    #expect(
      extEffects
        == .two(
          .clearMarkedRange(4..<10, attempt: Attempt(rawValue: 1)),
          .notifyPlatformCancel(attempt: Attempt(rawValue: 1))
        )
    )
    // External edit advanced AttemptSequence to fence off stale attempts.
    #expect(sequence.current > Attempt(rawValue: 1))
  }

  @Test("TextEdit IME composition handles updates, commit, cancel, empty clear, and external edit")
  func textEditIMEIntegration() {
    var edit = TextEdit(text: "Hello world")
    edit.setSelection(TextSelection(anchor: 6, head: 11))
    edit.setMarkedText("に", selectedRange: 0..<3)
    #expect(edit.isComposing)
    #expect(edit.text == "Hello に")
    #expect(edit.imeState.markedRange == 6..<9)
    #expect(edit.undoCount == 0)

    edit.setMarkedText("にほん", selectedRange: 0..<9)
    #expect(edit.text == "Hello にほん")
    #expect(edit.imeState.markedRange == 6..<15)

    edit.commitComposition("日本")
    #expect(!edit.isComposing)
    #expect(edit.text == "Hello 日本")
    #expect(edit.selection == .caret(12))
    #expect(edit.undoCount == 1)

    edit.apply(.undo)
    #expect(edit.text == "Hello world")
    #expect(edit.selection == TextSelection(anchor: 6, head: 11))

    // Empty marked text cancels composition and restores pre-composition selection.
    edit.setMarkedText("かな")
    edit.setMarkedText("")
    #expect(!edit.isComposing)
    #expect(edit.text == "Hello world")
    #expect(edit.undoCount == 0)

    // Explicit cancel restores state with zero undo entries.
    edit.setMarkedText("かな")
    edit.cancelComposition()
    #expect(!edit.isComposing)
    #expect(edit.text == "Hello world")
    #expect(edit.undoCount == 0)

    // External edit interrupts active composition cleanly and drops uncommitted preedit.
    edit.setCaret(edit.utf8Count)
    edit.setMarkedText("テスト")
    #expect(edit.isComposing)
    edit.apply(.insertText("!"))
    #expect(!edit.isComposing)
    #expect(edit.text == "Hello world!")
  }
}
