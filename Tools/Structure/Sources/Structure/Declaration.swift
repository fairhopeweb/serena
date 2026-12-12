import SwiftSyntax

/// Build an identity from the syntax enclosing the braces, not their location or sibling order.
/// Preserve token boundaries but ignore trivia, including comments and signature line wrapping.
func declarationKey(_ body: some BracedSyntax) -> String {
  sequence(first: Syntax(body), next: { $0.parent })
    .compactMap(component).reversed().joined(separator: " / ")
}

private func component(_ node: Syntax) -> String? {
  switch node.as(SyntaxEnum.self) {
  case .extensionDecl(let decl):
    return "extension " + tokens(decl.extendedType, decl.inheritanceClause, decl.genericWhereClause)
  case .functionDecl(let decl):
    let signature = tokens(decl.genericParameterClause, decl.signature, decl.genericWhereClause)
    return scope(decl.modifiers) + "func \(decl.name.text) \(signature)"
  case .initializerDecl(let decl):
    return "init " + tokens(decl.genericParameterClause, decl.signature, decl.genericWhereClause)
  case .deinitializerDecl:
    return "deinit"
  case .patternBinding(let binding):
    let modifiers = binding.parent?.parent?.as(VariableDeclSyntax.self)?.modifiers
    return scope(modifiers) + "var " + tokens(binding.pattern)
  case .subscriptDecl(let decl):
    let signature = tokens(
      decl.genericParameterClause, decl.parameterClause, decl.returnClause, decl.genericWhereClause
    )
    return scope(decl.modifiers) + "subscript " + signature
  case .accessorDecl(let decl):
    return decl.accessorSpecifier.text
  case .accessorBlock(let block):
    if case .getter = block.accessors { return "get" }
    return nil
  default:
    if node.isProtocol((any DeclGroupSyntax).self),
      let decl = node.asProtocol((any NamedDeclSyntax).self)
    {
      return "type " + decl.name.text
    }
    return nil
  }
}

private func scope(_ modifiers: DeclModifierListSyntax?) -> String {
  guard let modifiers else { return "" }
  return modifiers.contains { $0.name.text == "static" || $0.name.text == "class" } ? "static " : ""
}

private func tokens(_ parts: (any SyntaxProtocol)?...) -> String {
  parts.compactMap { $0 }.flatMap { $0.tokens(viewMode: .sourceAccurate) }
    .map(\.text).joined(separator: " ")
}
