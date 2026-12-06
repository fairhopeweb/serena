public import SwiftSyntax
import SwiftSyntaxBuilder
public import SwiftSyntaxMacros

/// Implements `#shaderABI(of:expectedBytes:expectedAlignment:)` as a `@freestanding(expression)`
/// macro expanding to a `ShaderABICheck` with `MemoryLayout<T>` queries and exact provenance.
public struct ShaderABIMacro: ExpressionMacro {
  public static func expansion(
    of node: some FreestandingMacroExpansionSyntax,
    in context: some MacroExpansionContext
  ) throws -> ExprSyntax {
    let args = node.arguments
    guard let ofArg = MacroSyntaxSupport.argument(named: "of", in: args),
      let bytesArg = MacroSyntaxSupport.argument(named: "expectedBytes", in: args),
      let alignArg = MacroSyntaxSupport.argument(named: "expectedAlignment", in: args)
    else {
      throw MacroSyntaxSupport.diagnosticError(
        at: node,
        id: "shaderABIMissingArguments",
        message:
          "#shaderABI requires 'of:', 'expectedBytes:', and 'expectedAlignment:' arguments"
      )
    }

    guard let typeName = extractMetatypeBase(from: ofArg.expression) else {
      throw MacroSyntaxSupport.diagnosticError(
        at: ofArg.expression,
        id: "shaderABIRequiresMetatype",
        message:
          "#shaderABI 'of:' argument must be a static type expression ending in '.self'"
      )
    }

    if let bytesLiteral = MacroSyntaxSupport.intLiteralValue(of: bytesArg.expression),
      bytesLiteral <= 0
    {
      throw MacroSyntaxSupport.diagnosticError(
        at: bytesArg.expression,
        id: "shaderABINonPositiveBytes",
        message: "#shaderABI 'expectedBytes' must be a positive integer"
      )
    }

    if let alignLiteral = MacroSyntaxSupport.intLiteralValue(of: alignArg.expression),
      alignLiteral <= 0 || (alignLiteral & (alignLiteral - 1)) != 0
    {
      throw MacroSyntaxSupport.diagnosticError(
        at: alignArg.expression,
        id: "shaderABIInvalidAlignment",
        message: "#shaderABI 'expectedAlignment' must be a positive power of two"
      )
    }

    let provenance = MacroSyntaxSupport.provenanceExpr(for: node, in: context)
    return """
      ShaderABICheck(
        typeName: \(literal: typeName),
        actualSize: MemoryLayout<\(raw: typeName)>.size,
        actualStride: MemoryLayout<\(raw: typeName)>.stride,
        actualAlignment: MemoryLayout<\(raw: typeName)>.alignment,
        expectedBytes: \(bytesArg.expression.trimmed),
        expectedAlignment: \(alignArg.expression.trimmed),
        provenance: \(provenance)
      )
      """
  }

  private static func extractMetatypeBase(from expr: ExprSyntax) -> String? {
    let current = MacroSyntaxSupport.unwrapParentheses(expr)
    guard let memberAccess = current.as(MemberAccessExprSyntax.self),
      memberAccess.declName.baseName.text == "self",
      memberAccess.declName.argumentNames == nil,
      let rawBase = memberAccess.base
    else {
      return nil
    }
    let base = MacroSyntaxSupport.unwrapParentheses(rawBase)
    guard isSyntacticTypeExpr(base) else { return nil }
    let name = base.trimmedDescription
    return name.isEmpty ? nil : name
  }

  private static func isSyntacticTypeExpr(_ expr: ExprSyntax) -> Bool {
    if let declRef = expr.as(DeclReferenceExprSyntax.self) {
      return declRef.argumentNames == nil
    }
    if let generic = expr.as(GenericSpecializationExprSyntax.self) {
      return isSyntacticTypeExpr(generic.expression)
    }
    if let member = expr.as(MemberAccessExprSyntax.self) {
      guard let base = member.base,
        member.declName.argumentNames == nil,
        member.declName.baseName.text != "self"
      else {
        return false
      }
      return isSyntacticTypeExpr(base)
    }
    if let optional = expr.as(OptionalChainingExprSyntax.self) {
      return isSyntacticTypeExpr(optional.expression)
    }
    if let tuple = expr.as(TupleExprSyntax.self) {
      return tuple.elements.allSatisfy { isSyntacticTypeExpr($0.expression) }
    }
    if let array = expr.as(ArrayExprSyntax.self) {
      guard array.elements.count == 1, let elem = array.elements.first else { return false }
      return isSyntacticTypeExpr(elem.expression)
    }
    if let dict = expr.as(DictionaryExprSyntax.self),
      case .elements(let list) = dict.content,
      list.count == 1,
      let pair = list.first
    {
      return isSyntacticTypeExpr(pair.key) && isSyntacticTypeExpr(pair.value)
    }
    return false
  }
}
