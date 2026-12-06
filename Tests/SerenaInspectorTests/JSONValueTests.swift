import SerenaInspector
import Testing

@Suite("JSONValue & Base64Codec (RFC 8259 / RFC 4648)")
struct JSONValueTests {
  @Test("Deterministic sorted-key encoding and round-trip across all value kinds")
  func roundTripSortedKeys() throws {
    let original: JSONValue = .object([
      "zeta": .bool(true),
      "alpha": .int(-42),
      "mid": .array([.null, .bool(false), .double(3.25), .string("hello")]),
      "nested": .object(["b": .int(2), "a": .int(1)]),
    ])
    let encoded = original.encode()
    let expected =
      "{\"alpha\":-42,\"mid\":[null,false,3.25,\"hello\"],"
      + "\"nested\":{\"a\":1,\"b\":2},\"zeta\":true}"
    #expect(encoded == expected)
    let decoded = try JSONValue.parse(encoded)
    #expect(decoded == original)
  }

  @Test("Control character escaping (< 0x20), \\uXXXX escapes, and UTF-16 surrogate pairs")
  func stringEscapesAndSurrogatePairs() throws {
    let control = "a\u{0000}\u{0008}\u{000C}\n\r\t\u{001F}\"\\b"
    let encoded = JSONValue.string(control).encode()
    #expect(encoded.contains("\\u0000"))
    #expect(encoded.contains("\\u001f"))
    #expect(encoded.contains("\\b\\f\\n\\r\\t"))
    #expect(try JSONValue.parse(encoded) == .string(control))

    let rocket = try JSONValue.parse("\"launch \\uD83D\\uDE80 \\u0041\"")
    #expect(rocket == .string("launch \u{1F680} A"))

    #expect(throws: JSONError.invalidUnicodeScalar(offset: 1)) {
      _ = try JSONValue.parse("\"\\uD83D\"")
    }
    #expect(throws: JSONError.invalidUnicodeScalar(offset: 1)) {
      _ = try JSONValue.parse("\"\\uDE80\"")
    }
    #expect(throws: JSONError.invalidUnicodeScalar(offset: 1)) {
      _ = try JSONValue.parse("\"\\uD83D\\u0041\"")
    }
  }

  @Test("Parser enforces 64-level max nesting depth cap")
  func maxDepthEnforcement() throws {
    let depth64 = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
    let parsed = try JSONValue.parse(depth64)
    #expect(parsed.arrayValue != nil)

    let depth65 = String(repeating: "[", count: 65) + String(repeating: "]", count: 65)
    #expect(throws: JSONError.maxDepthExceeded(limit: 64)) {
      _ = try JSONValue.parse(depth65)
    }
  }

  @Test("Parser strictly rejects malformed RFC 8259 inputs and invalid UTF-8")
  func malformedInputsRejected() {
    let invalidSamples = [
      "",
      "   ",
      "{\"a\":1,}",
      "[1,2,]",
      "01",
      "+1",
      "1.",
      "1e+",
      "\"raw\nnewline\"",
      "\"bad\\xescape\"",
      "true false",
      "{\"unterminated\": 1",
    ]
    for sample in invalidSamples {
      #expect(throws: JSONError.self) {
        _ = try JSONValue.parse(sample)
      }
    }

    let invalidUTF8: [UInt8] = [0x22, 0xFF, 0xFE, 0x22]
    #expect(throws: JSONError.invalidUTF8(offset: 1)) {
      _ = try JSONValue.parse(invalidUTF8)
    }
  }

  @Test("Base64Codec round-trips arbitrary bytes and rejects invalid encodings")
  func base64RoundTripAndValidation() throws {
    #expect(Base64Codec.encode([]).isEmpty)
    #expect(try Base64Codec.decode("").isEmpty)

    #expect(Base64Codec.encode(Array("f".utf8)) == "Zg==")
    #expect(Base64Codec.encode(Array("fo".utf8)) == "Zm8=")
    #expect(Base64Codec.encode(Array("foo".utf8)) == "Zm9v")
    #expect(Base64Codec.encode(Array("foobar".utf8)) == "Zm9vYmFy")

    let allBytes = (0..<256).map { UInt8($0) }
    let encoded = Base64Codec.encode(allBytes)
    let decoded = try Base64Codec.decode(encoded)
    #expect(decoded == allBytes)

    #expect(throws: Base64Error.invalidLength) {
      _ = try Base64Codec.decode("abc")
    }
    #expect(throws: Base64Error.self) {
      _ = try Base64Codec.decode("Zm$=")
    }
    #expect(throws: Base64Error.self) {
      _ = try Base64Codec.decode("Z===")
    }
    #expect(throws: Base64Error.self) {
      _ = try Base64Codec.decode("Zh==")
    }
  }
}
