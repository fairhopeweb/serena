private import SerenaCore

/// Strict pure-Swift XML 1.0 Property List parser guarding against malformed tags, DTD internal
/// subsets, XXE entities, illegal XML 1.0 scalars, and unclosed comments/CDATA.
internal struct XMLPlistParser {
  private static let maxDepth: Int = 64

  private let bytes: [UInt8]
  private var index: Int = 0
  private let field: String

  internal static func parseRootDictionary(
    _ xml: String,
    field: String
  ) throws(PackageError) -> [String: PlistValue] {
    var rawBytes = Array(xml.utf8)
    if rawBytes.count >= 3 && rawBytes[0] == 0xEF && rawBytes[1] == 0xBB && rawBytes[2] == 0xBF {
      rawBytes.removeFirst(3)
    }
    let stripped = String(decoding: rawBytes, as: UTF8.self)
    try Self.validateRawXML(stripped, field: field)
    var parser = XMLPlistParser(bytes: rawBytes, field: field)
    return try parser.parseDocumentDictionary()
  }

  private static func validateRawXML(_ xml: String, field: String) throws(PackageError) {
    guard !xml.trimmingASCIIWhitespace().isEmpty else {
      throw .manifestParseFailed(reason: "\(field) plist is empty")
    }
    for scalar in xml.unicodeScalars {
      guard Self.isLegalXML10Scalar(scalar.value) else {
        throw .manifestParseFailed(
          reason: "\(field) plist contains illegal XML 1.0 control characters or NUL bytes"
        )
      }
    }
    if xml.uppercased().contains("<!ENTITY") {
      throw .manifestParseFailed(
        reason: "\(field) plist must not declare XML entities (<!ENTITY>)"
      )
    }
  }

  private static func isLegalXML10Scalar(_ code: UInt32) -> Bool {
    code == 0x09 || code == 0x0A || code == 0x0D
      || (code >= 0x20 && code <= 0x7E)
      || (code >= 0x80 && code <= 0xD7FF)
      || (code >= 0xE000 && code <= 0xFFFD)
      || (code >= 0x10000 && code <= 0x10FFFF)
  }

  private mutating func parseDocumentDictionary() throws(PackageError) -> [String: PlistValue] {
    try skipProlog()
    let openTag = try readStartTag()
    guard openTag.name == "plist" && !openTag.selfClosing else {
      throw .manifestParseFailed(reason: "\(field) plist must have a <plist> root element")
    }
    try skipWhitespaceAndComments()
    let rootValue = try parseValue(depth: 0)
    guard case .dict(let dict) = rootValue else {
      throw .manifestParseFailed(reason: "\(field) plist root element must be <dict>")
    }
    try skipWhitespaceAndComments()
    try expectEndTag("plist")
    try skipWhitespaceAndComments()
    guard index == bytes.count else {
      throw .manifestParseFailed(reason: "\(field) plist has unexpected trailing content")
    }
    return dict
  }

  private mutating func parseValue(depth: Int) throws(PackageError) -> PlistValue {
    guard depth < Self.maxDepth else {
      throw .manifestParseFailed(reason: "\(field) plist exceeds maximum nesting depth")
    }
    try skipWhitespaceAndComments()
    let tag = try readStartTag()
    switch tag.name {
    case "true":
      guard tag.selfClosing else {
        throw .manifestParseFailed(reason: "\(field) plist <true> must be self-closing")
      }
      return .bool(true)
    case "false":
      guard tag.selfClosing else {
        throw .manifestParseFailed(reason: "\(field) plist <false> must be self-closing")
      }
      return .bool(false)
    case "string", "integer", "real", "date", "data":
      let text = tag.selfClosing ? "" : try readTextUntilEndTag(tag.name)
      return Self.makeScalarValue(tagName: tag.name, text: text)
    case "array":
      return try parseArray(selfClosing: tag.selfClosing, depth: depth + 1)
    case "dict":
      return try parseDict(selfClosing: tag.selfClosing, depth: depth + 1)
    default:
      throw .manifestParseFailed(reason: "\(field) plist contains unsupported tag <\(tag.name)>")
    }
  }

  private static func makeScalarValue(tagName: String, text: String) -> PlistValue {
    switch tagName {
    case "integer": return .integer(text)
    case "real": return .real(text)
    case "date": return .date(text)
    case "data": return .data(text)
    default: return .string(text)
    }
  }

