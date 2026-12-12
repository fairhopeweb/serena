import Testing

@Suite("Capability-based import boundaries")
struct ImportPolicyCapabilityTests {
  private static let blockingIO = "Sources/SerenaCore/BlockingFileIO.swift"
  private static let formatting = "Sources/SerenaI18n/Formatters.swift"

  @Test("Dispatch is available only at blocking I/O, headless main and macOS boundaries")
  func dispatchBoundaries() {
    let code = "#if canImport(Dispatch)\ninternal import Dispatch\n#endif"
    for path in [
      Self.blockingIO,
      "Sources/SerenaCore/BlockingFileIO+Queue.swift",
      "Sources/SerenaAppTooling/AppRunner+HeadlessMain.swift",
      "Sources/SerenaMacWindow/Window.swift",
      "Sources/SerenaMacShell/Shell.swift",
      "Sources/SerenaMacWebView/Web.swift",
      "Sources/SerenaMetal/Renderer.swift",
    ] {
      #expect(ImportPolicyAuditTests.auditFile(relativePath: path, contents: code).isEmpty)
    }
    for path in [
      "Sources/SerenaCore/Other.swift",
      "Sources/SerenaCore/BlockingFileIOModel.swift",
      "Sources/SerenaCore/BlockingFileIO+.swift",
      "Sources/SerenaCore/BlockingFileIO+Queue/Other.swift",
      "Sources/SerenaCore/BlockingFileIO/Other.swift",
      "Sources/SerenaUI/BlockingFileIO.swift",
      "Sources/SerenaAppTooling/Other.swift",
      "Sources/SerenaRuntime/Execution/MainThreadAwaiter.swift",
      "Sources/Serena/App.swift",
      Self.formatting,
      "Examples/SerenaCore/BlockingFileIO.swift",
    ] {
      expectViolation("restricted", path: path, code: code)
    }
  }

  @Test("Internationalization is opt-in; networking and XML have no leaf exceptions")
  func foundationBoundaries() {
    let code = guarded("FoundationInternationalization", prefix: "private")
    #expect(ImportPolicyAuditTests.auditFile(relativePath: Self.formatting, contents: code).isEmpty)
    for path in [
      Self.blockingIO,
      "Sources/Serena/App.swift",
      "Sources/SerenaUI/Views/View.swift",
      "Sources/SerenaDesktop/App.swift",
      "Sources/SerenaMacWindow/Window.swift",
      "Examples/SerenaI18n/Formatters.swift",
    ] {
      expectViolation("restricted", path: path, code: code)
    }
    for module in ["FoundationNetworking", "FoundationXML", "SwiftUI", "UIKit", "CoreText"] {
      expectViolation("forbidden", path: Self.formatting, code: guarded(module, prefix: "internal"))
    }
  }

  @Test("Positive availability is required in every conditional branch")
  func availabilityGuards() {
    for (path, module) in [
      (Self.blockingIO, "Dispatch"),
      ("Sources/SerenaMacWindow/Window.swift", "Dispatch"),
      (Self.formatting, "FoundationInternationalization"),
    ] {
      let condition = "canImport(\(module))"
      let statement = "private import \(module)"
      let valid = "#if os(macOS)\n#if \(condition) && DEBUG\n\(statement)\n#endif\n#endif"
      #expect(ImportPolicyAuditTests.auditFile(relativePath: path, contents: valid).isEmpty)
      for code in [
        statement,
        "#if os(macOS)\n\(statement)\n#endif",
        "#if canImport(Other)\n\(statement)\n#endif",
        "#if !\(condition)\n\(statement)\n#endif",
        "#if \(condition) || DEBUG\n\(statement)\n#endif",
        "#if \(condition)\n#else\n\(statement)\n#endif",
        "#if \(condition)\n#elseif\tDEBUG\n\(statement)\n#endif",
        "#if \(condition)\n#elseif(os(macOS))\n\(statement)\n#endif",
        "#if \(condition)\n#endif\n\(statement)",
      ] {
        expectViolation("guarded", path: path, code: code)
      }
    }
  }

  @Test("Leaf imports must explicitly be internal or private and non-exported")
  func visibility() {
    for (path, module) in [
      (Self.blockingIO, "Dispatch"),
      (Self.formatting, "FoundationInternationalization"),
      ("Sources/SerenaMacWindow/Window.swift", "AppKit"),
    ] {
      for prefix in ["internal", "private", "@preconcurrency private"] {
        let code = guarded(module, prefix: prefix)
        #expect(ImportPolicyAuditTests.auditFile(relativePath: path, contents: code).isEmpty)
      }
      for prefix in [
        "", "public", "package", "fileprivate", "@_exported", "@_exported internal",
        "@_exported\nprivate", "@_exported/**/internal",
      ] {
        expectViolation("non-public", path: path, code: guarded(module, prefix: prefix))
      }
    }
  }

  @Test("Selective imports, comments and line breaks do not bypass restrictions")
  func importSyntax() {
    for code in [
      "let x = 1; import class Dispatch.DispatchQueue",
      "internal/**/import/**/Dispatch",
      "import\nDispatch",
      "import `Dispatch`",
      "import struct\nFoundationInternationalization.SomeType",
    ] {
      expectViolation("restricted", path: "Sources/SerenaUI/Views/View.swift", code: code)
    }
  }

  @Test("Comment delimiters in Swift strings cannot conceal a following import")
  func quotedCommentMarkers() {
    let path = "Sources/SerenaUI/Views/View.swift"
    for literal in [
      #""/*""#,
      #""escaped \" /*""#,
      #""//""#,
      ##"#"embedded " /*"#"##,
      ###"##"escaped \##" /*"##"###,
      #""\(format("/*"))""#,
      "#\"\"\"\n\"\"\" /*\n\"\"\"#",
    ] {
      let declaration = "let text = \(literal)"
      for separator in ["\n", "; "] {
        let code = declaration + separator + "private import Dispatch"
        expectViolation("restricted", path: path, code: code)
      }
    }
  }

  @Test("Imports inside literals and nested block comments are ignored")
  func quotedImports() {
    let code = ##"""
      let first = "/*; import Dispatch"
      let second = #"embedded "; import Dispatch"#
      /* outer /* nested */
      import Dispatch
      */
      """##
    let path = "Sources/SerenaUI/Views/View.swift"
    #expect(ImportPolicyAuditTests.auditFile(relativePath: path, contents: code).isEmpty)
  }

  private func guarded(_ module: String, prefix: String) -> String {
    "#if canImport(\(module))\n\(prefix) import \(module)\n#endif"
  }

  private func expectViolation(_ reason: String, path: String, code: String) {
    let violations = ImportPolicyAuditTests.auditFile(relativePath: path, contents: code)
    #expect(
      violations.contains { $0.contains(reason) },
      "Expected \(reason) for \(path): \(code), got \(violations)"
    )
  }
}
