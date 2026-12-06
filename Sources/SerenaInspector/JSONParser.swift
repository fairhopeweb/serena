/// Strict recursive-descent RFC 8259 JSON parser with bounded recursion depth and surrogate-pair
/// Unicode decoding.
internal struct JSONParser {
  private let bytes: [UInt8]
  private let maxDepth: Int
  private var index: Int = 0

  internal init(bytes: [UInt8], maxDepth: Int) {
    self.bytes = bytes
    self.maxDepth = maxDepth
  }

  internal mutating func parseDocument() throws(JSONError) -> JSONValue {
    skipWhitespace()
    guard index < bytes.count else {
      throw .emptyInput
    }
    let value = try parseValue(depth: 0)
    skipWhitespace()
    guard index == bytes.count else {
      throw .trailingData(offset: index)
    }
    return value
  }

  private mutating func parseValue(depth: Int) throws(JSONError) -> JSONValue {
    skipWhitespace()
    guard index < bytes.count else {
      throw .unexpectedEOF
    }
    let byte = bytes[index]
    switch byte {
    case 0x7B:
      return try parseObject(depth: depth + 1)
    case 0x5B:
      return try parseArray(depth: depth + 1)
    case 0x22:
      return .string(try parseString())
    case 0x74:
      try expectLiteral([0x74, 0x72, 0x75, 0x65])
      return .bool(true)
    case 0x66:
      try expectLiteral([0x66, 0x61, 0x6C, 0x73, 0x65])
      return .bool(false)
    case 0x6E:
      try expectLiteral([0x6E, 0x75, 0x6C, 0x6C])
      return .null
    case 0x2D, 0x30...0x39:
      return try parseNumber()
    default:
      throw .unexpectedToken(byte: byte, offset: index)
    }
  }

  private mutating func parseObject(depth: Int) throws(JSONError) -> JSONValue {
    guard depth <= maxDepth else {
      throw .maxDepthExceeded(limit: maxDepth)
    }
    index += 1
    skipWhitespace()
    guard index < bytes.count else {
      throw .unexpectedEOF
    }
    var dict: [String: JSONValue] = [:]
    if bytes[index] == 0x7D {
      index += 1
      return .object(dict)
    }
    while true {
      skipWhitespace()
      guard index < bytes.count else {
        throw .unexpectedEOF
      }
      guard bytes[index] == 0x22 else {
        throw .unexpectedToken(byte: bytes[index], offset: index)
      }
      let key = try parseString()
      skipWhitespace()
      guard index < bytes.count else {
        throw .unexpectedEOF
      }
      guard bytes[index] == 0x3A else {
        throw .unexpectedToken(byte: bytes[index], offset: index)
      }
      index += 1
      dict[key] = try parseValue(depth: depth)
      skipWhitespace()
      guard index < bytes.count else {
        throw .unexpectedEOF
      }
      if bytes[index] == 0x2C {
        index += 1
      } else if bytes[index] == 0x7D {
        index += 1
        return .object(dict)
      } else {
        throw .unexpectedToken(byte: bytes[index], offset: index)
      }
    }
  }

  private mutating func parseArray(depth: Int) throws(JSONError) -> JSONValue {
    guard depth <= maxDepth else {
      throw .maxDepthExceeded(limit: maxDepth)
    }
    index += 1
    skipWhitespace()
    guard index < bytes.count else {
      throw .unexpectedEOF
    }
    var items: [JSONValue] = []
    if bytes[index] == 0x5D {
      index += 1
      return .array(items)
    }
    while true {
      items.append(try parseValue(depth: depth))
      skipWhitespace()
      guard index < bytes.count else {
        throw .unexpectedEOF
      }
      if bytes[index] == 0x2C {
        index += 1
      } else if bytes[index] == 0x5D {
        index += 1
        return .array(items)
      } else {
        throw .unexpectedToken(byte: bytes[index], offset: index)
      }
    }
  }

  private mutating func parseString() throws(JSONError) -> String {
    index += 1
    var scalars = String.UnicodeScalarView()
    var rawStart = index

    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x22 {
        try appendValidUTF8(bytes[rawStart..<index], startOffset: rawStart, into: &scalars)
        index += 1
        return String(scalars)
      }
      if byte == 0x5C {
        try appendValidUTF8(bytes[rawStart..<index], startOffset: rawStart, into: &scalars)
        try parseEscape(into: &scalars)
        rawStart = index
        continue
      }
      if byte < 0x20 {
        throw .unescapedControlCharacter(byte: byte, offset: index)
      }
      index += 1
    }
    throw .unexpectedEOF
  }
}

extension JSONParser {
  private mutating func parseEscape(
    into scalars: inout String.UnicodeScalarView
  ) throws(JSONError) {
    let escapeOffset = index
    index += 1
    guard index < bytes.count else {
      throw .unexpectedEOF
    }
    let escaped = bytes[index]
    index += 1
    switch escaped {
    case 0x22:
      scalars.append(Unicode.Scalar(0x22))
    case 0x5C:
      scalars.append(Unicode.Scalar(0x5C))
    case 0x2F:
      scalars.append(Unicode.Scalar(0x2F))
    case 0x62:
      scalars.append(Unicode.Scalar(0x08))
    case 0x66:
      scalars.append(Unicode.Scalar(0x0C))
    case 0x6E:
      scalars.append(Unicode.Scalar(0x0A))
    case 0x72:
      scalars.append(Unicode.Scalar(0x0D))
    case 0x74:
      scalars.append(Unicode.Scalar(0x09))
    case 0x75:
      try parseUnicodeEscape(startOffset: escapeOffset, into: &scalars)
    default:
      throw .invalidEscape(offset: escapeOffset)
    }
  }

