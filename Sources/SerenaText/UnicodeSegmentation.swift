/// Pure-Swift Unicode UAX #29 grapheme cluster & word segmentation and UAX #24 script splitting.
public enum UnicodeSegmentation {
  private enum GraphemeProp: UInt8 {
    case other = 0
    case cr = 1
    case lf = 2
    case control = 3
    case extend = 4
    case zwj = 5
    case regionalIndicator = 6
    case prepend = 7
    case spacingMark = 8
    case hangulL = 9
    case hangulV = 10
    case hangulT = 11
    case hangulLV = 12
    case hangulLVT = 13
    case extendedPictographic = 14
  }

  private enum WordClass: UInt8 {
    case other = 0
    case whitespace = 1
    case newline = 2
    case letter = 3
    case numeric = 4
    case midLetter = 5
    case midNum = 6
    case cjkIdeograph = 7
  }

  /// Returns UTF-8 byte ranges for every UAX #29 extended grapheme cluster in `text`.
  ///
  /// Keeps CR+LF pairs, Regional Indicator flag pairs, Hangul syllable jamo sequences, combining
  /// marks / spacing marks, and Emoji ZWJ sequences intact as single clusters.
  public static func graphemeClusterRanges(in text: String) -> [Range<Int>] {
    guard !text.isEmpty else { return [] }
    let boundaries = graphemeClusterBoundaries(in: text)
    guard boundaries.count >= 2 else { return [] }
    var ranges: [Range<Int>] = []
    ranges.reserveCapacity(boundaries.count - 1)
    for idx in 0..<(boundaries.count - 1) {
      ranges.append(boundaries[idx]..<boundaries[idx + 1])
    }
    return ranges
  }

  /// Returns ascending UTF-8 byte boundary offsets for UAX #29 grapheme clusters in `text`.
  public static func graphemeClusterBoundaries(in text: String) -> [Int] {
    guard !text.isEmpty else { return [] }
    var boundaries: [Int] = [0]
    var byteOffset = 0
    var prevProp: GraphemeProp?
    var inExtPictZWJ = false
    var sawExtPict = false
    var riRunLength = 0

    for scalar in text.unicodeScalars {
      let prop = graphemeProperty(of: scalar)
      let width = UTF8.width(scalar)
      if let prev = prevProp {
        let shouldBreak = isGraphemeBreak(
          prev: prev,
          next: prop,
          inExtPictZWJ: inExtPictZWJ,
          riRunLength: riRunLength
        )
        if shouldBreak {
          boundaries.append(byteOffset)
          inExtPictZWJ = false
          sawExtPict = prop == .extendedPictographic
          riRunLength = prop == .regionalIndicator ? 1 : 0
        } else {
          updateGraphemeState(
            prop: prop,
            sawExtPict: &sawExtPict,
            inExtPictZWJ: &inExtPictZWJ,
            riRunLength: &riRunLength
          )
        }
      } else {
        sawExtPict = prop == .extendedPictographic
        riRunLength = prop == .regionalIndicator ? 1 : 0
      }
      prevProp = prop
      byteOffset += width
    }
    boundaries.append(byteOffset)
    return boundaries
  }

