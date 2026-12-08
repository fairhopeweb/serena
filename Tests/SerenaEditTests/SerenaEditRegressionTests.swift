import SerenaCore
import SerenaEdit
import Testing

@Suite("SerenaEdit Review Blocker Regressions")
struct SerenaEditRegressionTests {
  @Test("Blocker 1: IMEStateMachine and TextEdit reject stale Attempt tokens")
  func imeStaleAttemptRejection() {
    var state: IMEState = .idle
    var sequence = AttemptSequence()

    // Fenced events arriving while idle must be rejected cleanly.
    let staleAttempt = Attempt(rawValue: 99)
    #expect(
      IMEStateMachine.step(
        state: &state,
        sequence: &sequence,
        event: .setMarkedText("あ", selectedRange: 0..<3, attempt: staleAttempt)
      ) == .none
    )
    #expect(
      IMEStateMachine.step(
        state: &state,
        sequence: &sequence,
        event: .commitText("あ", attempt: staleAttempt)
      ) == .none
    )
    #expect(
      IMEStateMachine.step(
        state: &state,
        sequence: &sequence,
        event: .cancel(attempt: staleAttempt)
      ) == .none
    )
    #expect(state == .idle)

    // Start real composition in TextEdit, then send mismatched attempts.
    var edit = TextEdit(text: "Hello ")
    edit.setMarkedText("に")
    let activeAttempt = edit.imeState.activeAttempt
    #expect(activeAttempt != nil)

    let wrongAttempt = Attempt(rawValue: 42)
    #expect(edit.setMarkedText("WRONG", attempt: wrongAttempt) == .none)
    #expect(edit.commitComposition("WRONG", attempt: wrongAttempt) == .none)
    #expect(edit.cancelComposition(attempt: wrongAttempt) == .none)
    #expect(edit.isComposing)
    #expect(edit.text == "Hello に")

    // Matching attempt updates and commits cleanly.
    #expect(!edit.setMarkedText("にほ", attempt: activeAttempt).isEmpty)
    #expect(edit.text == "Hello にほ")
    #expect(!edit.commitComposition("日本", attempt: activeAttempt).isEmpty)
    #expect(!edit.isComposing)
    #expect(edit.text == "Hello 日本")

    // Reusing the committed attempt while idle is rejected.
    #expect(edit.setMarkedText("late", attempt: activeAttempt) == .none)
    #expect(edit.commitComposition("late", attempt: activeAttempt) == .none)
    #expect(edit.cancelComposition(attempt: activeAttempt) == .none)
    #expect(edit.text == "Hello 日本")
  }

  @Test("Blocker 2: setBlockKind and toggleMark(.pill) interrupt IME before reading state")
  func setBlockKindAndTogglePillDuringIME() {
    // Multiline preedit temporarily adds a 2nd paragraph; setBlockKind(1) must not crash.
    var edit = TextEdit(text: "single line")
    edit.setMarkedText("lineA\nlineB")
    #expect(edit.blocks.count == 2)
    edit.setBlockKind(.heading(level: 1), forParagraph: 1)
    #expect(!edit.isComposing)
    #expect(edit.text == "single line")
    #expect(edit.blocks == [.paragraph])

    // Toggling off an existing pill while IME temporarily replaced the selected pill.
    var pillEdit = TextEdit(text: "Ping ")
    pillEdit.insertPill(id: "u1", label: "@alice")
    pillEdit.setSelection(TextSelection(anchor: 5, head: 11))
    pillEdit.setMarkedText("にほ")
    #expect(pillEdit.isComposing)

    pillEdit.apply(.toggleMark(.pill(id: "u1", label: "@alice")))
    #expect(!pillEdit.isComposing)
    #expect(pillEdit.text == "Ping @alice")
    #expect(pillEdit.marks.isEmpty)
  }

  @Test("Blocker 3: idle commitComposition() and commitComposition(\"\") preserve selection")
  func idleEmptyCommitPreservesSelection() {
    var edit = TextEdit(text: "Keep me")
    edit.setSelection(TextSelection(anchor: 0, head: 4))

    #expect(edit.commitComposition() == .none)
    #expect(edit.text == "Keep me")
    #expect(edit.selection == TextSelection(anchor: 0, head: 4))
    #expect(edit.undoCount == 0)

    #expect(edit.commitComposition("") == .none)
    #expect(edit.text == "Keep me")
    #expect(edit.selection == TextSelection(anchor: 0, head: 4))
    #expect(edit.undoCount == 0)
  }

  @Test("Blocker 4: grapheme/CRLF/pill snapping and previousGrapheme/paragraphIndex invariants")
  func graphemeCRLFPillSnappingAndBoundaries() {
    // CRLF mid-sequence (offset 2 in "a\r\nb"): previousGrapheme returns 1 (start of CRLF),
    // not 0; paragraphIndex returns 0 (line before CRLF), not 1.
    let crlf = "a\r\nb"
    #expect(UTF8Boundary.previousGrapheme(before: 2, in: crlf) == 1)
    #expect(UTF8Boundary.paragraphIndex(of: 2, in: crlf) == 0)
    #expect(UTF8Boundary.paragraphIndex(of: 3, in: crlf) == 1)
    #expect(UTF8Boundary.lineBreakCount(in: "a\rb\r\nc\nd\r\r\ne") == 5)
    #expect(UTF8Boundary.paragraphIndex(of: 8, in: "a\r\r\nb") == 2)

    // Mid-ZWJ emoji offset snaps to start of emoji instead of skipping the prior ASCII char.
    let zwj = "A👨‍👩‍👧‍👦B"
    #expect(UTF8Boundary.previousGrapheme(before: 5, in: zwj) == 1)

    // init, setCaret, setSelection, setSelections, and addCaret never split CRLF or pills.
    var edit = TextEdit(
      text: "a\r\n@alice",
      marks: [InlineMark(range: 3..<9, kind: .pill(id: "u1", label: "@alice"))],
      selection: .caret(2)
    )
    #expect(edit.selection == .caret(1))

    let pillInit = TextEdit(
      text: "hi @alice!",
      marks: [InlineMark(range: 3..<9, kind: .pill(id: "u1", label: "@alice"))],
      selection: .caret(5)
    )
    #expect(pillInit.selection == .caret(3))

    edit.setCaret(2)
    #expect(edit.selection == .caret(1))
    edit.setSelection(TextSelection(anchor: 2, head: 5))
    #expect(edit.selection == TextSelection(anchor: 1, head: 9))
    edit.setCaret(0)
    edit.apply(.addCaret(offset: 2))
    edit.apply(.addCaret(offset: 5))
    #expect(edit.selections == [.caret(0), .caret(1), .caret(3)])
  }

  @Test(
    "Blocker 5: isSafeURL long schemes, numeric entity '+' rejection, and lowercasedASCII UTF-8")
  func urlSchemeLengthEntitiesAndUTF8Lowercase() {
    // Long custom scheme > 64 chars must NOT bypass scheme check.
    let longCustomScheme = String(repeating: "a", count: 80) + ":alert(1)"
    #expect(!TextEditHTML.isSafeURL(longCustomScheme))

    // Long relative path > 64 chars without scheme remains allowed.
    let longRelativePath = String(repeating: "a", count: 80) + "/docs"
    #expect(TextEditHTML.isSafeURL(longRelativePath))

    // '+' in numeric entities must NOT decode.
    #expect(TextEditHTML.unescape("&#+65;") == "&#+65;")
    #expect(TextEditHTML.unescape("&#x+41;") == "&#x+41;")
    #expect(TextEditHTML.unescape("&#65;&#x42;") == "AB")

    // Non-ASCII text inside tags/attributes must not suffer Latin-1 mojibake.
    let parsed = TextEditHTML.parse("<p><a href=\"https://example.com/café\">CAFÉ</a></p>")
    #expect(parsed.text == "CAFÉ")
    #expect(
      parsed.marks == [InlineMark(range: 0..<5, kind: .link(url: "https://example.com/café"))])
  }

  @Test("Blocker 6: HTML self-closing leaks, raw-element bypasses, and O(n) bare '<' parsing")
  func htmlParserSelfClosingRawElementsAndLinearTime() {
    // Self-closing tags must not leak active marks, pre/quote depth, or list stack.
    let selfClosed =
      TextEditHTML.parse("<b/><i/><pre/><blockquote/><ul/><a href=\"https://x.com\"/>plain")
    #expect(selfClosed.text == "plain")
    #expect(selfClosed.marks.isEmpty)
    #expect(selfClosed.blocks == [.paragraph])

    // Unquoted attribute ending in '/' must NOT be treated as self-closing.
    let unquotedURL = TextEditHTML.parse("<a href=https://example.com/>visit</a>")
    #expect(unquotedURL.text == "visit")
    #expect(
      unquotedURL.marks
        == [InlineMark(range: 0..<5, kind: .link(url: "https://example.com/"))]
    )

    // <script/> is NOT self-closing in HTML5, and </scripted> must not terminate <script>.
    let rawBypass =
      TextEditHTML.parse("<script/>alert(1)</script><script>x='</scripted>';evil()</script>safe")
    #expect(rawBypass.text == "safe")

    let styleBypass = TextEditHTML.parse("<style/>body{}</style><style></styled>bad</style>ok")
    #expect(styleBypass.text == "ok")

    // 50,000 bare '<' and unclosed tags parse in linear O(n) time without quadratic blowup.
    let bareAngles = String(repeating: "<", count: 50_000)
    #expect(TextEditHTML.parse(bareAngles).text == bareAngles)

    let unclosedTags = String(repeating: "<a ", count: 20_000)
    #expect(TextEditHTML.parse(unclosedTags).text == unclosedTags)
  }

  @Test("Blocker 7: InlineMark.normalize merges interleaved payloads and adjust keeps no-op pills")
  func inlineMarkInterleavedMergeAndZeroOpAdjust() {
    // Interleaved links with identical payloads must still merge after payload-aware sorting.
    let interleavedLinks: [InlineMark] = [
      InlineMark(range: 0..<5, kind: .link(url: "https://a.example")),
      InlineMark(range: 3..<8, kind: .link(url: "https://b.example")),
      InlineMark(range: 5..<10, kind: .link(url: "https://a.example")),
    ]
    let normalizedLinks = InlineMark.normalize(interleavedLinks, documentLength: 10)
    #expect(
      normalizedLinks
        == [
          InlineMark(range: 0..<10, kind: .link(url: "https://a.example")),
          InlineMark(range: 3..<8, kind: .link(url: "https://b.example")),
        ]
    )

    // Interleaved highlights with identical colors merge cleanly.
    let yellow = Color.srgb(red: 1.0, green: 0.9, blue: 0.2)
    let cyan = Color.srgb(red: 0.2, green: 0.9, blue: 1.0)
    let normalizedHighlights = InlineMark.normalize(
      [
        InlineMark(range: 0..<4, kind: .highlight(yellow)),
        InlineMark(range: 2..<6, kind: .highlight(cyan)),
        InlineMark(range: 4..<8, kind: .highlight(yellow)),
      ],
      documentLength: 8
    )
    #expect(normalizedHighlights.contains(InlineMark(range: 0..<8, kind: .highlight(yellow))))
    #expect(normalizedHighlights.contains(InlineMark(range: 2..<6, kind: .highlight(cyan))))

    // Zero-length no-op edit inside an atomic pill must preserve the pill intact.
    let pill = InlineMark(range: 5..<11, kind: .pill(id: "u1", label: "@alice"))
    #expect(pill.adjust(forEditAt: 7, removedLength: 0, insertedLength: 0) == pill)
  }
}
