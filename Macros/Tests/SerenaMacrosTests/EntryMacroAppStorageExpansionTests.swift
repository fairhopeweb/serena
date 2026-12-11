import Testing

@Suite("SerenaMacros — @Entry AppStorageValues Expansions")
struct EntryMacroAppStorageExpansionTests {
  @Test("AppStorageValues expands default identifier key and custom string key")
  func appStorageValuesDefaultAndCustomKeys() {
    assertValidExpansion(
      """
      extension AppStorageValues {
        @Entry var compactSidebar: Bool = false
        @Entry("ui.sidebar.width") var sidebarWidth: Double = 240.0
      }
      """,
      expected: """
        extension AppStorageValues {
          var compactSidebar: Bool {
            get {
              self[__Key_compactSidebar.self]
            }
            set {
              self[__Key_compactSidebar.self] = newValue
            }
          }

          private nonisolated struct __Key_compactSidebar: SerenaUI.AppStorageKey {
            static let key: String = "compactSidebar"
            static let defaultValue: Bool = false
          }
          var sidebarWidth: Double {
            get {
              self[__Key_sidebarWidth.self]
            }
            set {
              self[__Key_sidebarWidth.self] = newValue
            }
          }

          private nonisolated struct __Key_sidebarWidth: SerenaUI.AppStorageKey {
            static let key: String = "ui.sidebar.width"
            static let defaultValue: Double = 240.0
          }
        }
        """
    )
  }

  @Test("AppStorageValues expands optional nil defaults and backtick-escaped identifiers")
  func appStorageValuesOptionalAndBackticks() {
    assertValidExpansion(
      """
      extension AppStorageValues {
        @Entry var recentWorkspace: String?
        @Entry("prefs.last") var lastDocument: Optional<String>
        @Entry var `default`: String = "base"
      }
      """,
      expected: """
        extension AppStorageValues {
          var recentWorkspace: String? {
            get {
              self[__Key_recentWorkspace.self]
            }
            set {
              self[__Key_recentWorkspace.self] = newValue
            }
          }

          private nonisolated struct __Key_recentWorkspace: SerenaUI.AppStorageKey {
            static let key: String = "recentWorkspace"
            static let defaultValue: String? = nil
          }
          var lastDocument: Optional<String> {
            get {
              self[__Key_lastDocument.self]
            }
            set {
              self[__Key_lastDocument.self] = newValue
            }
          }

          private nonisolated struct __Key_lastDocument: SerenaUI.AppStorageKey {
            static let key: String = "prefs.last"
            static let defaultValue: Optional<String> = nil
          }
          var `default`: String {
            get {
              self[__Key_default.self]
            }
            set {
              self[__Key_default.self] = newValue
            }
          }

          private nonisolated struct __Key_default: SerenaUI.AppStorageKey {
            static let key: String = "default"
            static let defaultValue: String = "base"
          }
        }
        """
    )
  }

  @Test("Module-qualified AppStorageValues escapes quoted, raw, and Unicode escape keys")
  func appStorageValuesQualifiedAndEscapedKeys() {
    assertValidExpansion(
      """
      extension SerenaUI.AppStorageValues {
        @Entry("prefs.\\"quoted\\"") var quotedPref: String = "a"
        @Entry(##"prefs.#"v1"#"##) var multiPoundPref: Optional<String> = "override"
      }
      extension Serena.AppStorageValues {
        @Entry(#"prefs.\\raw"#) var rawPref: Int = 1
      }
      extension SerenaMacros.AppStorageValues {
        @Entry("\\u{41}.key") var unicodeAsciiPref: Int = 2
      }
      """,
      expected: """
        extension SerenaUI.AppStorageValues {
          var quotedPref: String {
            get {
              self[__Key_quotedPref.self]
            }
            set {
              self[__Key_quotedPref.self] = newValue
            }
          }

          private nonisolated struct __Key_quotedPref: SerenaUI.AppStorageKey {
            static let key: String = "prefs.\\"quoted\\""
            static let defaultValue: String = "a"
          }
          var multiPoundPref: Optional<String> {
            get {
              self[__Key_multiPoundPref.self]
            }
            set {
              self[__Key_multiPoundPref.self] = newValue
            }
          }

          private nonisolated struct __Key_multiPoundPref: SerenaUI.AppStorageKey {
            static let key: String = "prefs.#\\"v1\\"#"
            static let defaultValue: Optional<String> = "override"
          }
        }
        extension Serena.AppStorageValues {
          var rawPref: Int {
            get {
              self[__Key_rawPref.self]
            }
            set {
              self[__Key_rawPref.self] = newValue
            }
          }

          private nonisolated struct __Key_rawPref: SerenaUI.AppStorageKey {
            static let key: String = "prefs.\\\\raw"
            static let defaultValue: Int = 1
          }
        }
        extension SerenaMacros.AppStorageValues {
          var unicodeAsciiPref: Int {
            get {
              self[__Key_unicodeAsciiPref.self]
            }
            set {
              self[__Key_unicodeAsciiPref.self] = newValue
            }
          }

          private nonisolated struct __Key_unicodeAsciiPref: SerenaUI.AppStorageKey {
            static let key: String = "A.key"
            static let defaultValue: Int = 2
          }
        }
        """
    )
  }