  /// Splits `text` into UAX #29-aligned word/token UTF-8 byte ranges preserving grapheme clusters.
  public static func wordRanges(in text: String) -> [Range<Int>] {
    let clusters = graphemeClusterRanges(in: text)
    guard !clusters.isEmpty else { return [] }
    let utf8 = text.utf8
    var classes: [WordClass] = []
    classes.reserveCapacity(clusters.count)
    for range in clusters {
      let startIdx = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
      let scalar = text[startIdx...].unicodeScalars.first ?? Unicode.Scalar(UInt8(0))
      classes.append(wordClass(of: scalar))
    }

    var result: [Range<Int>] = []
    var idx = 0
    while idx < clusters.count {
      let cls = classes[idx]
      let startByte = clusters[idx].lowerBound
      var endIdx = idx + 1
      switch cls {
      case .letter:
        while endIdx < clusters.count {
          let next = classes[endIdx]
          if next == .letter || next == .numeric {
            endIdx += 1
          } else if next == .midLetter,
            endIdx + 1 < clusters.count && classes[endIdx + 1] == .letter
          {
            endIdx += 2
          } else {
            break
          }
        }
      case .numeric:
        while endIdx < clusters.count {
          let next = classes[endIdx]
          if next == .numeric || next == .letter {
            endIdx += 1
          } else if next == .midNum,
            endIdx + 1 < clusters.count && classes[endIdx + 1] == .numeric
          {
            endIdx += 2
          } else {
            break
          }
        }
      case .whitespace:
        while endIdx < clusters.count && classes[endIdx] == .whitespace {
          endIdx += 1
        }
      case .newline, .cjkIdeograph, .other, .midLetter, .midNum:
        break
      }
      result.append(startByte..<clusters[endIdx - 1].upperBound)
      idx = endIdx
    }
    return result
  }
}

extension UnicodeSegmentation {
  private static func isGraphemeBreak(
    prev: GraphemeProp,
    next: GraphemeProp,
    inExtPictZWJ: Bool,
    riRunLength: Int
  ) -> Bool {
    if prev == .cr && next == .lf { return false }
    if prev == .control || prev == .cr || prev == .lf { return true }
    if next == .control || next == .cr || next == .lf { return true }
    if prev == .hangulL
      && (next == .hangulL || next == .hangulV || next == .hangulLV || next == .hangulLVT)
    {
      return false
    }
    if (prev == .hangulLV || prev == .hangulV) && (next == .hangulV || next == .hangulT) {
      return false
    }
    if (prev == .hangulLVT || prev == .hangulT) && next == .hangulT { return false }
    if next == .extend || next == .zwj || next == .spacingMark { return false }
    if prev == .prepend { return false }
    if inExtPictZWJ && next == .extendedPictographic { return false }
    if prev == .regionalIndicator && next == .regionalIndicator {
      return (riRunLength & 1) == 0
    }
    return true
  }

  private static func updateGraphemeState(
    prop: GraphemeProp,
    sawExtPict: inout Bool,
    inExtPictZWJ: inout Bool,
    riRunLength: inout Int
  ) {
    if prop == .regionalIndicator { riRunLength += 1 } else { riRunLength = 0 }
    switch prop {
    case .extendedPictographic:
      sawExtPict = true
      inExtPictZWJ = false
    case .extend:
      inExtPictZWJ = false
    case .zwj:
      inExtPictZWJ = sawExtPict
      sawExtPict = false
    default:
      sawExtPict = false
      inExtPictZWJ = false
    }
  }

  private static func graphemeProperty(of scalar: Unicode.Scalar) -> GraphemeProp {
    let v = scalar.value
    if v == 0x000D { return .cr }
    if v == 0x000A { return .lf }
    if v == 0x200D { return .zwj }
    if (0x1F1E6...0x1F1FF).contains(v) { return .regionalIndicator }
    if isHangulSyllableOrJamo(v) { return hangulProp(v) }
    if isControlScalar(v) { return .control }
    if isExtendScalar(v) { return .extend }
    if isSpacingMarkScalar(v) { return .spacingMark }
    if isPrependScalar(v) { return .prepend }
    if isExtendedPictographic(v) { return .extendedPictographic }
    return .other
  }

  private static func isHangulSyllableOrJamo(_ v: UInt32) -> Bool {
    (0x1100...0x11FF).contains(v) || (0xA960...0xA97C).contains(v)
      || (0xD7B0...0xD7FB).contains(v) || (0xAC00...0xD7A3).contains(v)
  }

