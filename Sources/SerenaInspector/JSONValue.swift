/// Errors thrown by Serena's strict RFC 8259 JSON parser and encoder.
public enum JSONError: Error, Sendable, Equatable {
  case emptyInput
  case unexpectedEOF
  case unexpectedToken(byte: UInt8, offset: Int)
  case trailingData(offset: Int)
  case maxDepthExceeded(limit: Int)
  case invalidUTF8(offset: Int)
  case invalidEscape(offset: Int)
  case invalidUnicodeScalar(offset: Int)
  case unescapedControlCharacter(byte: UInt8, offset: Int)
  case invalidNumber(offset: Int)
  case nonFiniteNumber
}

/// Pure-Swift, zero-`Foundation` RFC 8259 JSON value representation.
public enum JSONValue: Sendable, Equatable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// Default recursive nesting limit enforced during parsing.
  public static let defaultMaxDepth: Int = 64

  public var isNull: Bool {
    if case .null = self { return true }
    return false
  }

  public var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  public var intValue: Int64? {
    if case .int(let value) = self { return value }
    return nil
  }

  public var doubleValue: Double? {
    switch self {
    case .double(let value):
      return value
    case .int(let value):
      return Double(value)
    default:
      return nil
    }
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var objectValue: [String: JSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }

  public subscript(_ key: String) -> JSONValue? {
    guard case .object(let dict) = self else { return nil }
    return dict[key]
  }

  public subscript(_ index: Int) -> JSONValue? {
    guard case .array(let items) = self, index >= 0 && index < items.count else { return nil }
    return items[index]
  }

  /// Parses an RFC 8259 JSON document from a Swift `String`.
  public static func parse(
    _ text: String,
    maxDepth: Int = defaultMaxDepth
  ) throws(JSONError) -> JSONValue {
    try Self.parse(Array(text.utf8), maxDepth: maxDepth)
  }

  /// Parses an RFC 8259 JSON document from raw UTF-8 bytes.
  public static func parse(
    _ bytes: [UInt8],
    maxDepth: Int = defaultMaxDepth
  ) throws(JSONError) -> JSONValue {
    var parser = JSONParser(bytes: bytes, maxDepth: max(maxDepth, 1))
    return try parser.parseDocument()
  }

  /// Encodes this value into a deterministic, sorted-key RFC 8259 JSON string.
  public func encode() -> String {
    var output = ""
    output.reserveCapacity(64)
    appendEncoded(into: &output)
    return output
  }

  /// Encodes this value into deterministic, sorted-key UTF-8 RFC 8259 JSON bytes.
  public func encodeUTF8() -> [UInt8] {
    Array(encode().utf8)
  }

  /// Escapes `text` as a double-quoted RFC 8259 JSON string literal.
  public static func escapeString(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count + 2)
    Self.appendEscapedString(text, into: &out)
    return out
  }
}

extension JSONValue {
  private static let hexDigits: [Character] = [
    "0", "1", "2", "3", "4", "5", "6", "7",
    "8", "9", "a", "b", "c", "d", "e", "f",
  ]

  private func appendEncoded(into out: inout String) {
    switch self {
    case .null:
      out += "null"
    case .bool(let flag):
      out += flag ? "true" : "false"
    case .int(let value):
      out += String(value)
    case .double(let value):
      if !value.isFinite {
        out += "null"
      } else if value == 0.0 {
        out += "0"
      } else {
        out += String(value)
      }
    case .string(let text):
      Self.appendEscapedString(text, into: &out)
    case .array(let items):
      out += "["
      for (index, item) in items.enumerated() {
        if index > 0 { out += "," }
        item.appendEncoded(into: &out)
      }
      out += "]"
    case .object(let dict):
      out += "{"
      let sortedKeys = dict.keys.sorted()
      for (index, key) in sortedKeys.enumerated() {
        if index > 0 { out += "," }
        Self.appendEscapedString(key, into: &out)
        out += ":"
        if let value = dict[key] {
          value.appendEncoded(into: &out)
        } else {
          out += "null"
        }
      }
      out += "}"
    }
  }

  private static func appendEscapedString(_ text: String, into out: inout String) {
    out += "\""
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x22:
        out += "\\\""
      case 0x5C:
        out += "\\\\"
      case 0x08:
        out += "\\b"
      case 0x0C:
        out += "\\f"
      case 0x0A:
        out += "\\n"
      case 0x0D:
        out += "\\r"
      case 0x09:
        out += "\\t"
      case 0x00..<0x20:
        let hi = Int((scalar.value >> 4) & 0xF)
        let lo = Int(scalar.value & 0xF)
        out += "\\u00\(Self.hexDigits[hi])\(Self.hexDigits[lo])"
      case 0x2028:
        out += "\\u2028"
      case 0x2029:
        out += "\\u2029"
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
  }
}

