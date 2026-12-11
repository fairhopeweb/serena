internal import SwiftDiagnostics
internal import SwiftSyntax
internal import SwiftSyntaxMacros

internal enum EntryTarget: Sendable, Equatable {
  case environmentValues
  case appStorageValues
}

internal struct ValidatedEntry {
  internal let target: EntryTarget
  internal let peerSuffix: String
  internal let type: TypeSyntax
  internal let defaultValue: ExprSyntax
  internal let storageKey: String?
}

internal struct EntryDiagnostic: DiagnosticMessage, Sendable {
  internal let message: String
  internal let diagnosticID: MessageID
  internal let severity: DiagnosticSeverity

  internal init(id: String, message: String, severity: DiagnosticSeverity = .error) {
    self.message = message
    self.diagnosticID = MessageID(domain: "SerenaMacros.EntryMacro", id: id)
    self.severity = severity
  }
}

internal struct EntryFailure: Error {
  internal let diagnostic: Diagnostic
}

extension EntryMacro {
  internal static func validate(
    node: AttributeSyntax,
    declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws(EntryFailure) -> ValidatedEntry {
    let target = try resolveEnclosingTarget(at: node, in: context)
    let (peerSuffix, binding) = try extractSingleStoredBinding(from: declaration)
    let (typeSyntax, defaultValue) = try resolveTypeAndDefault(from: binding, name: peerSuffix)
    let storageKey = try resolveStorageKey(
      for: target,
      attribute: node,
      defaultName: peerSuffix
    )

    return ValidatedEntry(
      target: target,
      peerSuffix: peerSuffix,
      type: typeSyntax,
      defaultValue: defaultValue,
      storageKey: storageKey
    )
  }

  private static func extractSingleStoredBinding(
    from declaration: some DeclSyntaxProtocol
  ) throws(EntryFailure) -> (String, PatternBindingSyntax) {
    guard let variableDecl = declaration.as(VariableDeclSyntax.self) else {
      throw makeFailure(
        at: declaration,
        id: "requires-var-declaration",
        message: "@Entry can only be applied to 'var' property declarations"
      )
    }

    if variableDecl.bindingSpecifier.tokenKind != .keyword(.var) {
      let keyword = variableDecl.bindingSpecifier.trimmedDescription
      throw makeFailure(
        at: variableDecl.bindingSpecifier,
        id: "requires-var-binding",
        message: "@Entry can only be applied to 'var' properties, not '\(keyword)'"
      )
    }

    if let forbiddenModifier = firstForbiddenModifier(in: variableDecl.modifiers) {
      let keyword = forbiddenModifier.name.trimmedDescription
      throw makeFailure(
        at: forbiddenModifier,
        id: "forbidden-modifier",
        message: "@Entry cannot be applied to '\(keyword)' properties"
      )
    }

    guard variableDecl.bindings.count == 1, let binding = variableDecl.bindings.first else {
      throw makeFailure(
        at: variableDecl.bindings,
        id: "multiple-bindings",
        message: "@Entry can only be applied to a single variable binding"
      )
    }

    guard let identifierPattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
      throw makeFailure(
        at: binding.pattern,
        id: "requires-identifier-pattern",
        message: "@Entry requires a simple identifier property name"
      )
    }

    let rawIdentifierText = identifierPattern.identifier.text
    let peerSuffix = stripBackticks(rawIdentifierText)
    guard isValidSwiftIdentifier(peerSuffix) else {
      let msg =
        "@Entry does not support raw identifier '\(rawIdentifierText)'; "
        + "use a standard Swift identifier"
      throw makeFailure(
        at: identifierPattern,
        id: "unsupported-raw-identifier",
        message: msg
      )
    }

    if let accessorBlock = binding.accessorBlock {
      throw makeFailure(
        at: accessorBlock,
        id: "existing-accessors",
        message: "@Entry cannot be applied to properties with existing accessors or observers"
      )
    }

    return (peerSuffix, binding)
  }

  private static func resolveTypeAndDefault(
    from binding: PatternBindingSyntax,
    name: String
  ) throws(EntryFailure) -> (TypeSyntax, ExprSyntax) {
    guard let typeAnnotation = binding.typeAnnotation else {
      throw makeFailure(
        at: binding.pattern,
        id: "missing-type-annotation",
        message: "@Entry requires an explicit type annotation"
      )
    }

    let typeSyntax = typeAnnotation.type.trimmed
    if isImplicitlyUnwrappedOptional(typeSyntax) {
      throw makeFailure(
        at: typeAnnotation.type,
        id: "implicitly-unwrapped-optional",
        message: "@Entry does not support implicitly unwrapped optional types; use '?' instead"
      )
    }

    if let initializer = binding.initializer {
      return (typeSyntax, initializer.value.trimmed)
    }

    if isOptionalType(typeSyntax) {
      return (typeSyntax, ExprSyntax(NilLiteralExprSyntax()))
    }

    let typeName = typeSyntax.trimmedDescription
    let msg =
      "@Entry property '\(name)' of non-optional type '\(typeName)' requires a default value"
    throw makeFailure(at: binding, id: "missing-default-value", message: msg)
  }

