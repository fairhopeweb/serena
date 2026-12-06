extension HTMLFragmentParser {
  internal mutating func parseTextRun() {
    let start = cursor
    while cursor < bytes.count && bytes[cursor] != 0x3C {
      cursor += 1
    }
    let raw = String(decoding: bytes[start..<cursor], as: UTF8.self)
    appendDecodedText(TextEditHTML.unescape(raw))
  }

  internal mutating func parseTagOrComment() {
    if startsWith("<!--") {
      skipUntil("-->")
      return
    }
    if startsWith("<!") {
      skipUntil(">")
      return
    }

    let nextIdx = cursor + 1
    guard nextIdx < bytes.count else {
      appendDecodedText("<")
      cursor += 1
      return
    }
    let firstByte = bytes[nextIdx]
    let isOpeningStart = Self.isASCIIAlpha(firstByte)
    let isClosingStart =
      firstByte == 0x2F
      && nextIdx + 1 < bytes.count
      && Self.isASCIIAlpha(bytes[nextIdx + 1])

    guard isOpeningStart || isClosingStart else {
      appendDecodedText("<")
      cursor += 1
      return
    }

    guard let closeIdx = findTagClose(from: nextIdx) else {
      let rest = String(decoding: bytes[cursor..<bytes.count], as: UTF8.self)
      appendDecodedText(TextEditHTML.unescape(rest))
      cursor = bytes.count
      return
    }

    let innerBytes = Array(bytes[nextIdx..<closeIdx])
    cursor = closeIdx + 1
    guard !innerBytes.isEmpty else { return }

    if isClosingStart {
      let closingName = extractTagName(from: Array(innerBytes.dropFirst())).lowercasedASCII()
      handleClosingTag(closingName)
      return
    }

    let name = extractTagName(from: innerBytes).lowercasedASCII()
    guard !name.isEmpty else { return }
    let rawTail = Array(innerBytes.dropFirst(name.utf8.count))
    let (attrTail, selfClosing) = splitAttributeTail(rawTail)

    if name == "script" || name == "style" || name == "head" {
      skipRawElement(named: name)
      return
    }

    handleOpeningTag(name: name, attrs: attrTail, selfClosing: selfClosing)
  }

  internal func extractAttribute(_ attrs: String, named targetName: String) -> String? {
    let attrBytes = Array(attrs.utf8)
    let expected = targetName.lowercasedASCII()
    var i = 0
    while i < attrBytes.count {
      while i < attrBytes.count && attrBytes[i] <= 0x20 {
        i += 1
      }
      let keyStart = i
      while i < attrBytes.count && Self.isAttributeNameByte(attrBytes[i]) {
        i += 1
      }
      guard i > keyStart else {
        i += 1
        continue
      }
      let key = String(decoding: attrBytes[keyStart..<i], as: UTF8.self).lowercasedASCII()
      while i < attrBytes.count && attrBytes[i] <= 0x20 {
        i += 1
      }
      guard i < attrBytes.count && attrBytes[i] == 0x3D else {
        continue
      }
      i += 1
      while i < attrBytes.count && attrBytes[i] <= 0x20 {
        i += 1
      }
      guard i < attrBytes.count else { break }

      let rawValue = readAttributeValue(attrBytes, index: &i)
      if key == expected {
        return TextEditHTML.unescape(rawValue)
      }
    }
    return nil
  }

  private mutating func appendDecodedText(_ decoded: String) {
    guard !decoded.isEmpty else { return }
    if pendingEmptyBlockBR {
      pendingEmptyBlockBR = false
      appendNewline(block: currentDefaultBlock())
    }
    if inPreDepth > 0 {
      appendPreText(decoded)
    } else {
      text.append(decoded)
      lineHasContent = true
    }
  }

  private mutating func appendPreText(_ content: String) {
    let preBytes = Array(content.utf8)
    var i = 0
    var segStart = 0
    while i < preBytes.count {
      if preBytes[i] == 0x0D || preBytes[i] == 0x0A {
        if segStart < i {
          text.append(String(decoding: preBytes[segStart..<i], as: UTF8.self))
          lineHasContent = true
        }
        appendNewline(block: blocks.last ?? .codeBlock(language: nil))
        if preBytes[i] == 0x0D && i + 1 < preBytes.count && preBytes[i + 1] == 0x0A {
          i += 2
        } else {
          i += 1
        }
        segStart = i
      } else {
        i += 1
      }
    }
    if segStart < preBytes.count {
      text.append(String(decoding: preBytes[segStart..<preBytes.count], as: UTF8.self))
      lineHasContent = true
    }
  }

  private func splitAttributeTail(_ raw: [UInt8]) -> (attrs: String, selfClosing: Bool) {
    var i = 0
    while i < raw.count {
      while i < raw.count && raw[i] <= 0x20 {
        i += 1
      }
      guard i < raw.count else { break }
      if raw[i] == 0x2F {
        var j = i + 1
        while j < raw.count && raw[j] <= 0x20 {
          j += 1
        }
        if j == raw.count {
          return (String(decoding: raw[0..<i], as: UTF8.self), true)
        }
        i += 1
        continue
      }
      let keyStart = i
      while i < raw.count && Self.isAttributeNameByte(raw[i]) {
        i += 1
      }
      guard i > keyStart else {
        i += 1
        continue
      }
      while i < raw.count && raw[i] <= 0x20 {
        i += 1
      }
      guard i < raw.count && raw[i] == 0x3D else { continue }
      i += 1
      while i < raw.count && raw[i] <= 0x20 {
        i += 1
      }
      guard i < raw.count else { break }
      _ = readAttributeValue(raw, index: &i)
    }
    return (String(decoding: raw, as: UTF8.self), false)
  }

  private func startsWith(_ literal: String) -> Bool {
    let target = Array(literal.utf8)
    guard cursor + target.count <= bytes.count else { return false }
    for idx in 0..<target.count where bytes[cursor + idx] != target[idx] {
      return false
    }
    return true
  }

  private mutating func skipUntil(_ terminator: String) {
    let target = Array(terminator.utf8)
    while cursor + target.count <= bytes.count {
      var matched = true
      for idx in 0..<target.count where bytes[cursor + idx] != target[idx] {
        matched = false
        break
      }
      if matched {
        cursor += target.count
        return
      }
      cursor += 1
    }
    cursor = bytes.count
  }

  private mutating func skipRawElement(named name: String) {
    let endPattern = Array("</\(name)".utf8)
    while cursor < bytes.count {
      if bytes[cursor] == 0x3C && cursor + endPattern.count < bytes.count {
        var matched = true
        for idx in 0..<endPattern.count {
          let actual = bytes[cursor + idx]
          let lower = (actual >= 0x41 && actual <= 0x5A) ? actual + 32 : actual
          if lower != endPattern[idx] {
            matched = false
            break
          }
        }
        if matched {
          let after = bytes[cursor + endPattern.count]
          if after <= 0x20 || after == 0x2F || after == 0x3E {
            cursor += endPattern.count
            skipUntil(">")
            return
          }
        }
      }
      cursor += 1
    }
  }

  private func findTagClose(from start: Int) -> Int? {
    var i = start
    var quote: UInt8 = 0
    while i < bytes.count {
      let b = bytes[i]
      if quote != 0 {
        if b == quote {
          quote = 0
        }
      } else if b == 0x22 || b == 0x27 {
        quote = b
      } else if b == 0x3E {
        return i
      }
      i += 1
    }
    return nil
  }

  private func extractTagName(from raw: [UInt8]) -> String {
    var name = ""
    for byte in raw {
      let isNameByte =
        Self.isASCIIAlpha(byte)
        || (byte >= 0x30 && byte <= 0x39)
        || byte == 0x2D
      if !isNameByte {
        break
      }
      name.unicodeScalars.append(Unicode.Scalar(byte))
    }
    return name
  }

  private func readAttributeValue(_ attrBytes: [UInt8], index i: inout Int) -> String {
    if attrBytes[i] == 0x22 || attrBytes[i] == 0x27 {
      let quote = attrBytes[i]
      i += 1
      let valStart = i
      while i < attrBytes.count && attrBytes[i] != quote {
        i += 1
      }
      let value = String(decoding: attrBytes[valStart..<i], as: UTF8.self)
      if i < attrBytes.count {
        i += 1
      }
      return value
    }
    let valStart = i
    while i < attrBytes.count && attrBytes[i] > 0x20 && attrBytes[i] != 0x3E {
      i += 1
    }
    return String(decoding: attrBytes[valStart..<i], as: UTF8.self)
  }

  private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
  }

  private static func isAttributeNameByte(_ byte: UInt8) -> Bool {
    Self.isASCIIAlpha(byte)
      || (byte >= 0x30 && byte <= 0x39)
      || byte == 0x2D || byte == 0x5F || byte == 0x3A
  }
}
