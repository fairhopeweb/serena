public import SwiftSyntax
import SwiftSyntaxBuilder
public import SwiftSyntaxMacros

/// Implements `@SerenaKnob(id:min:max:label:)` as an `@attached(peer)` macro generating a
/// `static var __serenaKnob_<property>: KnobDescriptor` peer declaration.
public struct SerenaKnobMacro: PeerMacro {
  private struct ParsedArguments {
    let idExpr: ExprSyntax
    let idLiteral: String?
    let minExpr: ExprSyntax?
    let minLiteral: Double?
    let maxExpr: ExprSyntax?
    let maxLiteral: Double?
    let labelExpr: ExprSyntax?
    let labelLiteral: String?
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    let (binding, propertyName, modifiers) = try validateProperty(declaration)
    let resolvedType = try KnobTypeResolver.resolve(from: binding)
    let parsed = try parseArguments(from: node, resolvedType: resolvedType)
    let provenance = MacroSyntaxSupport.provenanceExpr(for: declaration, in: context)
    let peer = buildPeerDecl(
      accessPrefix: accessPrefix(for: modifiers),
      propertyName: propertyName,
      resolvedType: resolvedType,
      arguments: parsed,
      provenance: provenance
    )
    return [peer]
  }

  private static func validateProperty(
    _ declaration: some DeclSyntaxProtocol
  ) throws -> (PatternBindingSyntax, String, DeclModifierListSyntax) {
    guard let varDecl = declaration.as(VariableDeclSyntax.self) else {
      throw MacroSyntaxSupport.diagnosticError(
        at: declaration,
        id: "knobRequiresProperty",
        message: "@SerenaKnob can only be attached to a stored property declaration"
      )
    }
    guard varDecl.bindings.count == 1, let binding = varDecl.bindings.first else {
      throw MacroSyntaxSupport.diagnosticError(
        at: varDecl,
        id: "knobSingleBinding",
        message: "@SerenaKnob can only be attached to a single stored property binding"
      )
    }
    guard let identPattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
      throw MacroSyntaxSupport.diagnosticError(
        at: binding.pattern,
        id: "knobIdentifierPattern",
        message: "@SerenaKnob requires a simple identifier property name"
      )
    }
    if isComputedProperty(binding) {
      throw MacroSyntaxSupport.diagnosticError(
        at: binding,
        id: "knobMustBeStored",
        message: "@SerenaKnob cannot be attached to a computed property"
      )
    }
    let cleanName = stripBackticks(identPattern.identifier.text)
    return (binding, cleanName, varDecl.modifiers)
  }

  private static func stripBackticks(_ raw: String) -> String {
    if raw.count >= 2 && raw.hasPrefix("`") && raw.hasSuffix("`") {
      return String(raw.dropFirst().dropLast())
    }
    return raw
  }

  private static func isComputedProperty(_ binding: PatternBindingSyntax) -> Bool {
    guard let accessorBlock = binding.accessorBlock else { return false }
    switch accessorBlock.accessors {
    case .getter:
      return true
    case .accessors(let list):
      for accessor in list {
        let kind = accessor.accessorSpecifier.text
        if kind != "willSet" && kind != "didSet" {
          return true
        }
      }
      return false
    }
  }

  private static func parseArguments(
    from node: AttributeSyntax,
    resolvedType: KnobResolvedType
  ) throws -> ParsedArguments {
    guard let args = MacroSyntaxSupport.attributeArguments(from: node),
      let idArg = MacroSyntaxSupport.argument(named: "id", in: args)
    else {
      throw MacroSyntaxSupport.diagnosticError(
        at: node,
        id: "knobMissingID",
        message: "@SerenaKnob requires an 'id:' argument"
      )
    }
    let idLiteral = MacroSyntaxSupport.stringLiteralValue(of: idArg.expression)
    if let idText = idLiteral, idText.allSatisfy(\.isWhitespace) {
      throw MacroSyntaxSupport.diagnosticError(
        at: idArg.expression,
        id: "knobEmptyID",
        message: "@SerenaKnob 'id' must be a non-empty string"
      )
    }
    let minArg = MacroSyntaxSupport.argument(named: "min", in: args)
    let maxArg = MacroSyntaxSupport.argument(named: "max", in: args)
    let labelArg = MacroSyntaxSupport.argument(named: "label", in: args)

    let (minExpr, minLiteral, maxExpr, maxLiteral) = try validateBounds(
      minArg: minArg,
      maxArg: maxArg,
      fallbackAnchor: idArg.expression,
      resolvedType: resolvedType
    )

    let labelExpr = labelArg.flatMap {
      MacroSyntaxSupport.isNilLiteral($0.expression) ? nil : $0.expression.trimmed
    }
    let labelLiteral = labelExpr.flatMap(MacroSyntaxSupport.stringLiteralValue(of:))
    return ParsedArguments(
      idExpr: idArg.expression.trimmed,
      idLiteral: idLiteral,
      minExpr: minExpr,
      minLiteral: minLiteral,
      maxExpr: maxExpr,
      maxLiteral: maxLiteral,
      labelExpr: labelExpr,
      labelLiteral: labelLiteral
    )
  }

  private static func validateBounds(
    minArg: LabeledExprSyntax?,
    maxArg: LabeledExprSyntax?,
    fallbackAnchor: ExprSyntax,
    resolvedType: KnobResolvedType
  ) throws -> (ExprSyntax?, Double?, ExprSyntax?, Double?) {
    let minExpr = minArg.flatMap {
      MacroSyntaxSupport.isNilLiteral($0.expression) ? nil : $0.expression.trimmed
    }
    let maxExpr = maxArg.flatMap {
      MacroSyntaxSupport.isNilLiteral($0.expression) ? nil : $0.expression.trimmed
    }

    if !resolvedType.isNumeric {
      let badBoundNode: ExprSyntax? =
        minExpr != nil ? minArg?.expression : (maxExpr != nil ? maxArg?.expression : nil)
      if let badBound = badBoundNode {
        throw MacroSyntaxSupport.diagnosticError(
          at: badBound,
          id: "knobBoundsOnNonNumeric",
          message: "@SerenaKnob 'min' and 'max' bounds are only valid for numeric properties"
        )
      }
    }

    if let minArg, minExpr != nil, MacroSyntaxSupport.isNonFiniteNumericExpr(minArg.expression) {
      throw MacroSyntaxSupport.diagnosticError(
        at: minArg.expression,
        id: "knobNonFiniteBound",
        message: "@SerenaKnob 'min' must be a finite numeric value"
      )
    }
    if let maxArg, maxExpr != nil, MacroSyntaxSupport.isNonFiniteNumericExpr(maxArg.expression) {
      throw MacroSyntaxSupport.diagnosticError(
        at: maxArg.expression,
        id: "knobNonFiniteBound",
        message: "@SerenaKnob 'max' must be a finite numeric value"
      )
    }

    let minLiteral = minExpr.flatMap(MacroSyntaxSupport.doubleLiteralValue(of:))
    let maxLiteral = maxExpr.flatMap(MacroSyntaxSupport.doubleLiteralValue(of:))
    if let minVal = minLiteral, let maxVal = maxLiteral {
      let anchor: ExprSyntax = maxArg?.expression ?? fallbackAnchor
      let minText = MacroSyntaxSupport.formatJSONNumber(minVal)
      let maxText = MacroSyntaxSupport.formatJSONNumber(maxVal)
      if minVal > maxVal {
        throw MacroSyntaxSupport.diagnosticError(
          at: anchor,
          id: "knobInvalidRange",
          message:
            "@SerenaKnob 'min' (\(minText)) must be less than or equal to 'max' (\(maxText))"
        )
      }
      if resolvedType.kindCase == "int" && minVal.rounded(.up) > maxVal.rounded(.down) {
        throw MacroSyntaxSupport.diagnosticError(
          at: anchor,
          id: "knobEmptyIntRange",
          message:
            "@SerenaKnob integer range [\(minText), \(maxText)] contains no valid integer values"
        )
      }
    }
    return (minExpr, minLiteral, maxExpr, maxLiteral)
  }

  private static func buildPeerDecl(
    accessPrefix: String,
    propertyName: String,
    resolvedType: KnobResolvedType,
    arguments: ParsedArguments,
    provenance: ExprSyntax
  ) -> DeclSyntax {
    let minClause: ExprSyntax = arguments.minExpr ?? "nil"
    let maxClause: ExprSyntax = arguments.maxExpr ?? "nil"
    let labelClause: ExprSyntax = arguments.labelExpr ?? "nil"

    let canBakeSchema =
      arguments.idLiteral != nil
      && (arguments.minExpr == nil || arguments.minLiteral != nil)
      && (arguments.maxExpr == nil || arguments.maxLiteral != nil)
      && (arguments.labelExpr == nil || arguments.labelLiteral != nil)

    if canBakeSchema, let idText = arguments.idLiteral {
      let schema = buildSchemaSnippet(
        id: idText,
        resolvedType: resolvedType,
        min: arguments.minLiteral,
        max: arguments.maxLiteral,
        label: arguments.labelLiteral
      )
      return """
        \(raw: accessPrefix)static var __serenaKnob_\(raw: propertyName): KnobDescriptor {
          KnobDescriptor(
            id: \(arguments.idExpr),
            propertyName: \(literal: propertyName),
            typeName: \(literal: resolvedType.typeName),
            kind: .\(raw: resolvedType.kindCase),
            min: \(minClause),
            max: \(maxClause),
            label: \(labelClause),
            jsonSchemaSnippet: \(literal: schema),
            provenance: \(provenance)
          )
        }
        """
    }

    return """
      \(raw: accessPrefix)static var __serenaKnob_\(raw: propertyName): KnobDescriptor {
        KnobDescriptor(
          id: \(arguments.idExpr),
          propertyName: \(literal: propertyName),
          typeName: \(literal: resolvedType.typeName),
          kind: .\(raw: resolvedType.kindCase),
          min: \(minClause),
          max: \(maxClause),
          label: \(labelClause),
          provenance: \(provenance)
        )
      }
      """
  }

  private static func buildSchemaSnippet(
    id: String,
    resolvedType: KnobResolvedType,
    min: Double?,
    max: Double?,
    label: String?
  ) -> String {
    var out = "{\"type\":\(MacroSyntaxSupport.escapeJSONString(resolvedType.jsonSchemaType))"
    let title = label ?? id
    out += ",\"title\":\(MacroSyntaxSupport.escapeJSONString(title))"
    if resolvedType.isNumeric {
      if let minVal = min, minVal.isFinite {
        out += ",\"minimum\":\(MacroSyntaxSupport.formatJSONNumber(minVal))"
      }
      if let maxVal = max, maxVal.isFinite {
        out += ",\"maximum\":\(MacroSyntaxSupport.formatJSONNumber(maxVal))"
      }
    }
    out += "}"
    return out
  }

  private static func accessPrefix(for modifiers: DeclModifierListSyntax) -> String {
    for modifier in modifiers where modifier.detail == nil {
      switch modifier.name.text {
      case "public", "open":
        return "public "
      case "package":
        return "package "
      case "fileprivate":
        return "fileprivate "
      case "private":
        return "private "
      default:
        continue
      }
    }
    return ""
  }
}

