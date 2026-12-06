import SwiftCompilerPlugin
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

@main
struct SerenaMacrosPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [
    SerenaKnobMacro.self,
    SerenaSceneMacro.self,
    ShaderABIMacro.self,
  ]
}

/// Compiler diagnostic payload emitted by `SerenaMacrosPlugin` macros.
struct MacroDiagnostic: DiagnosticMessage, Sendable {
  let message: String
  let diagnosticID: MessageID
  let severity: DiagnosticSeverity

  init(
    id: String,
    message: String,
    severity: DiagnosticSeverity = .error
  ) {
    self.message = message
    self.diagnosticID = MessageID(domain: "SerenaMacrosPlugin", id: id)
    self.severity = severity
  }
}

/// Shared pure-syntax argument extraction, provenance, and RFC 8259 helpers for plugin macros.
enum MacroSyntaxSupport {
  static func diagnosticError(
    at node: some SyntaxProtocol,
    id: String,
    message: String
  ) -> DiagnosticsError {
    DiagnosticsError(
      diagnostics: [
        Diagnostic(node: node, message: MacroDiagnostic(id: id, message: message))
      ]
    )
  }

  static func argument(
    named label: String,
    in arguments: LabeledExprListSyntax
  ) -> LabeledExprSyntax? {
    arguments.first { $0.label?.text == label }
  }

  static func attributeArguments(from node: AttributeSyntax) -> LabeledExprListSyntax? {
    guard case .argumentList(let list) = node.arguments else { return nil }
    return list
  }

  static func unwrapParentheses(_ expr: ExprSyntax) -> ExprSyntax {
    var current = expr
    while let tuple = current.as(TupleExprSyntax.self),
      tuple.elements.count == 1,
      let element = tuple.elements.first,
      element.label == nil
    {
      current = element.expression
    }
    return current
  }

  static func isNilLiteral(_ expr: ExprSyntax) -> Bool {
    unwrapParentheses(expr).is(NilLiteralExprSyntax.self)
  }

  static func intLiteralValue(of expr: ExprSyntax) -> Int? {
    let current = unwrapParentheses(expr)
    if let intLiteral = current.as(IntegerLiteralExprSyntax.self) {
      return intLiteral.representedLiteralValue
    }
    if let prefix = current.as(PrefixOperatorExprSyntax.self) {
      let op = prefix.operator.text
      guard let inner = intLiteralValue(of: prefix.expression) else { return nil }
      if op == "-" {
        return inner == Int.min ? nil : -inner
      }
      if op == "+" {
        return inner
      }
    }
    return nil
  }

  static func doubleLiteralValue(of expr: ExprSyntax) -> Double? {
    let current = unwrapParentheses(expr)
    if let floatLiteral = current.as(FloatLiteralExprSyntax.self) {
      return floatLiteral.representedLiteralValue
    }
    if let intLiteral = current.as(IntegerLiteralExprSyntax.self) {
      return intLiteral.representedLiteralValue.map(Double.init)
    }
    if let prefix = current.as(PrefixOperatorExprSyntax.self) {
      let op = prefix.operator.text
      guard let inner = doubleLiteralValue(of: prefix.expression) else { return nil }
      if op == "-" { return -inner }
      if op == "+" { return inner }
    }
    return nil
  }

  static func isNonFiniteNumericExpr(_ expr: ExprSyntax) -> Bool {
    var current = unwrapParentheses(expr)
    if let prefix = current.as(PrefixOperatorExprSyntax.self),
      prefix.operator.text == "-" || prefix.operator.text == "+"
    {
      current = unwrapParentheses(prefix.expression)
    }
    if let value = doubleLiteralValue(of: current), !value.isFinite {
      return true
    }
    guard let member = current.as(MemberAccessExprSyntax.self),
      member.declName.argumentNames == nil
    else {
      return false
    }
    let name = member.declName.baseName.text
    guard name == "nan" || name == "signalingNaN" || name == "infinity" else {
      return false
    }
    guard let base = member.base else {
      return true
    }
    let baseName = base.trimmedDescription
    let normalized = baseName.hasPrefix("Swift.") ? String(baseName.dropFirst(6)) : baseName
    return normalized == "Double"
      || normalized == "Float"
      || normalized == "Float32"
      || normalized == "Float64"
  }

