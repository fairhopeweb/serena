import SerenaMacrosPlugin
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

internal struct EntryExpansionOutcome {
  internal let expandedSource: String
  internal let diagnostics: [Diagnostic]
  internal let hasSyntaxErrors: Bool
}

internal func expandEntryMacro(_ source: String) -> EntryExpansionOutcome {
  let sourceFile = Parser.parse(source: source)
  let rootContext = BasicMacroExpansionContext(
    sourceFiles: [
      sourceFile: .init(moduleName: "TestModule", fullFilePath: "EntryTests.swift")
    ]
  )
  let expanded = sourceFile.expand(
    macros: ["Entry": EntryMacro.self],
    contextGenerator: { syntax in
      BasicMacroExpansionContext(
        sharingWith: rootContext,
        lexicalContext: syntax.allMacroLexicalContexts()
      )
    },
    indentationWidth: .spaces(2)
  )
  let expandedSource = trimOuterNewlines(expanded.description)
  let reparsed = Parser.parse(source: expandedSource)
  return EntryExpansionOutcome(
    expandedSource: expandedSource,
    diagnostics: rootContext.diagnostics,
    hasSyntaxErrors: reparsed.hasError
  )
}

internal func trimOuterNewlines(_ text: String) -> String {
  var slice = Substring(text)
  while let first = slice.first, first.isNewline {
    slice = slice.dropFirst()
  }
  while let last = slice.last, last.isNewline {
    slice = slice.dropLast()
  }
  return String(slice)
}

internal func assertValidExpansion(
  _ source: String,
  expected: String,
  sourceLocation: Testing.SourceLocation = #_sourceLocation
) {
  let outcome = expandEntryMacro(source)
  #expect(
    outcome.diagnostics.isEmpty,
    "Expected 0 diagnostics, got: \(outcome.diagnostics.map(\.message))",
    sourceLocation: sourceLocation
  )
  #expect(!outcome.hasSyntaxErrors, sourceLocation: sourceLocation)
  #expect(
    outcome.expandedSource == trimOuterNewlines(expected),
    sourceLocation: sourceLocation
  )
}

internal func assertSingleDiagnostic(
  _ source: String,
  containing expectedSubstring: String,
  sourceLocation: Testing.SourceLocation = #_sourceLocation
) {
  let outcome = expandEntryMacro(source)
  let messages = outcome.diagnostics.map(\.message)
  #expect(
    outcome.diagnostics.count == 1,
    "Expected exactly 1 diagnostic, got \(outcome.diagnostics.count): \(messages)",
    sourceLocation: sourceLocation
  )
  guard let first = outcome.diagnostics.first else { return }
  #expect(first.diagMessage.severity == .error, sourceLocation: sourceLocation)
  #expect(
    first.message.contains(expectedSubstring),
    "Diagnostic '\(first.message)' did not contain '\(expectedSubstring)'",
    sourceLocation: sourceLocation
  )
  #expect(!outcome.expandedSource.contains("__Key_"), sourceLocation: sourceLocation)
  #expect(!outcome.expandedSource.contains("self[__Key_"), sourceLocation: sourceLocation)
}

@Suite("SerenaMacros — @Entry EnvironmentValues Expansions")
struct SerenaMacrosTests {
  @Test("EnvironmentValues entry with explicit default value emits nonisolated peer key")
  func environmentValuesWithDefault() {
    assertValidExpansion(
      """
      extension EnvironmentValues {
        @Entry var apiEndpoint: String = "https://api.example.com"
      }
      """,
      expected: """
        extension EnvironmentValues {
          var apiEndpoint: String {
            get {
              self[__Key_apiEndpoint.self]
            }
            set {
              self[__Key_apiEndpoint.self] = newValue
            }
          }

          private nonisolated struct __Key_apiEndpoint: SerenaUI.EnvironmentKey {
            static let defaultValue: String = "https://api.example.com"
          }
        }
        """
    )
  }

  @Test("EnvironmentValues optional entries synthesize nil for T?, Optional<T>, Swift.Optional<T>")
  func environmentValuesOptionalImplicitNil() {
    assertValidExpansion(
      """
      extension EnvironmentValues {
        @Entry var analyticsClient: AnalyticsClient?
        @Entry var auditLogger: Optional<AuditLogger>
        @Entry var tracer: Swift.Optional<Tracer>
      }
      """,
      expected: """
        extension EnvironmentValues {
          var analyticsClient: AnalyticsClient? {
            get {
              self[__Key_analyticsClient.self]
            }
            set {
              self[__Key_analyticsClient.self] = newValue
            }
          }

          private nonisolated struct __Key_analyticsClient: SerenaUI.EnvironmentKey {
            static let defaultValue: AnalyticsClient? = nil
          }
          var auditLogger: Optional<AuditLogger> {
            get {
              self[__Key_auditLogger.self]
            }
            set {
              self[__Key_auditLogger.self] = newValue
            }
          }

          private nonisolated struct __Key_auditLogger: SerenaUI.EnvironmentKey {
            static let defaultValue: Optional<AuditLogger> = nil
          }
          var tracer: Swift.Optional<Tracer> {
            get {
              self[__Key_tracer.self]
            }
            set {
              self[__Key_tracer.self] = newValue
            }
          }

          private nonisolated struct __Key_tracer: SerenaUI.EnvironmentKey {
            static let defaultValue: Swift.Optional<Tracer> = nil
          }
        }
        """
    )
  }