private struct KnobResolvedType {
  let typeName: String
  let kindCase: String
  let jsonSchemaType: String
  let isNumeric: Bool
}

private enum KnobTypeResolver {
  static func resolve(from binding: PatternBindingSyntax) throws -> KnobResolvedType {
    if let typeAnnotation = binding.typeAnnotation {
      let typeName = typeAnnotation.type.trimmedDescription
      guard let resolved = classifyExplicitType(typeName) else {
        throw MacroSyntaxSupport.diagnosticError(
          at: typeAnnotation.type,
          id: "knobUnsupportedType",
          message:
            "@SerenaKnob does not support type '\(typeName)'; "
            + "supported types are Float, Double, Int, Bool, and String"
        )
      }
      return resolved
    }
    if let initializer = binding.initializer,
      let inferred = inferType(from: initializer.value)
    {
      return inferred
    }
    throw MacroSyntaxSupport.diagnosticError(
      at: binding,
      id: "knobMissingTypeOrLiteral",
      message:
        "@SerenaKnob property must declare an explicit type annotation or a literal default value"
    )
  }

  private static func classifyExplicitType(_ rawTypeName: String) -> KnobResolvedType? {
    let normalized =
      rawTypeName.hasPrefix("Swift.") ? String(rawTypeName.dropFirst(6)) : rawTypeName
    switch normalized {
    case "Float", "Float32":
      return KnobResolvedType(
        typeName: normalized, kindCase: "float", jsonSchemaType: "number", isNumeric: true
      )
    case "Double", "Float64":
      return KnobResolvedType(
        typeName: normalized, kindCase: "double", jsonSchemaType: "number", isNumeric: true
      )
    case "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64":
      return KnobResolvedType(
        typeName: normalized, kindCase: "int", jsonSchemaType: "integer", isNumeric: true
      )
    case "Bool":
      return KnobResolvedType(
        typeName: "Bool", kindCase: "bool", jsonSchemaType: "boolean", isNumeric: false
      )
    case "String":
      return KnobResolvedType(
        typeName: "String", kindCase: "string", jsonSchemaType: "string", isNumeric: false
      )
    default:
      return nil
    }
  }