  static func stringLiteralValue(of expr: ExprSyntax) -> String? {
    guard let literal = expr.as(StringLiteralExprSyntax.self),
      literal.openingQuote.tokenKind == .stringQuote
    else {
      return nil
    }
    let poundCount = literal.openingPounds?.text.count ?? 0
    var result = ""
    for segment in literal.segments {
      switch segment {
      case .expressionSegment:
        return nil
      case .stringSegment(let textSegment):
        guard let decoded = unescapeSwiftString(textSegment.content.text, poundCount: poundCount)
        else {
          return nil
        }
        result += decoded
      }
    }
    return result
  }

  static func provenanceExpr(
    for node: some SyntaxProtocol,
    in context: some MacroExpansionContext
  ) -> ExprSyntax {
    if let loc = context.location(
      of: node,
      at: .afterLeadingTrivia,
      filePathMode: .fileID
    ) {
      return ".serenaMacro(fileID: \(loc.file), line: \(loc.line), column: \(loc.column))"
    }
    return ".serenaMacro(fileID: #fileID, line: #line, column: #column)"
  }

  static func escapeJSONString(_ text: String) -> String {
    let hex: [Character] = [
      "0", "1", "2", "3", "4", "5", "6", "7",
      "8", "9", "a", "b", "c", "d", "e", "f",
    ]
    var escaped = "\""
    escaped.reserveCapacity(text.utf8.count + 2)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22:
        escaped += "\\\""
      case 0x5C:
        escaped += "\\\\"
      case 0x08:
        escaped += "\\b"
      case 0x0C:
        escaped += "\\f"
      case 0x0A:
        escaped += "\\n"
      case 0x0D:
        escaped += "\\r"
      case 0x09:
        escaped += "\\t"
      case 0x00..<0x20:
        let hi = Int((scalar.value >> 4) & 0xF)
        let lo = Int(scalar.value & 0xF)
        escaped += "\\u00\(hex[hi])\(hex[lo])"
      case 0x2028:
        escaped += "\\u2028"
      case 0x2029:
        escaped += "\\u2029"
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
    escaped += "\""
    return escaped
  }

  static func formatJSONNumber(_ value: Double) -> String {
    guard value.isFinite else { return "null" }
    if value == 0 { return "0" }
    let exactIntLimit = 9_007_199_254_740_992.0
    if value.rounded(.towardZero) == value && abs(value) < exactIntLimit {
      return "\(Int64(value))"
    }
    return "\(value)"
  }

  private static func unescapeSwiftString(_ raw: String, poundCount: Int) -> String? {
    let scalars = raw.unicodeScalars
    var out = ""
    out.reserveCapacity(raw.utf8.count)
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let scalar = scalars[index]
      if scalar != "\\" {
        out.unicodeScalars.append(scalar)
        index = scalars.index(after: index)
        continue
      }
      let afterSlash = scalars.index(after: index)
      var probe = afterSlash
      var matchedPounds = 0
      while matchedPounds < poundCount && probe < scalars.endIndex && scalars[probe] == "#" {
        matchedPounds += 1
        probe = scalars.index(after: probe)
      }
      if matchedPounds < poundCount || probe >= scalars.endIndex {
        out.unicodeScalars.append(scalar)
        index = afterSlash
        continue
      }
      guard let (decoded, nextIdx) = decodeEscape(in: scalars, at: probe) else { return nil }
      out.unicodeScalars.append(decoded)
      index = nextIdx
    }
    return out
  }

  private static func decodeEscape(
    in scalars: String.UnicodeScalarView,
    at escapeIndex: String.UnicodeScalarView.Index
  ) -> (UnicodeScalar, String.UnicodeScalarView.Index)? {
    let next = scalars.index(after: escapeIndex)
    switch scalars[escapeIndex] {
    case "n":
      return ("\n", next)
    case "r":
      return ("\r", next)
    case "t":
      return ("\t", next)
    case "\"":
      return ("\"", next)
    case "'":
      return ("'", next)
    case "\\":
      return ("\\", next)
    case "0":
      return ("\0", next)
    case "u":
      guard next < scalars.endIndex, scalars[next] == "{" else { return nil }
      let hexStart = scalars.index(after: next)
      guard let closeBrace = scalars[hexStart...].firstIndex(of: "}") else { return nil }
      let hexText = String(scalars[hexStart..<closeBrace])
      guard !hexText.isEmpty, hexText.count <= 8,
        let codePoint = UInt32(hexText, radix: 16),
        let scalar = UnicodeScalar(codePoint)
      else {
        return nil
      }
      return (scalar, scalars.index(after: closeBrace))
    default:
      return nil
    }
  }
}
