import SerenaHost
import Testing

@Suite("Phase 40 Cross-Platform SpellCheck Center & Drivers")
struct Phase40SpellCheckerTests {
  @Test("SpellCheckCenter coordinates MockSpellCheckDriver check, suggestions, learn, and ignore")
  func spellCheckCenterWithMockDriver() {
    let mock = MockSpellCheckDriver(misspellings: [
      "helllo": ["hello"],
      "wrld": ["world", "wild"],
    ])
    let center = SpellCheckCenter(driver: mock)

    let ranges = center.check("café helllo wrld")
    #expect(ranges.count == 2)
    #expect(ranges[0].word == "helllo")
    #expect(ranges[0].byteRange == 6..<12)
    #expect(ranges[1].word == "wrld")
    #expect(ranges[1].byteRange == 13..<17)
    #expect(center.suggestions(for: "helllo") == ["hello"])
    #expect(center.suggestions(for: "wrld") == ["world", "wild"])

    center.learnWord("helllo")
    center.ignoreWord("wrld")
    #expect(center.check("café helllo wrld").isEmpty)
  }

  @Test("LinuxSpellCheckDriver fallback detects typos, OSA suggestions, and learn/ignore")
  func linuxSpellCheckDriverFallback() {
    let driver = LinuxSpellCheckDriver(useHunspell: false)
    let center = SpellCheckCenter(driver: driver)

    let found = center.check("café helllo wrld teh")
    let words = found.map(\.word)
    #expect(words == ["helllo", "wrld", "teh"])
    #expect(found[0].byteRange == 6..<12)

    let helloGuesses = center.suggestions(for: "helllo")
    let worldGuesses = center.suggestions(for: "wrld")
    let theGuesses = center.suggestions(for: "teh")
    #expect(helloGuesses.contains("hello"))
    #expect(worldGuesses.contains("world"))
    #expect(theGuesses.contains("the"))

    // Valid English words from the lexicon are not flagged.
    #expect(center.check("hello world quick brown fox").isEmpty)

    // Learned and ignored words are no longer flagged, and learned words feed suggestions.
    center.learnWord("serenakitty")
    #expect(center.check("serenakitty").isEmpty)
    #expect(center.suggestions(for: "serenakity").contains("serenakitty"))

    center.ignoreWord("wrld")
    #expect(!center.check("helllo wrld").map(\.word).contains("wrld"))
  }

  #if os(macOS)
    @Test("MacSpellCheckDriver uses real NSSpellChecker for UTF-8 byte ranges and guesses")
    func macOSSpellCheckDriverRealNSSpellChecker() {
      let driver = MacSpellCheckDriver()
      let center = SpellCheckCenter(driver: driver)

      let text = "😀 helllo wrld"
      let ranges = center.check(text, language: "en")
      #expect(ranges.count >= 2)
      let words = ranges.map(\.word)
      #expect(words.contains("helllo"))
      #expect(words.contains("wrld"))

      // Verify exact UTF-8 byte offset after 4-byte emoji + 1-byte space = offset 5!
      if let helloRange = ranges.first(where: { $0.word == "helllo" }) {
        #expect(helloRange.byteRange == 5..<11)
      }
      if let wrldRange = ranges.first(where: { $0.word == "wrld" }) {
        #expect(wrldRange.byteRange == 12..<16)
      }

      let helloSuggestions = center.suggestions(for: "helllo", language: "en")
      let worldSuggestions = center.suggestions(for: "wrld", language: "en")
      #expect(helloSuggestions.contains("hello"))
      #expect(worldSuggestions.contains("world"))
    }
  #endif
}
