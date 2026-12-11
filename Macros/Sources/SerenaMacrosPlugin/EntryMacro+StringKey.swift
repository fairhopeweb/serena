internal import SwiftDiagnostics
internal import SwiftSyntax

extension EntryMacro {
  internal static let maxStorageKeyUTF8Bytes = 256

  /// Emits a standard double-quoted string literal encoded strictly at the `Unicode.Scalar` level
  /// so quotes or backslashes followed by combining marks can never escape delimiter quoting.
  internal static func makeEscapedStringLiteral(_ value: String) -> StringLiteralExprSyntax {
    var escaped = String.UnicodeScalarView()
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 0x5C:
        escaped.append(contentsOf: "\\\\".unicodeScalars)
      case 0x22:
        escaped.append(contentsOf: "\\\"".unicodeScalars)
      case 0x00:
        escaped.append(contentsOf: "\\0".unicodeScalars)
      case 0x09:
        escaped.append(contentsOf: "\\t".unicodeScalars)
      case 0x0A:
        escaped.append(contentsOf: "\\n".unicodeScalars)
      case 0x0D:
        escaped.append(contentsOf: "\\r".unicodeScalars)
      case 0x01..<0x20, 0x7F, 0x0085, 0x2028, 0x2029:
        escaped.append(contentsOf: formatUnicodeEscape(scalar.value).unicodeScalars)
      default:
        escaped.append(scalar)
      }
    }
    let segment = StringSegmentSyntax(content: .stringSegment(String(escaped)))
    return StringLiteralExprSyntax(
      openingQuote: .stringQuoteToken(),
      segments: StringLiteralSegmentListSyntax([.stringSegment(segment)]),
      closingQuote: .stringQuoteToken()
    )
  }

  private static func formatUnicodeEscape(_ codePoint: UInt32) -> String {
    let rawHex = String(codePoint, radix: 16, uppercase: true)
    let padCount = max(0, 4 - rawHex.count)
    let padded = String(repeating: "0", count: padCount) + rawHex
    return "\\u{\(padded)}"
  }

  internal static func resolveStorageKey(
    for target: EntryTarget,
    attribute: AttributeSyntax,
    defaultName: String
  ) throws(EntryFailure) -> String? {
    guard let arguments = attribute.arguments else {
      return try resolveDefaultKey(for: target, attribute: attribute, defaultName: defaultName)
    }

    guard case .argumentList(let argList) = arguments else {
      throw makeFailure(
        at: attribute,
        id: "invalid-arguments",
        message: "@Entry received unsupported argument syntax"
      )
    }

    if argList.isEmpty {
      return try resolveDefaultKey(for: target, attribute: attribute, defaultName: defaultName)
    }

    if target == .environmentValues {
      throw makeFailure(
        at: argList,
        id: "unexpected-environment-key",
        message: "@Entry does not accept a custom storage key on EnvironmentValues"
      )
    }

    guard argList.count == 1, let argument = argList.first else {
      throw makeFailure(
        at: argList,
        id: "too-many-arguments",
        message: "@Entry accepts at most one unlabeled string literal key on AppStorageValues"
      )
    }

    if argument.label != nil {
      throw makeFailure(
        at: argument,
        id: "labeled-storage-key",
        message: "@Entry storage key argument must be unlabeled"
      )
    }

    guard let literal = argument.expression.as(StringLiteralExprSyntax.self) else {
      throw makeFailure(
        at: argument.expression,
        id: "non-literal-storage-key",
        message: "@Entry storage key must be a static string literal without interpolation"
      )
    }

    let decoded = try decodeStaticStringLiteral(literal, at: argument.expression)
    return try validateStorageKeyString(decoded, at: argument.expression)
  }

  private static func resolveDefaultKey(
    for target: EntryTarget,
    attribute: AttributeSyntax,
    defaultName: String
  ) throws(EntryFailure) -> String? {
    switch target {
    case .environmentValues:
      return nil
    case .appStorageValues:
      return try validateStorageKeyString(defaultName, at: attribute)
    }
  }

  private static func validateStorageKeyString(
    _ key: String,
    at node: some SyntaxProtocol
  ) throws(EntryFailure) -> String {
    if key.isEmpty {
      throw makeFailure(
        at: node,
        id: "empty-storage-key",
        message: "@Entry storage key must not be empty"
      )
    }
    if key.utf8.count > maxStorageKeyUTF8Bytes {
      throw makeFailure(
        at: node,
        id: "storage-key-too-long",
        message:
          "@Entry storage key exceeds maximum length of \(maxStorageKeyUTF8Bytes) UTF-8 bytes"
      )
    }
    if key.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
      throw makeFailure(
        at: node,
        id: "invalid-storage-key-characters",
        message: "@Entry storage key must not contain NUL or ASCII control characters"
      )
    }
    return key
  }

  private static func decodeStaticStringLiteral(
    _ literal: StringLiteralExprSyntax,
    at node: some SyntaxProtocol
  ) throws(EntryFailure) -> String {
    guard literal.openingQuote.tokenKind == .stringQuote else {
      throw makeFailure(
        at: node,
        id: "multiline-storage-key",
        message: "@Entry storage key must be a single-line static string literal"
      )
    }

    let poundCount = literal.openingPounds?.text.count ?? 0
    var result = String.UnicodeScalarView()

    for segment in literal.segments {
      switch segment {
      case .expressionSegment:
        throw makeFailure(
          at: segment,
          id: "interpolated-storage-key",
          message: "@Entry storage key must not contain string interpolation"
        )
      case .stringSegment(let stringSegment):
        try decodeStringSegment(
          stringSegment.content.text,
          poundCount: poundCount,
          into: &result,
          at: stringSegment
        )
      }
    }

    return String(result)
  }

  private static func decodeStringSegment(
    _ text: String,
    poundCount: Int,
    into result: inout String.UnicodeScalarView,
    at node: some SyntaxProtocol
  ) throws(EntryFailure) {
    let scalars = text.unicodeScalars
    var index = scalars.startIndex

    while index < scalars.endIndex {
      let scalar = scalars[index]
      index = scalars.index(after: index)

      guard scalar == "\\" else {
        result.append(scalar)
        continue
      }

      if poundCount > 0 {
        guard let afterPounds = consumePounds(count: poundCount, in: scalars, from: index) else {
          result.append("\\")
          continue
        }
        index = afterPounds
      }

      let decoded = try decodeEscapeSequence(in: scalars, index: &index, at: node)
      result.append(decoded)
    }
  }

  private static func decodeEscapeSequence(
    in scalars: String.UnicodeScalarView,
    index: inout String.UnicodeScalarView.Index,
    at node: some SyntaxProtocol
  ) throws(EntryFailure) -> Unicode.Scalar {
    guard index < scalars.endIndex else {
      throw makeFailure(
        at: node,
        id: "invalid-escape-sequence",
        message: "@Entry storage key contains an invalid escape sequence"
      )
    }

    let escapeScalar = scalars[index]
    index = scalars.index(after: index)

    switch escapeScalar {
    case "0": return "\0"
    case "\\": return "\\"
    case "t": return "\t"
    case "n": return "\n"
    case "r": return "\r"
    case "\"": return "\""
    case "'": return "'"
    case "u":
      return try decodeUnicodeEscape(in: scalars, index: &index, at: node)
    default:
      throw makeFailure(
        at: node,
        id: "invalid-escape-sequence",
        message: "@Entry storage key contains an invalid escape sequence"
      )
    }
  }

  private static func consumePounds(
    count: Int,
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index
  ) -> String.UnicodeScalarView.Index? {
    var cursor = start
    for _ in 0..<count {
      guard cursor < scalars.endIndex, scalars[cursor] == "#" else {
        return nil
      }
      cursor = scalars.index(after: cursor)
    }
    return cursor
  }

  private static func decodeUnicodeEscape(
    in scalars: String.UnicodeScalarView,
    index: inout String.UnicodeScalarView.Index,
    at node: some SyntaxProtocol
  ) throws(EntryFailure) -> Unicode.Scalar {
    guard index < scalars.endIndex, scalars[index] == "{" else {
      throw makeFailure(
        at: node,
        id: "invalid-escape-sequence",
        message: "@Entry storage key contains an invalid Unicode escape sequence"
      )
    }
    index = scalars.index(after: index)

    var hexDigits = ""
    while index < scalars.endIndex, scalars[index] != "}" {
      let digit = scalars[index]
      guard isHexDigit(digit), hexDigits.count < 8 else {
        throw makeFailure(
          at: node,
          id: "invalid-escape-sequence",
          message: "@Entry storage key contains an invalid Unicode escape sequence"
        )
      }
      hexDigits.unicodeScalars.append(digit)
      index = scalars.index(after: index)
    }

    guard index < scalars.endIndex, scalars[index] == "}", !hexDigits.isEmpty,
      let codePoint = UInt32(hexDigits, radix: 16),
      let decodedScalar = Unicode.Scalar(codePoint)
    else {
      throw makeFailure(
        at: node,
        id: "invalid-escape-sequence",
        message: "@Entry storage key contains an invalid Unicode escape sequence"
      )
    }
    index = scalars.index(after: index)
    return decodedScalar
  }

  private static func isHexDigit(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
      || (scalar >= "A" && scalar <= "F")
  }
}
