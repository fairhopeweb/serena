extension KeyCode {
  /// Printable equivalent when a host has no native layout information.
  package var character: String? {
    if rawValue <= Self.z.rawValue { return String(UnicodeScalar(UInt8(rawValue) + 97)) }
    if (Self.digit0.rawValue...Self.digit9.rawValue).contains(rawValue) {
      return String(UnicodeScalar(UInt8(rawValue - Self.digit0.rawValue) + 48))
    }
    switch self {
    case .space: return " "
    case .minus: return "-"
    case .equal: return "="
    case .leftBracket: return "["
    case .rightBracket: return "]"
    case .backslash: return "\\"
    case .nonUSBackslash: return "<"
    case .semicolon: return ";"
    case .quote: return "'"
    case .grave: return "`"
    case .comma: return ","
    case .period: return "."
    case .slash: return "/"
    case .capsLock: return nil
    case .numpadEnter: return nil
    case .numpadPlus: return "+"
    case .numpadMinus: return "-"
    case .numpadMultiply: return "*"
    case .numpadDivide: return "/"
    case .numpadDecimal: return "."
    default: return nil
    }
  }
}

extension KeyCode {
  package var menuCharacter: String? {
    switch self {
    case .enter: return "\r"
    case .escape: return "\u{1B}"
    case .backspace: return "\u{7F}"
    case .delete: return "\u{F728}"
    case .tab: return "\t"
    case .arrowUp: return "\u{F700}"
    case .arrowDown: return "\u{F701}"
    case .arrowLeft: return "\u{F702}"
    case .arrowRight: return "\u{F703}"
    case .home: return "\u{F729}"
    case .end: return "\u{F72B}"
    case .pageUp: return "\u{F72C}"
    case .pageDown: return "\u{F72D}"
    case .capsLock: return "⇪"
    case .numpadEnter: return "\u{3}"
    default:
      if (Self.f1.rawValue...Self.f12.rawValue).contains(rawValue),
        let scalar = UnicodeScalar(UInt32(0xF704 + rawValue - Self.f1.rawValue))
      {
        return String(scalar)
      }
      return character
    }
  }

  package var isNumberPad: Bool {
    (Self.numpadEnter.rawValue...Self.numpadDecimal.rawValue).contains(rawValue)
  }
}

extension KeyCode {
  package static func printable(_ character: Character) -> KeyCode? {
    guard let ascii = character.asciiValue else { return nil }
    switch ascii {
    case 0x61...0x7A: return KeyCode(rawValue: UInt16(ascii - 0x61))
    case 0x41...0x5A: return KeyCode(rawValue: UInt16(ascii - 0x41))
    case 0x30...0x39: return KeyCode(rawValue: Self.digit0.rawValue + UInt16(ascii - 0x30))
    default: break
    }
    switch character {
    case " ": return .space
    case "-": return .minus
    case "=": return .equal
    case "[": return .leftBracket
    case "]": return .rightBracket
    case "\\": return .backslash
    case "<": return .nonUSBackslash
    case ";": return .semicolon
    case "'": return .quote
    case "`": return .grave
    case ",": return .comma
    case ".": return .period
    case "/": return .slash
    default: return nil
    }
  }
}
