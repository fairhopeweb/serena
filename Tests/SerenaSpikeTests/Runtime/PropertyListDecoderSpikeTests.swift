import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Doc 20 D3: FoundationEssentials XML property lists")
struct PropertyListDecoderSpikeTests {
  private func document(_ value: String) -> Data {
    Data("<plist version=\"1.0\"><dict><key>K</key>\(value)</dict></plist>".utf8)
  }

  @Test("Typed dictionaries, arrays, entities and CDATA decode; strings are not booleans")
  func typedXML() throws {
    let decoder = PropertyListDecoder()
    let xml = document("<array><string>A &amp; <![CDATA[B < C]]></string></array>")
    let entries = try decoder.decode([String: [String]].self, from: xml)
    #expect(entries["K"] == ["A & B < C"])
    let flags = try decoder.decode([String: Bool].self, from: document("<true/>"))
    #expect(flags["K"] == true)
    #expect(throws: DecodingError.self) {
      try decoder.decode([String: Bool].self, from: document("<string>true</string>"))
    }
  }

  #if os(Linux)
    @Test("Swift 6.4 accepts trailing content, XML control references and paired boolean tags")
    func validationDifferences() throws {
      let decoder = PropertyListDecoder()
      let xml = document("<string>&#1;</string>")
      let strings = try decoder.decode([String: String].self, from: xml)
      #expect(strings["K"] == "\u{1}")
      let trailing = document("<true/>") + Data("unexpected".utf8)
      let flags = try decoder.decode([String: Bool].self, from: trailing)
      #expect(flags["K"] == true)
      let paired = try decoder.decode([String: Bool].self, from: document("<true></true>"))
      #expect(paired["K"] == true)
    }

    @Test("Inline comments fail and integer decoding cannot distinguish an integral real")
    func mergeDifferences() throws {
      let decoder = PropertyListDecoder()
      let commented = document("<string>pre<![CDATA[a < b]]>post<!-- inline --></string>")
      #expect(throws: DecodingError.self) {
        try decoder.decode([String: String].self, from: commented)
      }
      let integer = try decoder.decode([String: Int].self, from: document("<integer>7</integer>"))
      let real = try decoder.decode([String: Int].self, from: document("<real>7.0</real>"))
      #expect(integer == real)
    }
  #endif
}