  private static func resolveEnclosingTarget(
    at node: AttributeSyntax,
    in context: some MacroExpansionContext
  ) throws(EntryFailure) -> EntryTarget {
    guard context.lexicalContext.count == 1,
      let enclosing = context.lexicalContext.first?.as(ExtensionDeclSyntax.self),
      let target = matchTargetType(enclosing.extendedType)
    else {
      throw makeFailure(
        at: node,
        id: "unsupported-enclosing-type",
        message:
          "@Entry can only be used inside an extension of 'EnvironmentValues' or 'AppStorageValues'"
      )
    }

    if enclosing.genericWhereClause != nil {
      throw makeFailure(
        at: node,
        id: "constrained-extension",
        message: "@Entry cannot be used inside a constrained extension"
      )
    }

    return target
  }

  private static func matchTargetType(_ type: TypeSyntax) -> EntryTarget? {
    if let identifier = type.as(IdentifierTypeSyntax.self),
      identifier.genericArgumentClause == nil
    {
      return matchTypeName(stripBackticks(identifier.name.text))
    }
    if let member = type.as(MemberTypeSyntax.self),
      member.genericArgumentClause == nil,
      let base = member.baseType.as(IdentifierTypeSyntax.self),
      base.genericArgumentClause == nil
    {
      let moduleName = stripBackticks(base.name.text)
      guard moduleName == "SerenaUI" || moduleName == "Serena" || moduleName == "SerenaMacros"
      else {
        return nil
      }
      return matchTypeName(stripBackticks(member.name.text))
    }
    return nil
  }

  private static func matchTypeName(_ name: String) -> EntryTarget? {
    switch name {
    case "EnvironmentValues":
      return .environmentValues
    case "AppStorageValues":
      return .appStorageValues
    default:
      return nil
    }
  }

  private static func firstForbiddenModifier(
    in modifiers: DeclModifierListSyntax
  ) -> DeclModifierSyntax? {
    for modifier in modifiers {
      switch modifier.name.tokenKind {
      case .keyword(.static), .keyword(.class), .keyword(.lazy),
        .keyword(.weak), .keyword(.unowned):
        return modifier
      default:
        continue
      }
    }
    return nil
  }

  private static func isImplicitlyUnwrappedOptional(_ type: TypeSyntax) -> Bool {
    if type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
      return true
    }
    if let unwrapped = unwrapSingleTupleElement(type) {
      return isImplicitlyUnwrappedOptional(unwrapped)
    }
    return false
  }

  private static func isOptionalType(_ type: TypeSyntax) -> Bool {
    if type.is(OptionalTypeSyntax.self) {
      return true
    }
    if let identifier = type.as(IdentifierTypeSyntax.self),
      stripBackticks(identifier.name.text) == "Optional",
      identifier.genericArgumentClause?.arguments.count == 1
    {
      return true
    }
    if let member = type.as(MemberTypeSyntax.self),
      stripBackticks(member.name.text) == "Optional",
      member.genericArgumentClause?.arguments.count == 1,
      let base = member.baseType.as(IdentifierTypeSyntax.self),
      base.genericArgumentClause == nil,
      stripBackticks(base.name.text) == "Swift"
    {
      return true
    }
    if let unwrapped = unwrapSingleTupleElement(type) {
      return isOptionalType(unwrapped)
    }
    return false
  }

  private static func unwrapSingleTupleElement(_ type: TypeSyntax) -> TypeSyntax? {
    guard let tuple = type.as(TupleTypeSyntax.self),
      tuple.elements.count == 1,
      let element = tuple.elements.first,
      element.firstName == nil,
      element.ellipsis == nil
    else {
      return nil
    }
    return element.type
  }

  internal static func isValidSwiftIdentifier(_ name: String) -> Bool {
    let scalars = name.unicodeScalars
    guard let first = scalars.first else { return false }
    guard first == "_" || first.properties.isXIDStart else { return false }
    for scalar in scalars.dropFirst() {
      guard scalar == "_" || scalar.properties.isXIDContinue else { return false }
    }
    return true
  }

  internal static func stripBackticks(_ identifier: String) -> String {
    guard identifier.count >= 2, identifier.hasPrefix("`"), identifier.hasSuffix("`") else {
      return identifier
    }
    return String(identifier.dropFirst().dropLast())
  }

  internal static func makeFailure(
    at node: some SyntaxProtocol,
    id: String,
    message: String
  ) -> EntryFailure {
    EntryFailure(
      diagnostic: Diagnostic(
        node: Syntax(node),
        message: EntryDiagnostic(id: id, message: message)
      )
    )
  }
}