  private static func inferType(from expr: ExprSyntax) -> KnobResolvedType? {
    if expr.is(FloatLiteralExprSyntax.self) {
      return KnobResolvedType(
        typeName: "Double", kindCase: "double", jsonSchemaType: "number", isNumeric: true
      )
    }
    if expr.is(IntegerLiteralExprSyntax.self) {
      return KnobResolvedType(
        typeName: "Int", kindCase: "int", jsonSchemaType: "integer", isNumeric: true
      )
    }
    if let prefix = expr.as(PrefixOperatorExprSyntax.self),
      prefix.operator.text == "-" || prefix.operator.text == "+"
    {
      if prefix.expression.is(FloatLiteralExprSyntax.self) {
        return KnobResolvedType(
          typeName: "Double", kindCase: "double", jsonSchemaType: "number", isNumeric: true
        )
      }
      if prefix.expression.is(IntegerLiteralExprSyntax.self) {
        return KnobResolvedType(
          typeName: "Int", kindCase: "int", jsonSchemaType: "integer", isNumeric: true
        )
      }
    }
    if expr.is(BooleanLiteralExprSyntax.self) {
      return KnobResolvedType(
        typeName: "Bool", kindCase: "bool", jsonSchemaType: "boolean", isNumeric: false
      )
    }
    if expr.is(StringLiteralExprSyntax.self) {
      return KnobResolvedType(
        typeName: "String", kindCase: "string", jsonSchemaType: "string", isNumeric: false
      )
    }
    return nil
  }
}