  private static func hangulProp(_ v: UInt32) -> GraphemeProp {
    switch v {
    case 0x1100...0x115F, 0xA960...0xA97C: return .hangulL
    case 0x1160...0x11A7, 0xD7B0...0xD7C6: return .hangulV
    case 0x11A8...0x11FF, 0xD7CB...0xD7FB: return .hangulT
    case 0xAC00...0xD7A3: return ((v - 0xAC00) % 28 == 0) ? .hangulLV : .hangulLVT
    default: return .other
    }
  }

  private static func isControlScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x0000...0x0009, 0x000B...0x000C, 0x000E...0x001F, 0x007F...0x009F,
      0x00AD, 0x061C, 0x200B, 0x200E...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFEFF:
      return true
    default:
      return false
    }
  }

  private static func isExtendScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x0300...0x036F, 0x0483...0x0489, 0x0591...0x05BD, 0x05BF,
      0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7, 0x0610...0x061A,
      0x064B...0x065F, 0x0670, 0x06D6...0x06DC, 0x06DF...0x06E4,
      0x06E7...0x06E8, 0x06EA...0x06ED, 0x0711, 0x0730...0x074A,
      0x07EB...0x07F3, 0x0859...0x085B, 0x0897...0x089F, 0x08CA...0x08E1,
      0x08E3...0x08FF, 0x093C, 0x0941...0x0948, 0x094D, 0x0951...0x0957,
      0x0962...0x0963, 0x0E31, 0x0E34...0x0E3A, 0x0E47...0x0E4E,
      0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x200C, 0x20D0...0x20FF,
      0xFE00...0xFE0F, 0xFE20...0xFE2F, 0xFF9E...0xFF9F,
      0x1F3FB...0x1F3FF, 0xE0020...0xE007F, 0xE0100...0xE01EF:
      return true
    default:
      return false
    }
  }

  private static func isSpacingMarkScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x0903, 0x093B, 0x093E...0x0940, 0x0949...0x094C, 0x094E...0x094F,
      0x0982...0x0983, 0x09BE...0x09C0, 0x09C7...0x09C8, 0x09CB...0x09CC,
      0x0E33, 0x0EB3:
      return true
    default:
      return false
    }
  }

  private static func isPrependScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x0600...0x0605, 0x06DD, 0x070F, 0x0890...0x0891, 0x08E2:
      return true
    default:
      return false
    }
  }

  private static func isExtendedPictographic(_ v: UInt32) -> Bool {
    switch v {
    case 0x00A9, 0x00AE, 0x203C, 0x2049, 0x2122, 0x2139, 0x2194...0x2199,
      0x21A9...0x21AA, 0x231A...0x231B, 0x2328, 0x23CF, 0x23E9...0x23F3,
      0x23F8...0x23FA, 0x24C2, 0x25AA...0x25AB, 0x25B6, 0x25C0,
      0x25FB...0x25FE, 0x2600...0x27BF, 0x2934...0x2935, 0x2B05...0x2B07,
      0x2B1B...0x2B1C, 0x2B50, 0x2B55, 0x3030, 0x303D, 0x3297, 0x3299,
      0x1F000...0x1FAFF:
      return true
    default:
      return false
    }
  }

  private static func wordClass(of scalar: Unicode.Scalar) -> WordClass {
    let v = scalar.value
    switch v {
    case 0x000A, 0x000D, 0x0085, 0x2028, 0x2029: return .newline
    case 0x0009, 0x0020, 0x00A0, 0x2000...0x200A, 0x3000: return .whitespace
    case 0x0030...0x0039, 0x0660...0x0669, 0x06F0...0x06F9: return .numeric
    case 0x0027, 0x2019: return .midLetter
    case 0x002C, 0x002E: return .midNum
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
      return .cjkIdeograph
    default:
      if v == 0x005F { return .letter }
      let sc = script(of: scalar)
      if !sc.isNeutral { return sc == .han ? .cjkIdeograph : .letter }
      return .other
    }
  }
}
