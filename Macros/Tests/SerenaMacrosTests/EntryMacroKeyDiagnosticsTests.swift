import Testing

@Suite("SerenaMacros — @Entry Storage Key & Escape Diagnostics")
struct EntryMacroKeyDiagnosticsTests {
  @Test("Rejects custom keys on EnvironmentValues and interpolated or empty AppStorage keys")
  func rejectsEnvironmentAndInterpolatedOrEmptyKeys() {
    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry("env.key") var endpoint: String = "https://example.com"
      }
      """,
      containing: "does not accept a custom storage key on EnvironmentValues"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("prefix.\\(suffix)") var dynamicKey: String = "a"
      }
      """,
      containing: "string interpolation"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry(#"prefix.\\#(suffix)"#) var rawInterpolated: String = "a"
      }
      """,
      containing: "string interpolation"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("") var emptyKey: Int = 1
      }
      """,
      containing: "must not be empty"
    )
  }

  @Test("Rejects control characters and >256 UTF-8 byte AppStorage keys (explicit and default)")
  func rejectsControlAndOverlongStorageKeys() {
    for controlCase in [
      "\"bad\\0key\"",
      "\"bad\\nkey\"",
      "\"bad\\tkey\"",
      "\"bad\\rkey\"",
      "\"bad\\u{0000}key\"",
      "\"bad\\u{001F}key\"",
      "\"bad\\u{007F}key\"",
      "#\"bad\\#nkey\"#",
    ] {
      assertSingleDiagnostic(
        """
        extension AppStorageValues {
          @Entry(\(controlCase)) var badControl: Int = 1
        }
        """,
        containing: "NUL or ASCII control characters"
      )
    }

    let overASCII = String(repeating: "x", count: 257)
    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("\(overASCII)") var tooLongAscii: Int = 1
      }
      """,
      containing: "256 UTF-8 bytes"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry var \(overASCII): Int = 1
      }
      """,
      containing: "256 UTF-8 bytes"
    )

    let overEmoji = String(repeating: "\u{1F511}", count: 65)
    #expect(overEmoji.utf8.count == 260)
    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("\(overEmoji)") var tooLongEmoji: Int = 1
      }
      """,
      containing: "256 UTF-8 bytes"
    )
  }

  @Test("Rejects invalid and malformed escape sequences in AppStorage keys")
  func rejectsInvalidEscapeSequences() {
    for badEscape in [
      "\"bad\\qkey\"",
      "\"bad\\u{}key\"",
      "\"bad\\u{D800}key\"",
      "\"bad\\u{110000}key\"",
      "\"bad\\u{123456789}key\"",
    ] {
      assertSingleDiagnostic(
        """
        extension AppStorageValues {
          @Entry(\(badEscape)) var badEscapeProp: Int = 1
        }
        """,
        containing: "escape sequence"
      )
    }

    // Trailing backslash inside a malformed unclosed string segment hits end-of-segment check.
    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("trailing\\
        ) var trailingBackslashProp: Int = 1
      }
      """,
      containing: "escape sequence"
    )
  }

  @Test("Rejects non-literal, labeled, extra, and multiline AppStorage key arguments")
  func rejectsMalformedStorageKeyArguments() {
    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry(runtimeKey) var nonLiteral: Int = 1
      }
      """,
      containing: "static string literal"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry(key: "prefs.a") var labeledKey: Int = 1
      }
      """,
      containing: "must be unlabeled"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry("a", "b") var extraArgs: Int = 1
      }
      """,
      containing: "at most one unlabeled string literal"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry(\"\"\"
        prefs.multiline
        \"\"\") var multilineKey: Int = 1
      }
      """,
      containing: "single-line static string literal"
    )
  }
}
