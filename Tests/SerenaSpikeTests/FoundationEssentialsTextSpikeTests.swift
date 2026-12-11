import SerenaCore
import SerenaUI
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 23A Spike: Portable FoundationEssentials URL & AttributedString")
struct FoundationEssentialsTextSpikeTests {
  @Test("URL construction, parsing, and SerenaURLSanitizer round-trip cleanly without legacy APIs")
  func portableURLAndSanitizerSpike() throws {
    let docsURL = try #require(URL(string: "https://serena.dev:8443/docs/controls?v=23#link"))
    #expect(docsURL.scheme == "https")
    #expect(docsURL.host() == "serena.dev")
    #expect(docsURL.port == 8443)
    #expect(docsURL.path() == "/docs/controls")
    #expect(docsURL.query() == "v=23")
    #expect(docsURL.fragment() == "link")
    #expect(SerenaURLSanitizer.sanitize(docsURL.absoluteString) == docsURL.absoluteString)

    let mailURL = try #require(URL(string: "mailto:team@serena.dev"))
    #expect(mailURL.scheme == "mailto")
    #expect(SerenaURLSanitizer.sanitize(mailURL.absoluteString) == "mailto:team@serena.dev")

    let xssURL = try #require(URL(string: "javascript:alert(1)"))
    #expect(SerenaURLSanitizer.sanitize(xssURL.absoluteString) == nil)

    let fileURL = try #require(URL(string: "file:///etc/passwd"))
    #expect(SerenaURLSanitizer.sanitize(fileURL.absoluteString) == nil)
  }

  @Test("AttributedString character editing and SerenaTextAttributes convert to UTF-8 TextSpans")
  func portableAttributedStringAndTextSpansSpike() throws {
    var attr = AttributedString("Hello 🚀 Serena!")
    let rocketRange = try #require(attr.range(of: "🚀"))
    let serenaRange = try #require(attr.range(of: "Serena"))

    attr[rocketRange].underline = true
    attr[serenaRange].foregroundColor = Color.srgb(red: 0.9, green: 0.2, blue: 0.1)
    attr[serenaRange].fontWeight = .bold
    attr[serenaRange].italic = true
    attr[serenaRange].strikethrough = true

    let (plain, spans) = SerenaAttributedTextCodec.extractPlainTextAndSpans(from: attr)
    #expect(plain == "Hello 🚀 Serena!")
    #expect(spans.count == 2)

    let expectedRocketStart = "Hello ".utf8.count
    let expectedRocketEnd = expectedRocketStart + "🚀".utf8.count
    #expect(spans[0].range == expectedRocketStart..<expectedRocketEnd)
    #expect(spans[0].underline == true)
    #expect(spans[0].color == nil)

    let expectedSerenaStart = "Hello 🚀 ".utf8.count
    let expectedSerenaEnd = expectedSerenaStart + "Serena".utf8.count
    #expect(spans[1].range == expectedSerenaStart..<expectedSerenaEnd)
    #expect(spans[1].color == Color.srgb(red: 0.9, green: 0.2, blue: 0.1))
    #expect(spans[1].weight == .bold)
    #expect(spans[1].style == .italic)
    #expect(spans[1].strikethrough == true)

    // Minimal plain-text insertion inside a styled run preserves surrounding attributes.
    let edited = SerenaAttributedTextCodec.applyPlainTextEdit(
      oldAttributed: attr,
      newText: "Hello 🚀 SerenaUI!"
    )
    let (editedPlain, editedSpans) = SerenaAttributedTextCodec.extractPlainTextAndSpans(
      from: edited)
    #expect(editedPlain == "Hello 🚀 SerenaUI!")
    #expect(editedSpans.count == 2)
    #expect(editedSpans[0].range == expectedRocketStart..<expectedRocketEnd)
    #expect(editedSpans[0].underline == true)
    #expect(
      editedSpans[1].range == expectedSerenaStart..<(expectedSerenaStart + "SerenaUI".utf8.count))
    #expect(editedSpans[1].weight == .bold)
    #expect(editedSpans[1].style == .italic)

    // Deletion at prefix shifts trailing runs cleanly without losing styling.
    let trimmed = SerenaAttributedTextCodec.applyPlainTextEdit(
      oldAttributed: edited,
      newText: "Hi 🚀 SerenaUI!"
    )
    let (trimmedPlain, trimmedSpans) = SerenaAttributedTextCodec.extractPlainTextAndSpans(
      from: trimmed
    )
    #expect(trimmedPlain == "Hi 🚀 SerenaUI!")
    #expect(trimmedSpans.count == 2)
    #expect(trimmedSpans[0].range == "Hi ".utf8.count..<("Hi 🚀".utf8.count))
    #expect(trimmedSpans[1].weight == .bold)
  }
}