  @Test("Scalar-level emitter escapes combining marks and raw interpolation-like strings")
  func appStorageScalarEncoderCombiningMarksAndRawStrings() {
    assertValidExpansion(
      ###"""
      extension AppStorageValues {
        @Entry("a\"\u{0301}b") var combiningQuote: Int = 1
        @Entry("a\\\u{0301}b") var combiningBackslash: Int = 2
        @Entry(#"a\(1)"#) var rawInterpLike: Int = 3
        @Entry(##"a\#(1)"##) var multiPoundInterpLike: Int = 4
      }
      """###,
      expected: """
        extension AppStorageValues {
          var combiningQuote: Int {
            get {
              self[__Key_combiningQuote.self]
            }
            set {
              self[__Key_combiningQuote.self] = newValue
            }
          }

          private nonisolated struct __Key_combiningQuote: SerenaUI.AppStorageKey {
            static let key: String = "a\\"\u{0301}b"
            static let defaultValue: Int = 1
          }
          var combiningBackslash: Int {
            get {
              self[__Key_combiningBackslash.self]
            }
            set {
              self[__Key_combiningBackslash.self] = newValue
            }
          }

          private nonisolated struct __Key_combiningBackslash: SerenaUI.AppStorageKey {
            static let key: String = "a\\\\\u{0301}b"
            static let defaultValue: Int = 2
          }
          var rawInterpLike: Int {
            get {
              self[__Key_rawInterpLike.self]
            }
            set {
              self[__Key_rawInterpLike.self] = newValue
            }
          }

          private nonisolated struct __Key_rawInterpLike: SerenaUI.AppStorageKey {
            static let key: String = "a\\\\(1)"
            static let defaultValue: Int = 3
          }
          var multiPoundInterpLike: Int {
            get {
              self[__Key_multiPoundInterpLike.self]
            }
            set {
              self[__Key_multiPoundInterpLike.self] = newValue
            }
          }

          private nonisolated struct __Key_multiPoundInterpLike: SerenaUI.AppStorageKey {
            static let key: String = "a\\\\#(1)"
            static let defaultValue: Int = 4
          }
        }
        """
    )
  }

  @Test("Scalar-level emitter escapes trailing raw backslash and Unicode newlines")
  func appStorageScalarEncoderTrailingBackslashAndNewlines() {
    assertValidExpansion(
      #"""
      extension AppStorageValues {
        @Entry(#"a\"#) var trailingBackslash: Int = 5
        @Entry("a\u{2028}b") var lineSeparator: Int = 6
        @Entry("a\u{0085}b") var nextLine: Int = 7
      }
      """#,
      expected: """
        extension AppStorageValues {
          var trailingBackslash: Int {
            get {
              self[__Key_trailingBackslash.self]
            }
            set {
              self[__Key_trailingBackslash.self] = newValue
            }
          }

          private nonisolated struct __Key_trailingBackslash: SerenaUI.AppStorageKey {
            static let key: String = "a\\\\"
            static let defaultValue: Int = 5
          }
          var lineSeparator: Int {
            get {
              self[__Key_lineSeparator.self]
            }
            set {
              self[__Key_lineSeparator.self] = newValue
            }
          }

          private nonisolated struct __Key_lineSeparator: SerenaUI.AppStorageKey {
            static let key: String = "a\\u{2028}b"
            static let defaultValue: Int = 6
          }
          var nextLine: Int {
            get {
              self[__Key_nextLine.self]
            }
            set {
              self[__Key_nextLine.self] = newValue
            }
          }

          private nonisolated struct __Key_nextLine: SerenaUI.AppStorageKey {
            static let key: String = "a\\u{0085}b"
            static let defaultValue: Int = 7
          }
        }
        """
    )
  }

  @Test("AppStorageValues accepts keys at exact 256-byte UTF-8 boundary")
  func appStorageKeyBoundaryLength() {
    let exactASCII = String(repeating: "a", count: 256)
    let asciiOutcome = expandEntryMacro(
      """
      extension AppStorageValues {
        @Entry("\(exactASCII)") var maxAscii: Int = 1
      }
      """
    )
    #expect(asciiOutcome.diagnostics.isEmpty)
    #expect(!asciiOutcome.hasSyntaxErrors)
    #expect(asciiOutcome.expandedSource.contains("static let key: String = \"\(exactASCII)\""))

    // 64 four-byte UTF-8 scalars == exactly 256 UTF-8 bytes.
    let exactEmoji = String(repeating: "\u{1F511}", count: 64)
    #expect(exactEmoji.utf8.count == 256)
    let emojiOutcome = expandEntryMacro(
      """
      extension AppStorageValues {
        @Entry("\(exactEmoji)") var maxEmoji: Int = 1
      }
      """
    )
    #expect(emojiOutcome.diagnostics.isEmpty)
    #expect(!emojiOutcome.hasSyntaxErrors)
  }
}