  @Test("Parenthesized optional and double optional types synthesize nil default")
  func environmentValuesParenthesizedAndDoubleOptionals() {
    assertValidExpansion(
      """
      extension EnvironmentValues {
        @Entry var wrappedOpt: (Int)?
        @Entry var parenOpt: (String?)
        @Entry var doubleOpt: Optional<String>?
      }
      """,
      expected: """
        extension EnvironmentValues {
          var wrappedOpt: (Int)? {
            get {
              self[__Key_wrappedOpt.self]
            }
            set {
              self[__Key_wrappedOpt.self] = newValue
            }
          }

          private nonisolated struct __Key_wrappedOpt: SerenaUI.EnvironmentKey {
            static let defaultValue: (Int)? = nil
          }
          var parenOpt: (String?) {
            get {
              self[__Key_parenOpt.self]
            }
            set {
              self[__Key_parenOpt.self] = newValue
            }
          }

          private nonisolated struct __Key_parenOpt: SerenaUI.EnvironmentKey {
            static let defaultValue: (String?) = nil
          }
          var doubleOpt: Optional<String>? {
            get {
              self[__Key_doubleOpt.self]
            }
            set {
              self[__Key_doubleOpt.self] = newValue
            }
          }

          private nonisolated struct __Key_doubleOpt: SerenaUI.EnvironmentKey {
            static let defaultValue: Optional<String>? = nil
          }
        }
        """
    )
  }

  @Test("EnvironmentValues supports public var, backtick identifiers, and closure defaults")
  func environmentValuesModifiersBackticksAndClosures() {
    assertValidExpansion(
      """
      extension EnvironmentValues {
        @Entry public var apiVersion: Int = 2
        @Entry var `default`: String = "fallback"
        @Entry var onEvent: @Sendable (String) -> Void = { _ in }
        @Entry var onCancel: (@Sendable () -> Void)?
      }
      """,
      expected: """
        extension EnvironmentValues {
          public var apiVersion: Int {
            get {
              self[__Key_apiVersion.self]
            }
            set {
              self[__Key_apiVersion.self] = newValue
            }
          }

          private nonisolated struct __Key_apiVersion: SerenaUI.EnvironmentKey {
            static let defaultValue: Int = 2
          }
          var `default`: String {
            get {
              self[__Key_default.self]
            }
            set {
              self[__Key_default.self] = newValue
            }
          }

          private nonisolated struct __Key_default: SerenaUI.EnvironmentKey {
            static let defaultValue: String = "fallback"
          }
          var onEvent: @Sendable (String) -> Void {
            get {
              self[__Key_onEvent.self]
            }
            set {
              self[__Key_onEvent.self] = newValue
            }
          }

          private nonisolated struct __Key_onEvent: SerenaUI.EnvironmentKey {
            static let defaultValue: @Sendable (String) -> Void = { _ in
            }
          }
          var onCancel: (@Sendable () -> Void)? {
            get {
              self[__Key_onCancel.self]
            }
            set {
              self[__Key_onCancel.self] = newValue
            }
          }

          private nonisolated struct __Key_onCancel: SerenaUI.EnvironmentKey {
            static let defaultValue: (@Sendable () -> Void)? = nil
          }
        }
        """
    )
  }

  @Test("public extension EnvironmentValues keeps generated peer key private nonisolated")
  func publicExtensionEnvironmentValues() {
    assertValidExpansion(
      """
      public extension EnvironmentValues {
        @Entry var hostName: String = "localhost"
      }
      """,
      expected: """
        public extension EnvironmentValues {
          var hostName: String {
            get {
              self[__Key_hostName.self]
            }
            set {
              self[__Key_hostName.self] = newValue
            }
          }

          private nonisolated struct __Key_hostName: SerenaUI.EnvironmentKey {
            static let defaultValue: String = "localhost"
          }
        }
        """
    )
  }

  @Test("Module-qualified EnvironmentValues (SerenaUI, Serena, SerenaMacros) and #if blocks")
  func moduleQualifiedEnvironmentValuesAndIfConfig() {
    assertValidExpansion(
      """
      #if DEBUG
        extension SerenaUI.EnvironmentValues {
          @Entry() var debugFlag: Bool = true
        }
        extension Serena.EnvironmentValues {
          @Entry var releaseChannel: String = "canary"
        }
        extension SerenaMacros.EnvironmentValues {
          @Entry nonisolated var macroFlag: Bool = false
        }
      #endif
      """,
      expected: """
        #if DEBUG
          extension SerenaUI.EnvironmentValues {
            var debugFlag: Bool {
              get {
                self[__Key_debugFlag.self]
              }
              set {
                self[__Key_debugFlag.self] = newValue
              }
            }

            private nonisolated struct __Key_debugFlag: SerenaUI.EnvironmentKey {
              static let defaultValue: Bool = true
            }
          }
          extension Serena.EnvironmentValues {
            var releaseChannel: String {
              get {
                self[__Key_releaseChannel.self]
              }
              set {
                self[__Key_releaseChannel.self] = newValue
              }
            }

            private nonisolated struct __Key_releaseChannel: SerenaUI.EnvironmentKey {
              static let defaultValue: String = "canary"
            }
          }
          extension SerenaMacros.EnvironmentValues {
            nonisolated var macroFlag: Bool {
              get {
                self[__Key_macroFlag.self]
              }
              set {
                self[__Key_macroFlag.self] = newValue
              }
            }

            private nonisolated struct __Key_macroFlag: SerenaUI.EnvironmentKey {
              static let defaultValue: Bool = false
            }
          }
        #endif
        """
    )
  }
}
