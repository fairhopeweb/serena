internal import SwiftDiagnostics
public import SwiftSyntax
internal import SwiftSyntaxBuilder
public import SwiftSyntaxMacros

/// Attached accessor and peer macro generating `EnvironmentKey` or `AppStorageKey` descriptors
/// and typed subscript accessors for `@Entry` properties.
public struct EntryMacro: AccessorMacro, PeerMacro {
  public static func expansion(
    of node: AttributeSyntax,
    providingAccessorsOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [AccessorDeclSyntax] {
    // PeerMacro emits the single authoritative diagnostic on invalid declarations so callers never
    // receive duplicate errors from both attached macro roles.
    let entry: ValidatedEntry
    do {
      entry = try validate(node: node, declaration: declaration, in: context)
    } catch {
      return []
    }
    return [
      """
      get {
        self[__Key_\(raw: entry.peerSuffix).self]
      }
      """,
      """
      set {
        self[__Key_\(raw: entry.peerSuffix).self] = newValue
      }
      """,
    ]
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    do {
      let entry = try validate(node: node, declaration: declaration, in: context)
      return [makePeerDeclaration(for: entry)]
    } catch {
      context.diagnose(error.diagnostic)
      return []
    }
  }

  private static func makePeerDeclaration(for entry: ValidatedEntry) -> DeclSyntax {
    switch entry.target {
    case .environmentValues:
      return """
        private nonisolated struct __Key_\(raw: entry.peerSuffix): SerenaUI.EnvironmentKey {
          static let defaultValue: \(entry.type) = \(entry.defaultValue)
        }
        """
    case .appStorageValues:
      let keyLiteral = makeEscapedStringLiteral(entry.storageKey ?? entry.peerSuffix)
      return """
        private nonisolated struct __Key_\(raw: entry.peerSuffix): SerenaUI.AppStorageKey {
          static let key: String = \(keyLiteral)
          static let defaultValue: \(entry.type) = \(entry.defaultValue)
        }
        """
    }
  }
}
