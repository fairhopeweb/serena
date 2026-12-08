internal import SerenaCore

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

    let innerBytes = bytes[nextIdx..<closeIdx]
    cursor = closeIdx + 1
    guard !innerBytes.isEmpty else { return }

    if isClosingStart {
      let closingName = extractTagName(from: innerBytes.dropFirst()).lowercasedASCII()
      handleClosingTag(closingName)
      return
    }

    let name = extractTagName(from: innerBytes).lowercasedASCII()
    guard !name.isEmpty else { return }
    let rawTail = innerBytes.dropFirst(name.utf8.count)
    let (attrTail, selfClosing) = splitAttributeTail(rawTail)

    if name == "script" || name == "style" || name == "head" {
      skipRawElement(named: name)
      return
    }

    handleOpeningTag(name: name, attrs: attrTail, selfClosing: selfClosing)
  }

  internal func extractAttribute(
    _ attrBytes: ArraySlice<UInt8>,
    named targetName: String
  ) -> String? {
    let expected = targetName.lowercasedASCII()
    var i = attrBytes.startIndex
    let end = attrBytes.endIndex
    while i < end {
      while i < end && attrBytes[i] <= 0x20 {
        i += 1
      }
      let keyStart = i
      while i < end && Self.isAttributeNameByte(attrBytes[i]) {
        i += 1
      }
      guard i > keyStart else {
        i += 1
        continue
      }
      let key = String(decoding: attrBytes[keyStart..<i], as: UTF8.self).lowercasedASCII()
      while i < end && attrBytes[i] <= 0x20 {
        i += 1
      }
      guard i < end && attrBytes[i] == 0x3D else {
        continue
      }
      i += 1
      while i < end && attrBytes[i] <= 0x20 {
        i += 1
      }
      guard i < end else { break }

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
    let utf8 = content.utf8
    var i = utf8.startIndex
    var segStart = i
    while i < utf8.endIndex {
      let byte = utf8[i]
      if byte == 0x0D || byte == 0x0A {
        if segStart < i {
          text.append(contentsOf: content[segStart..<i])
          lineHasContent = true
        }
        appendNewline(block: blocks.last ?? .codeBlock(language: nil))
        let next = utf8.index(after: i)
        if byte == 0x0D && next < utf8.endIndex && utf8[next] == 0x0A {
          i = utf8.index(after: next)
        } else {
          i = next
        }
        segStart = i
      } else {
        i = utf8.index(after: i)
      }
    }
    if segStart < utf8.endIndex {
      text.append(contentsOf: content[segStart..<utf8.endIndex])
      lineHasContent = true
    }
  }

  private func splitAttributeTail(
    _ raw: ArraySlice<UInt8>
  ) -> (attrs: ArraySlice<UInt8>, selfClosing: Bool) {
    var i = raw.startIndex
    let end = raw.endIndex
    while i < end {
      while i < end && raw[i] <= 0x20 {
        i += 1
      }
      guard i < end else { break }
      if raw[i] == 0x2F {
        var j = i + 1
        while j < end && raw[j] <= 0x20 {
          j += 1
        }
        if j == end {
          return (raw[raw.startIndex..<i], true)
        }
        i += 1
        continue
      }
      let keyStart = i
      while i < end && Self.isAttributeNameByte(raw[i]) {
        i += 1
      }
      guard i > keyStart else {
        i += 1
        continue
      }
      while i < end && raw[i] <= 0x20 {
        i += 1
      }
      guard i < end && raw[i] == 0x3D else { continue }
      i += 1
      while i < end && raw[i] <= 0x20 {
        i += 1
      }
      guard i < end else { break }
      _ = readAttributeValue(raw, index: &i)
    }
    return (raw, false)
  }

  private func startsWith(_ literal: String) -> Bool {
    let target = literal.utf8
    guard cursor + target.count <= bytes.count else { return false }
    var pos = cursor
    for byte in target {
      if bytes[pos] != byte {
        return false
      }
      pos += 1
    }
    return true
  }

  private mutating func skipUntil(_ terminator: String) {
    let target = terminator.utf8
    let targetLen = target.count
    while cursor + targetLen <= bytes.count {
      var matched = true
      var pos = cursor
      for byte in target {
        if bytes[pos] != byte {
          matched = false
          break
        }
        pos += 1
      }
      if matched {
        cursor += targetLen
        return
      }
      cursor += 1
    }
    cursor = bytes.count
  }

  private mutating func skipRawElement(named name: String) {
    let endPattern = "</\(name)"
    let endUTF8 = endPattern.utf8
    let patternLen = endUTF8.count
    while cursor < bytes.count {
      if bytes[cursor] == 0x3C && cursor + patternLen < bytes.count {
        var matched = true
        var pos = cursor
        for expected in endUTF8 {
          let actual = bytes[pos]
          let lower = (actual >= 0x41 && actual <= 0x5A) ? actual + 32 : actual
          if lower != expected {
            matched = false
            break
          }
          pos += 1
        }
        if matched {
          let after = bytes[cursor + patternLen]
          if after <= 0x20 || after == 0x2F || after == 0x3E {
            cursor += patternLen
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

  private func extractTagName(from raw: ArraySlice<UInt8>) -> String {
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

  private func readAttributeValue(_ attrBytes: ArraySlice<UInt8>, index i: inout Int) -> String {
    let end = attrBytes.endIndex
    if attrBytes[i] == 0x22 || attrBytes[i] == 0x27 {
      let quote = attrBytes[i]
      i += 1
      let valStart = i
      while i < end && attrBytes[i] != quote {
        i += 1
      }
      let value = String(decoding: attrBytes[valStart..<i], as: UTF8.self)
      if i < end {
        i += 1
      }
      return value
    }
    let valStart = i
    while i < end && attrBytes[i] > 0x20 && attrBytes[i] != 0x3E {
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
