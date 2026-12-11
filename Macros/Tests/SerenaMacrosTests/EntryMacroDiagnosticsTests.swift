import SerenaMacrosPlugin
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

@Suite("SerenaMacros — @Entry Declaration & Scope Diagnostics")
struct EntryMacroDiagnosticsTests {
  @Test("Rejects let, static, class, lazy, weak, unowned, and non-var declarations")
  func rejectsInvalidDeclarationKindsAndModifiers() {
    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry let token: String = "abc"
      }
      """,
      containing: "'var' properties, not 'let'"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry static var count: Int = 0
      }
      """,
      containing: "'static' properties"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry class var shared: Int = 0
      }
      """,
      containing: "'class' properties"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry lazy var deferred: Int = 0
      }
      """,
      containing: "'lazy' properties"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry weak var weakRef: AnyObject?
      }
      """,
      containing: "'weak' properties"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry unowned var unownedRef: AnyObject
      }
      """,
      containing: "'unowned' properties"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry func helper() {}
      }
      """,
      containing: "'var' property declarations"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry struct Nested {}
      }
      """,
      containing: "'var' property declarations"
    )
  }

  @Test("Rejects computed properties, property observers, and non-identifier patterns")
  func rejectsAccessorsObserversAndPatterns() {
    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var computed: Int { 1 }
      }
      """,
      containing: "existing accessors or observers"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var watched: Int = 0 {
          didSet {}
        }
      }
      """,
      containing: "existing accessors or observers"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var observed: Int = 0 {
          willSet {}
        }
      }
      """,
      containing: "existing accessors or observers"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var (a, b): (Int, Int) = (1, 2)
      }
      """,
      containing: "simple identifier"
    )
  }

  @Test("Rejects SE-0451 raw identifiers cleanly without emitting malformed or injected syntax")
  func rejectsRawIdentifiers() {
    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var `api-endpoint`: String = "https://example.com"
      }
      """,
      containing: "does not support raw identifier"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry var `my key`: Int = 1
      }
      """,
      containing: "does not support raw identifier"
    )

    let injected =
      "`x: SerenaUI.EnvironmentKey { static let defaultValue: Int = 0 }; struct Injected`"
    let injectionSource = """
      extension EnvironmentValues {
        @Entry var \(injected): Int = 1
      }
      """
    let outcome = expandEntryMacro(injectionSource)
    #expect(outcome.diagnostics.count == 1)
    #expect(outcome.diagnostics.first?.diagMessage.severity == .error)
    #expect(outcome.diagnostics.first?.message.contains("does not support raw identifier") == true)
    #expect(!outcome.expandedSource.contains("__Key_"))
    #expect(!outcome.expandedSource.contains("private nonisolated struct"))
  }

  @Test("Rejects multiple bindings with 1 diagnostic directly and no expansion in pipeline")
  func rejectsMultipleBindings() throws {
    let source = """
      extension EnvironmentValues {
        @Entry var a: Int = 1, b: Int = 2
      }
      """
    let file = Parser.parse(source: source)
    let extDecl = try #require(
      file.statements.first?.item.as(ExtensionDeclSyntax.self)
    )
    let varDecl = try #require(
      extDecl.memberBlock.members.first?.decl.as(VariableDeclSyntax.self)
    )
    let attr = try #require(varDecl.attributes.first?.as(AttributeSyntax.self))
    let context = BasicMacroExpansionContext(
      lexicalContext: varDecl.allMacroLexicalContexts()
    )

    let accessors = try EntryMacro.expansion(of: attr, providingAccessorsOf: varDecl, in: context)
    let peers = try EntryMacro.expansion(of: attr, providingPeersOf: varDecl, in: context)
    #expect(accessors.isEmpty)
    #expect(peers.isEmpty)
    #expect(context.diagnostics.count == 1)
    #expect(context.diagnostics.first?.diagMessage.severity == .error)
    #expect(context.diagnostics.first?.message.contains("single variable binding") == true)

    let pipeline = expandEntryMacro(source)
    #expect(!pipeline.diagnostics.isEmpty)
    #expect(!pipeline.expandedSource.contains("__Key_"))
  }

  @Test("Rejects missing type annotation, IUO (including parenthesized), and missing default")
  func rejectsMissingTypeIUOAndMissingDefault() {
    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var count: Int
      }
      """,
      containing: "requires a default value"
    )

    assertSingleDiagnostic(
      """
      extension AppStorageValues {
        @Entry var width: Double
      }
      """,
      containing: "requires a default value"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var inferred = 0
      }
      """,
      containing: "explicit type annotation"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var untyped
      }
      """,
      containing: "explicit type annotation"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var implicitUnwrapped: String!
      }
      """,
      containing: "implicitly unwrapped optional"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        @Entry var parenIUO: (String!)
      }
      """,
      containing: "implicitly unwrapped optional"
    )
  }

  @Test("Rejects unsupported enclosing types, constrained extensions, and nested scopes")
  func rejectsUnsupportedEnclosingTypes() {
    assertSingleDiagnostic(
      """
      struct Foo {
        @Entry var bar: Int = 1
      }
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )

    assertSingleDiagnostic(
      """
      extension Int {
        @Entry var bar: Int = 1
      }
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )

    assertSingleDiagnostic(
      """
      extension OtherModule.EnvironmentValues {
        @Entry var bar: Int = 1
      }
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues where Self: Equatable {
        @Entry var constrained: Int = 1
      }
      """,
      containing: "constrained extension"
    )

    assertSingleDiagnostic(
      """
      @Entry var topLevel: Int = 1
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        func helper() {
          @Entry var local: Int = 1
        }
      }
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )

    assertSingleDiagnostic(
      """
      extension EnvironmentValues {
        struct Nested {
          @Entry var nested: Int = 1
        }
      }
      """,
      containing: "'EnvironmentValues' or 'AppStorageValues'"
    )
  }
}
