public import SwiftSyntax
import SwiftSyntaxBuilder
public import SwiftSyntaxMacros

/// Implements `@SerenaScene(name:description:)` as an `@attached(member)` macro synthesizing
/// `static var serenaSceneDescriptor: SceneDescriptor` (matching the enclosing type's visibility)
/// on `struct`, `enum`, or `class` declarations.
public struct SerenaSceneMacro: MemberMacro {
  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    let isSupportedNominal =
      declaration.is(StructDeclSyntax.self)
      || declaration.is(EnumDeclSyntax.self)
      || declaration.is(ClassDeclSyntax.self)
    guard isSupportedNominal else {
      throw MacroSyntaxSupport.diagnosticError(
        at: declaration,
        id: "sceneRequiresNominalType",
        message: "@SerenaScene can only be attached to a struct, enum, or class declaration"
      )
    }

    guard let args = MacroSyntaxSupport.attributeArguments(from: node),
      let nameArg = MacroSyntaxSupport.argument(named: "name", in: args)
    else {
      throw MacroSyntaxSupport.diagnosticError(
        at: node,
        id: "sceneMissingName",
        message: "@SerenaScene requires a 'name:' argument"
      )
    }

    if let literalName = MacroSyntaxSupport.stringLiteralValue(of: nameArg.expression),
      literalName.allSatisfy(\.isWhitespace)
    {
      throw MacroSyntaxSupport.diagnosticError(
        at: nameArg.expression,
        id: "sceneEmptyName",
        message: "@SerenaScene 'name' must be a non-empty string"
      )
    }

    let descriptionExpr: ExprSyntax =
      MacroSyntaxSupport.argument(named: "description", in: args)?.expression.trimmed ?? "\"\""
    let provenance = MacroSyntaxSupport.provenanceExpr(for: declaration, in: context)
    let visibility = accessPrefix(for: declaration.modifiers)

    let member: DeclSyntax = """
      \(raw: visibility)static var serenaSceneDescriptor: SceneDescriptor {
        SceneDescriptor(
          name: \(nameArg.expression.trimmed),
          description: \(descriptionExpr),
          provenance: \(provenance)
        )
      }
      """
    return [member]
  }

  private static func accessPrefix(for modifiers: DeclModifierListSyntax) -> String {
    for modifier in modifiers where modifier.detail == nil {
      switch modifier.name.text {
      case "public", "open":
        return "public "
      case "package":
        return "package "
      default:
        continue
      }
    }
    return ""
  }
}
