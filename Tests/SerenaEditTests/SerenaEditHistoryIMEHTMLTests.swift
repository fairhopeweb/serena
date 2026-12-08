import SerenaCore
import SerenaEdit
import Testing

@Suite("SerenaEdit History, IME, & HTML")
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

  @Test("HTML export/import round-trips formatting, pills, paragraphs, breaks, and entities")
  func htmlRoundTripAndEntities() {
    let rawEntities = "a < b & c > d \"quoted\" 'single'"
    let escaped = TextEditHTML.escape(rawEntities)
    #expect(escaped == "a &lt; b &amp; c &gt; d &quot;quoted&quot; &apos;single&apos;")
    #expect(TextEditHTML.unescape(escaped) == rawEntities)
    #expect(TextEditHTML.unescape("&#39;&#x1F600;&nbsp;&unknown;&") == "'😀\u{00A0}&unknown;&")

    var edit = TextEdit(text: "Bold Italic Code Link @alice\n\nSecond line")
    edit.setSelection(TextSelection(anchor: 0, head: 4))
    edit.apply(.toggleMark(.bold))
    edit.setSelection(TextSelection(anchor: 5, head: 11))
    edit.apply(.toggleMark(.italic))
    edit.setSelection(TextSelection(anchor: 12, head: 16))
    edit.apply(.toggleMark(.code))
    edit.setSelection(TextSelection(anchor: 17, head: 21))
    edit.apply(.toggleMark(.link(url: "https://example.com/?a=1&b=2")))
    edit.setSelection(TextSelection(anchor: 22, head: 28))
    edit.insertPill(id: "u\"1", label: "@alice")

    edit.setSelection(TextSelection(anchor: 30, head: 36))
    edit.apply(.toggleMark(.underline))
    edit.setSelection(TextSelection(anchor: 37, head: 41))
    edit.apply(.toggleMark(.strikethrough))

    let html = edit.toHTML()
    #expect(html.contains("<b>Bold</b>"))
    #expect(html.contains("<i>Italic</i>"))
    #expect(html.contains("<code>Code</code>"))
    #expect(html.contains("<a href=\"https://example.com/?a=1&amp;b=2\">Link</a>"))
    #expect(html.contains("<span data-serena-pill=\"u&quot;1\">@alice</span>"))
    #expect(html.contains("<p><br></p>"))
    #expect(html.contains("<u>Second</u>"))
    #expect(html.contains("<s>line</s>"))

    let parsed = TextEdit.fromHTML(html)
    #expect(parsed.text == edit.text)
    #expect(parsed.marks == edit.marks)
    #expect(parsed.blocks == edit.blocks)
    #expect(parsed.toPlainText() == edit.text)

    // Subrange export and inline <br> import.
    #expect(edit.toHTML(range: 0..<11) == "<p><b>Bold</b> <i>Italic</i></p>")
    #expect(edit.toPlainText(range: 0..<11) == "Bold Italic")
    let brDoc = TextEditHTML.parse("<p>first<br>second<br/>third</p>")
    #expect(brDoc.text == "first\nsecond\nthird")
  }

  @Test("HTML round-trips headings, quotes, ordered/unordered lists, and code blocks")
  func htmlBlockKindRoundTrip() {
    let doc = TextEdit(
      text: "Title\nQuoted\nItem A\nItem B\nStep 1\nlet x = a < b",
      blocks: [
        .heading(level: 2),
        .quote,
        .listItem(ordered: false),
        .listItem(ordered: false),
        .listItem(ordered: true),
        .codeBlock(language: "swift"),
      ]
    )
    let html = doc.toHTML()
    #expect(html.contains("<h2>Title</h2>"))
    #expect(html.contains("<blockquote>Quoted</blockquote>"))
    #expect(html.contains("<ul><li>Item A</li><li>Item B</li></ul>"))
    #expect(html.contains("<ol><li>Step 1</li></ol>"))
    #expect(html.contains("<pre><code class=\"language-swift\">let x = a &lt; b</code></pre>"))

    let parsed = TextEdit.fromHTML(html)
    #expect(parsed.text == doc.text)
    #expect(parsed.blocks == doc.blocks)
  }

  @Test("HTML import/export rejects unsafe URLs, strips scripts/styles, and guards nesting")
  func htmlXSSSafety() {
    #expect(TextEditHTML.isSafeURL("https://vercel.com/docs"))
    #expect(TextEditHTML.isSafeURL("mailto:dev@example.com"))
    #expect(TextEditHTML.isSafeURL("tel:+15551234567"))
    #expect(TextEditHTML.isSafeURL("/relative/path"))
    #expect(!TextEditHTML.isSafeURL("//evil.com/phish"))
    #expect(!TextEditHTML.isSafeURL("/\\evil.com/phish"))
    #expect(!TextEditHTML.isSafeURL("https://"))
    #expect(!TextEditHTML.isSafeURL("javascript:alert(1)"))
    #expect(!TextEditHTML.isSafeURL("  JaVa\tScRiPt:alert(1)"))
    #expect(!TextEditHTML.isSafeURL("java&#x09;script:alert(1)"))
    #expect(!TextEditHTML.isSafeURL("vbscript:msgbox(1)"))
    #expect(!TextEditHTML.isSafeURL("data:text/html,<script>alert(1)</script>"))
    #expect(!TextEditHTML.isSafeURL("file:///etc/passwd"))

    let malicious =
      "<head><title>x</title></head>"
      + "<style>body{display:none}</style>"
      + "<script>alert('xss')</script>"
      + "<p onclick=\"alert(1)\"><a href=\"javascript:alert(1)\">click</a> "
      + "<a href=\"java&#x09;script:alert(2)\">sneaky</a> "
      + "<span data-serena-pill=\"id&quot; onclick=&quot;alert(1)\">@safe</span></p>"

    let parsed = TextEditHTML.parse(malicious)
    #expect(parsed.text == "click sneaky @safe")
    #expect(
      parsed.marks
        == [
          InlineMark(
            range: 13..<18,
            kind: .pill(id: "id\" onclick=\"alert(1)", label: "@safe")
          )
        ]
    )

    // Unsafe links drop the anchor; pill attributes escape safely; highlights round-trip.
    let accent = Color(red: 0.95, green: 0.85, blue: 0.25, alpha: 0.75)
    let unsafeEdit = TextEdit(
      text: "bad @safe",
      marks: [
        InlineMark(range: 0..<3, kind: .link(url: "javascript:alert(1)")),
        InlineMark(range: 0..<3, kind: .highlight(accent)),
        InlineMark(range: 4..<9, kind: .pill(id: "\"><script>", label: "@safe")),
      ]
    )
    let exported = unsafeEdit.toHTML()
    #expect(!exported.contains("<a "))
    #expect(!exported.contains("javascript:"))
    #expect(!exported.contains("<script>"))
    #expect(exported.contains("data-serena-pill=\"&quot;&gt;&lt;script&gt;\""))

    let roundTripped = TextEditHTML.parse(exported)
    #expect(roundTripped.marks.contains(InlineMark(range: 0..<3, kind: .highlight(accent))))

    // Pathological nesting depth and bare ampersands remain safe and linear.
    let deepHTML =
      String(repeating: "<b>", count: 400) + "deep" + String(repeating: "</b>", count: 400)
    #expect(TextEditHTML.parse(deepHTML).text == "deep")
    let ampFlood = String(repeating: "&", count: 5_000)
    #expect(TextEditHTML.unescape(ampFlood) == ampFlood)
  }
}
