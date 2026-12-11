#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Errors thrown by Serena's RFC 8259 JSON parser and encoder.
package enum JSONError: Error, Sendable, Equatable {
  case emptyInput
  case maxDepthExceeded(limit: Int)
  case invalidUTF8
  case invalidJSON(String)
}

/// RFC 8259 JSON value representation backed by `FoundationEssentials` `Codable`.
public enum JSONValue: Sendable, Equatable, Codable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// Default recursive nesting limit enforced during parsing.
  package static let defaultMaxDepth: Int = 64

  public var isNull: Bool {
    if case .null = self { return true }
    return false
  }
  public var boolValue: Bool? {
    if case .bool(let v) = self { return v }
    return nil
  }
  public var intValue: Int64? {
    if case .int(let v) = self { return v }
    return nil
  }
  public var doubleValue: Double? {
    switch self {
    case .double(let v): v
    case .int(let v): Double(v)
    default: nil
    }
  }
  public var stringValue: String? {
    if case .string(let v) = self { return v }
    return nil
  }
  public var arrayValue: [JSONValue]? {
    if case .array(let v) = self { return v }
    return nil
  }
  public var objectValue: [String: JSONValue]? {
    if case .object(let v) = self { return v }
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

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      guard value.isFinite else {
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Non-finite number")
      }
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: JSONValue].self) {
      self = .object(value)
    } else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .int(let value): try container.encode(value)
    case .double(let value):
      if !value.isFinite {
        try container.encodeNil()
      } else {
        try container.encode(value == 0.0 ? 0.0 : value)
      }
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  /// Parses an RFC 8259 JSON document from a Swift `String`.
  package static func parse(
    _ text: String,
    maxDepth: Int = defaultMaxDepth
  ) throws(JSONError) -> JSONValue {
    try Self.parse(Array(text.utf8), maxDepth: maxDepth)
  }

  /// Parses an RFC 8259 JSON document from raw UTF-8 bytes.
  package static func parse(
    _ bytes: [UInt8],
    maxDepth: Int = defaultMaxDepth
  ) throws(JSONError) -> JSONValue {
    try Self.validateInput(bytes, maxDepth: max(maxDepth, 1))
    do {
      return try JSONDecoder().decode(JSONValue.self, from: Data(bytes))
    } catch {
      throw .invalidJSON(String(describing: error))
    }
  }

  /// Encodes this value into a deterministic, sorted-key RFC 8259 JSON string.
  public func encode(pretty: Bool = false) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting =
      pretty
      ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      : [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(self) else { return "null" }
    return String(decoding: data, as: UTF8.self)
  }

  /// Encodes this value into deterministic, sorted-key UTF-8 RFC 8259 JSON bytes.
  package func encodeUTF8(pretty: Bool = false) -> [UInt8] {
    Array(encode(pretty: pretty).utf8)
  }

  /// Escapes `text` as a double-quoted RFC 8259 JSON string literal.
  package static func escapeString(_ text: String) -> String {
    JSONValue.string(text).encode()
  }

  private static func validateInput(_ bytes: [UInt8], maxDepth: Int) throws(JSONError) {
    guard String(validating: bytes, as: UTF8.self) != nil else { throw .invalidUTF8 }
    var depth = 0
    var inString = false
    var escaped = false
    var hasToken = false
    var lastNonWS: UInt8 = 0
    for byte in bytes {
      if inString {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          inString = false
          lastNonWS = 0x22
        }
        continue
      }
      if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
      hasToken = true
      switch byte {
      case 0x22: inString = true
      case 0x5B, 0x7B:
        depth += 1
        if depth > maxDepth { throw .maxDepthExceeded(limit: maxDepth) }
        lastNonWS = byte
      case 0x5D, 0x7D:
        if lastNonWS == 0x2C { throw .invalidJSON("Trailing comma is not permitted by RFC 8259") }
        depth -= 1
        lastNonWS = byte
      default: lastNonWS = byte
      }
    }
    guard hasToken else { throw .emptyInput }
  }
}

/// Errors thrown when decoding strict RFC 4648 Base64 strings.
package enum Base64Error: Error, Sendable, Equatable {
  case invalidLength
  case invalidEncoding
  case invalidPadding
}

/// RFC 4648 Base64 encoder and strict canonical decoder backed by `FoundationEssentials.Data`.
package enum Base64Codec {
  /// Encodes raw bytes into a standard RFC 4648 Base64 string with `=` padding.
  package static func encode(_ bytes: [UInt8]) -> String {
    bytes.isEmpty ? "" : Data(bytes).base64EncodedString()
  }

  /// Decodes a canonical RFC 4648 Base64 string back into raw bytes.
  package static func decode(_ text: String) throws(Base64Error) -> [UInt8] {
    guard !text.isEmpty else { return [] }
    guard text.utf8.count % 4 == 0 else { throw .invalidLength }
    guard let data = Data(base64Encoded: text) else { throw .invalidEncoding }
    guard data.base64EncodedString() == text else { throw .invalidPadding }
    return Array(data)
  }
}