  private mutating func parseArray(
    selfClosing: Bool,
    depth: Int
  ) throws(PackageError) -> PlistValue {
    if selfClosing {
      return .array([])
    }
    var items: [PlistValue] = []
    while true {
      try skipWhitespaceAndComments()
      if peekEndTag("array") {
        try expectEndTag("array")
        return .array(items)
      }
      items.append(try parseValue(depth: depth))
    }
  }

  private mutating func parseDict(
    selfClosing: Bool,
    depth: Int
  ) throws(PackageError) -> PlistValue {
    if selfClosing {
      return .dict([:])
    }
    var dict: [String: PlistValue] = [:]
    while true {
      try skipWhitespaceAndComments()
      if peekEndTag("dict") {
        try expectEndTag("dict")
        return .dict(dict)
      }
      let keyTag = try readStartTag()
      guard keyTag.name == "key" && !keyTag.selfClosing else {
        throw .manifestParseFailed(reason: "\(field) plist <dict> entry must begin with <key>")
      }
      let key = try readTextUntilEndTag("key")
      let value = try parseValue(depth: depth)
      dict[key] = value
    }
  }

  private mutating func skipProlog() throws(PackageError) {
    while true {
      try skipWhitespaceAndComments()
      if startsWith("<?") {
        guard let end = findSequence("?>", from: index + 2) else {
          throw .manifestParseFailed(reason: "\(field) plist has unclosed XML declaration")
        }
        index = end + 2
        continue
      }
      if startsWith("<!DOCTYPE") {
        guard let end = findByte(0x3E, from: index + 9) else {
          throw .manifestParseFailed(reason: "\(field) plist has unclosed DOCTYPE declaration")
        }
        if bytes[(index + 9)..<end].contains(0x5B) {
          throw .manifestParseFailed(
            reason: "\(field) plist must not contain internal DTD subsets ([...])"
          )
        }
        index = end + 1
        continue
      }
      break
    }
  }

  private mutating func skipWhitespaceAndComments() throws(PackageError) {
    while index < bytes.count {
      let b = bytes[index]
      if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
        index += 1
        continue
      }
      if startsWith("<!--") {
        guard let end = findSequence("-->", from: index + 4) else {
          throw .manifestParseFailed(reason: "\(field) plist has unclosed XML comment")
        }
        index = end + 3
        continue
      }
      break
    }
  }
}

extension XMLPlistParser {
  private mutating func readStartTag() throws(PackageError) -> (name: String, selfClosing: Bool) {
    guard index < bytes.count && bytes[index] == 0x3C else {
      throw .manifestParseFailed(reason: "\(field) plist expected '<' start tag")
    }
    guard index + 1 < bytes.count && bytes[index + 1] != 0x2F else {
      throw .manifestParseFailed(reason: "\(field) plist encountered unexpected closing tag")
    }
    guard let close = findByte(0x3E, from: index + 1) else {
      throw .manifestParseFailed(reason: "\(field) plist has unclosed start tag")
    }
    guard !bytes[(index + 1)..<close].contains(0x3C) else {
      throw .manifestParseFailed(reason: "\(field) plist contains stray '<' inside start tag")
    }
    var innerEnd = close
    var selfClosing = false
    if innerEnd > index + 1 && bytes[innerEnd - 1] == 0x2F {
      selfClosing = true
      innerEnd -= 1
    }
    let inner = String(decoding: bytes[(index + 1)..<innerEnd], as: UTF8.self)
      .trimmingASCIIWhitespace()
    let name = String(inner.prefix { $0 != " " && $0 != "\t" && $0 != "\n" && $0 != "\r" })
    guard !name.isEmpty else {
      throw .manifestParseFailed(reason: "\(field) plist has empty tag name")
    }
    index = close + 1
    return (name, selfClosing)
  }

  private func peekEndTag(_ expected: String) -> Bool {
    startsWith("</\(expected)")
  }

  private mutating func expectEndTag(_ expected: String) throws(PackageError) {
    guard index + 2 < bytes.count && bytes[index] == 0x3C && bytes[index + 1] == 0x2F else {
      throw .manifestParseFailed(reason: "\(field) plist expected closing tag </\(expected)>")
    }
    guard let close = findByte(0x3E, from: index + 2) else {
      throw .manifestParseFailed(reason: "\(field) plist has unclosed end tag </\(expected)>")
    }
    let name = String(decoding: bytes[(index + 2)..<close], as: UTF8.self)
      .trimmingASCIIWhitespace()
    guard name == expected else {
      throw .manifestParseFailed(
        reason: "\(field) plist mismatched closing tag </\(name)>; expected </\(expected)>"
      )
    }
    index = close + 1
  }