  private mutating func parseUnicodeEscape(
    startOffset: Int,
    into scalars: inout String.UnicodeScalarView
  ) throws(JSONError) {
    let unit = try parseHex4(startOffset: startOffset)
    if unit >= 0xD800 && unit <= 0xDBFF {
      guard index + 6 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
        throw .invalidUnicodeScalar(offset: startOffset)
      }
      index += 2
      let low = try parseHex4(startOffset: startOffset)
      guard low >= 0xDC00 && low <= 0xDFFF else {
        throw .invalidUnicodeScalar(offset: startOffset)
      }
      let combined = 0x1_0000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
      guard let scalar = Unicode.Scalar(combined) else {
        throw .invalidUnicodeScalar(offset: startOffset)
      }
      scalars.append(scalar)
      return
    }
    guard !(unit >= 0xDC00 && unit <= 0xDFFF), let scalar = Unicode.Scalar(UInt32(unit)) else {
      throw .invalidUnicodeScalar(offset: startOffset)
    }
    scalars.append(scalar)
  }

  private mutating func parseHex4(startOffset: Int) throws(JSONError) -> UInt16 {
    guard index + 4 <= bytes.count else {
      throw .unexpectedEOF
    }
    var value: UInt16 = 0
    for _ in 0..<4 {
      let byte = bytes[index]
      let digit: UInt16
      switch byte {
      case 0x30...0x39:
        digit = UInt16(byte - 0x30)
      case 0x41...0x46:
        digit = UInt16(byte - 0x41) + 10
      case 0x61...0x66:
        digit = UInt16(byte - 0x61) + 10
      default:
        throw .invalidEscape(offset: startOffset)
      }
      value = (value << 4) | digit
      index += 1
    }
    return value
  }

  private mutating func parseNumber() throws(JSONError) -> JSONValue {
    let start = index
    if bytes[index] == 0x2D {
      index += 1
      guard index < bytes.count else {
        throw .invalidNumber(offset: start)
      }
    }
    if bytes[index] == 0x30 {
      index += 1
      if index < bytes.count && Self.isDigit(bytes[index]) {
        throw .invalidNumber(offset: start)
      }
    } else if bytes[index] >= 0x31 && bytes[index] <= 0x39 {
      while index < bytes.count && Self.isDigit(bytes[index]) {
        index += 1
      }
    } else {
      throw .invalidNumber(offset: start)
    }

    var isFloating = false
    if index < bytes.count && bytes[index] == 0x2E {
      isFloating = true
      index += 1
      let fracStart = index
      while index < bytes.count && Self.isDigit(bytes[index]) {
        index += 1
      }
      guard index > fracStart else {
        throw .invalidNumber(offset: start)
      }
    }
    if index < bytes.count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
      isFloating = true
      index += 1
      if index < bytes.count && (bytes[index] == 0x2B || bytes[index] == 0x2D) {
        index += 1
      }
      let expStart = index
      while index < bytes.count && Self.isDigit(bytes[index]) {
        index += 1
      }
      guard index > expStart else {
        throw .invalidNumber(offset: start)
      }
    }

    let token = String(decoding: bytes[start..<index], as: UTF8.self)
    if !isFloating, let intVal = Int64(token) {
      return .int(intVal)
    }
    guard let doubleVal = Double(token), doubleVal.isFinite else {
      throw .invalidNumber(offset: start)
    }
    return .double(doubleVal)
  }

  private mutating func expectLiteral(_ literal: [UInt8]) throws(JSONError) {
    let start = index
    guard index + literal.count <= bytes.count else {
      throw .unexpectedEOF
    }
    for (offset, expected) in literal.enumerated() {
      if bytes[start + offset] != expected {
        throw .unexpectedToken(byte: bytes[start + offset], offset: start + offset)
      }
    }
    index += literal.count
  }

  private mutating func skipWhitespace() {
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
        index += 1
      } else {
        break
      }
    }
  }

  private func appendValidUTF8(
    _ slice: ArraySlice<UInt8>,
    startOffset: Int,
    into scalars: inout String.UnicodeScalarView
  ) throws(JSONError) {
    guard !slice.isEmpty else { return }
    var decoder = UTF8()
    var iterator = slice.makeIterator()
    var decodedBytes = 0
    while true {
      switch decoder.decode(&iterator) {
      case .scalarValue(let scalar):
        scalars.append(scalar)
        decodedBytes += UTF8.width(scalar)
      case .emptyInput:
        return
      case .error:
        throw .invalidUTF8(offset: startOffset + decodedBytes)
      }
    }
  }

  private static func isDigit(_ byte: UInt8) -> Bool {
    byte >= 0x30 && byte <= 0x39
  }
}