/// Errors thrown when decoding strict RFC 4648 Base64 strings.
public enum Base64Error: Error, Sendable, Equatable {
  case invalidLength
  case invalidCharacter(byte: UInt8, offset: Int)
  case invalidPadding(offset: Int)
}

/// Pure-Swift, zero-`Foundation` RFC 4648 Base64 encoder and strict decoder.
public enum Base64Codec {
  private static let alphabet: [UInt8] = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8
  )

  private static let decodeTable: [UInt8] = {
    var table = [UInt8](repeating: 0xFF, count: 256)
    for (index, byte) in alphabet.enumerated() {
      table[Int(byte)] = UInt8(index)
    }
    return table
  }()

  /// Encodes raw bytes into a standard RFC 4648 Base64 string with `=` padding.
  public static func encode(_ bytes: [UInt8]) -> String {
    guard !bytes.isEmpty else { return "" }
    let table = Self.alphabet
    var out: [UInt8] = []
    out.reserveCapacity(((bytes.count + 2) / 3) * 4)

    var index = 0
    while index + 3 <= bytes.count {
      let b0 = UInt32(bytes[index])
      let b1 = UInt32(bytes[index + 1])
      let b2 = UInt32(bytes[index + 2])
      let triple = (b0 << 16) | (b1 << 8) | b2
      out.append(table[Int((triple >> 18) & 0x3F)])
      out.append(table[Int((triple >> 12) & 0x3F)])
      out.append(table[Int((triple >> 6) & 0x3F)])
      out.append(table[Int(triple & 0x3F)])
      index += 3
    }

    let remaining = bytes.count - index
    if remaining == 1 {
      let b0 = UInt32(bytes[index])
      out.append(table[Int((b0 >> 2) & 0x3F)])
      out.append(table[Int((b0 << 4) & 0x3F)])
      out.append(0x3D)
      out.append(0x3D)
    } else if remaining == 2 {
      let b0 = UInt32(bytes[index])
      let b1 = UInt32(bytes[index + 1])
      let pair = (b0 << 8) | b1
      out.append(table[Int((pair >> 10) & 0x3F)])
      out.append(table[Int((pair >> 4) & 0x3F)])
      out.append(table[Int((pair << 2) & 0x3F)])
      out.append(0x3D)
    }
    return String(decoding: out, as: UTF8.self)
  }

  /// Decodes a standard RFC 4648 Base64 string back into raw bytes.
  public static func decode(_ text: String) throws(Base64Error) -> [UInt8] {
    let utf8 = Array(text.utf8)
    guard !utf8.isEmpty else { return [] }
    guard utf8.count % 4 == 0 else {
      throw .invalidLength
    }
    let table = Self.decodeTable
    var out: [UInt8] = []
    out.reserveCapacity((utf8.count / 4) * 3)

    var index = 0
    while index < utf8.count {
      let c0 = utf8[index]
      let c1 = utf8[index + 1]
      let c2 = utf8[index + 2]
      let c3 = utf8[index + 3]
      let isLastQuantum = (index + 4 == utf8.count)

      let v0 = try Self.decodeSextet(c0, offset: index, table: table)
      let v1 = try Self.decodeSextet(c1, offset: index + 1, table: table)

      if c2 == 0x3D {
        guard isLastQuantum && c3 == 0x3D else {
          throw .invalidPadding(offset: index + 2)
        }
        guard (v1 & 0x0F) == 0 else {
          throw .invalidPadding(offset: index + 1)
        }
        out.append((v0 << 2) | (v1 >> 4))
      } else if c3 == 0x3D {
        guard isLastQuantum else {
          throw .invalidPadding(offset: index + 3)
        }
        let v2 = try Self.decodeSextet(c2, offset: index + 2, table: table)
        guard (v2 & 0x03) == 0 else {
          throw .invalidPadding(offset: index + 2)
        }
        out.append((v0 << 2) | (v1 >> 4))
        out.append((v1 << 4) | (v2 >> 2))
      } else {
        let v2 = try Self.decodeSextet(c2, offset: index + 2, table: table)
        let v3 = try Self.decodeSextet(c3, offset: index + 3, table: table)
        out.append((v0 << 2) | (v1 >> 4))
        out.append((v1 << 4) | (v2 >> 2))
        out.append((v2 << 6) | v3)
      }
      index += 4
    }
    return out
  }

  private static func decodeSextet(
    _ byte: UInt8,
    offset: Int,
    table: [UInt8]
  ) throws(Base64Error) -> UInt8 {
    if byte == 0x3D {
      throw .invalidPadding(offset: offset)
    }
    let decoded = table[Int(byte)]
    guard decoded != 0xFF else {
      throw .invalidCharacter(byte: byte, offset: offset)
    }
    return decoded
  }
}