  private mutating func readTextUntilEndTag(_ tagName: String) throws(PackageError) -> String {
    var result = ""
    while index < bytes.count {
      if startsWith("</") {
        try expectEndTag(tagName)
        return result
      }
      if startsWith("<![CDATA[") {
        guard let end = findSequence("]]>", from: index + 9) else {
          throw .manifestParseFailed(reason: "\(field) plist has unclosed CDATA section")
        }
        let cdata = String(decoding: bytes[(index + 9)..<end], as: UTF8.self)
        for scalar in cdata.unicodeScalars {
          guard Self.isLegalXML10Scalar(scalar.value) else {
            throw .manifestParseFailed(
              reason: "\(field) plist CDATA contains illegal XML 1.0 characters"
            )
          }
        }
        result += cdata
        index = end + 3
        continue
      }
      if startsWith("<!--") {
        guard let end = findSequence("-->", from: index + 4) else {
          throw .manifestParseFailed(reason: "\(field) plist has unclosed XML comment")
        }
        index = end + 3
        continue
      }
      if bytes[index] == 0x3C {
        throw .manifestParseFailed(
          reason: "\(field) plist unexpected '<' inside <\(tagName)> text"
        )
      }
      let nextLT = findByte(0x3C, from: index) ?? bytes.count
      let raw = String(decoding: bytes[index..<nextLT], as: UTF8.self)
      result += try Self.unescapeXMLText(raw, field: field)
      index = nextLT
    }
    throw .manifestParseFailed(reason: "\(field) plist missing closing tag </\(tagName)>")
  }

  private static func unescapeXMLText(_ raw: String, field: String) throws(PackageError) -> String {
    guard raw.contains("&") else { return raw }
    var out = ""
    var pos = raw.startIndex
    while pos < raw.endIndex {
      let ch = raw[pos]
      guard ch == "&" else {
        out.append(ch)
        pos = raw.index(after: pos)
        continue
      }
      guard let semi = raw[pos...].firstIndex(of: ";") else {
        throw .manifestParseFailed(reason: "\(field) plist has unterminated XML entity")
      }
      let entity = String(raw[raw.index(after: pos)..<semi])
      out.append(try Self.decodeXMLEntity(entity, field: field))
      pos = raw.index(after: semi)
    }
    return out
  }

  private static func decodeXMLEntity(
    _ entity: String,
    field: String
  ) throws(PackageError) -> Character {
    switch entity {
    case "amp": return "&"
    case "lt": return "<"
    case "gt": return ">"
    case "quot": return "\""
    case "apos": return "'"
    default:
      let code: UInt32?
      if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
        code = UInt32(entity.dropFirst(2), radix: 16)
      } else if entity.hasPrefix("#") {
        code = UInt32(entity.dropFirst(1), radix: 10)
      } else {
        code = nil
      }
      if let code, Self.isLegalXML10Scalar(code), let scalar = UnicodeScalar(code) {
        return Character(scalar)
      }
      throw .manifestParseFailed(
        reason: "\(field) plist contains illegal or unknown XML entity '&\(entity);'"
      )
    }
  }

  private func startsWith(_ literal: String) -> Bool {
    let pattern = Array(literal.utf8)
    guard index + pattern.count <= bytes.count else { return false }
    for offset in 0..<pattern.count where bytes[index + offset] != pattern[offset] {
      return false
    }
    return true
  }

  private func findByte(_ target: UInt8, from start: Int) -> Int? {
    var cursor = start
    while cursor < bytes.count {
      if bytes[cursor] == target { return cursor }
      cursor += 1
    }
    return nil
  }

  private func findSequence(_ literal: String, from start: Int) -> Int? {
    let pattern = Array(literal.utf8)
    guard !pattern.isEmpty && start + pattern.count <= bytes.count else { return nil }
    var cursor = start
    let limit = bytes.count - pattern.count
    while cursor <= limit {
      var matched = true
      for offset in 0..<pattern.count where bytes[cursor + offset] != pattern[offset] {
        matched = false
        break
      }
      if matched { return cursor }
      cursor += 1
    }
    return nil
  }
}
