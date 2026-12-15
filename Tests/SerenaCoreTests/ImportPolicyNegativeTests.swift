import Testing

extension ImportPolicyAuditTests {
  @Test("Audit rejects banned frameworks, public leaf leaks, negated guards, and semicolon tricks")
  func importPolicyNegativeCases() {
    let cases: [(module: String, code: String, expectedFragment: String)] = [
      ("SerenaCore", "import CoreFoundation", "forbidden framework import"),
      ("SerenaUI", "internal import AudioToolbox", "restricted"),
      ("SerenaMacWindow", "#if os(macOS)\ninternal import Cocoa\n#endif", "forbidden framework"),
      ("SerenaMacWindow", "#if os(macOS)\npublic import AppKit\n#endif", "non-public"),
      ("SerenaMacShell", "#if os(macOS)\npackage import Security\n#endif", "non-public"),
      ("SerenaMacWebView", "#if os(macOS)\n@_exported import WebKit\n#endif", "non-public"),
      ("SerenaUI", "#if os(macOS)\ninternal import AppKit\n#endif", "restricted"),
      ("SerenaMacWindow", "#if os(macOS) || os(Linux)\ninternal import AppKit\n#endif", "guarded"),
      ("SerenaMacWindow", "#if !canImport(AppKit)\ninternal import AppKit\n#endif", "guarded"),
      ("SerenaUI", "let x = 1; import AppKit", "restricted"),
      ("SerenaCore", "import Foundation", "bare import Foundation"),
    ]
    for entry in cases {
      let violations = Self.auditFile(
        relativePath: "Sources/\(entry.module)/Sample.swift", contents: entry.code
      )
      #expect(
        violations.contains { $0.contains(entry.expectedFragment) },
        "Expected '\(entry.expectedFragment)' for \(entry.code), got: \(violations)"
      )
    }
  }
}
