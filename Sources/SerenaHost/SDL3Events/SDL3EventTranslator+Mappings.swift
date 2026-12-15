internal import CSDL3
internal import SerenaCore
internal import SerenaHostSPI

extension SDL3EventTranslator {
  // MARK: - Keyboard & IME Translation

  internal mutating func translateKey(
    windowID: UInt32,
    scancode: UInt32,
    key: UInt32,
    mod: UInt16,
    down: Bool,
    repeatKey: Bool,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let mods = Self.mapModifiers(mod)
    let changed = pressedModifiers != mods
    pressedModifiers = mods
    let code = Self.mapKey(keycode: key, scancode: scancode)
    var events: [HostEvent] = []
    if changed && !hasNativeMacScrollMonitor { events.append(.modifiersChanged(mods)) }
    if !(224...231).contains(scancode) {
      var hostKey = KeyEvent(
        code: code,
        unshiftedCharacter: unshiftedCharacter(key: key),
        modifiers: mods,
        isRepeat: down && repeatKey,
        isDown: down,
        timestamp: Self.nanosecondsToSeconds(timestampNS)
      )
      hostKey.awaitsTextInput =
        isTextInputActive && down
        && !mods.contains(.control) && !mods.contains(.meta)
        && (Self.isPrintableCharacterKey(code) || hostKey.unshiftedCharacter != nil)
      let stale = staleTextInputStop(at: timestampNS)
      if down && (stale ?? (preedit.state == .marked)) {
        switch code {
        case .arrowUp, .arrowDown, .arrowLeft, .arrowRight, .pageUp, .pageDown, .home, .end:
          hostKey.belongsToPreedit = true
        default: break
        }
      }
      if down && stale == nil { preedit.send(.keyDown) }
      if stale == nil || !hostKey.isTextInputAction { events.append(.key(hostKey)) }
    }
    return SDL3TranslationResult(events: events, needsRedraw: false, wasWakeEvent: false)
  }

  // SDL_KeyboardEvent.key carries the base symbol for the active keyboard layout.
  private func unshiftedCharacter(key: UInt32) -> String? {
    guard key >= 0x20 && key != 0x7F, let scalar = UnicodeScalar(key) else { return nil }
    return String(scalar)
  }

  internal mutating func translateTextInput(
    windowID: UInt32, text: String?
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID), let text, !text.isEmpty,
      case .one(let commit) = preedit.send(.input(text))
    else { return .empty }
    return SDL3TranslationResult(
      events: [.ime(commit)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateTextEditing(
    windowID: UInt32,
    text: String?,
    start: Int32,
    length: Int32
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    guard let text, !text.isEmpty else {
      preedit.send(.clear)
      return SDL3TranslationResult(
        events: [.ime(.cancel)],
        needsRedraw: false,
        wasWakeEvent: false
      )
    }
    preedit.send(.mark)
    let byteRange = Self.utf8ByteRange(in: text, scalarStart: start, scalarLength: length)
    return SDL3TranslationResult(
      events: [.ime(.preedit(text, byteRange))],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  // MARK: - Pure Mapping Helpers

  static func mapTheme(_ rawTheme: Int32) -> HostTheme? {
    switch rawTheme {
    case Int32(SERENA_SDL_SYSTEM_THEME_LIGHT):
      return .light
    case Int32(SERENA_SDL_SYSTEM_THEME_DARK):
      return .dark
    default:
      return nil
    }
  }

  static func mapMouseButton(_ button: UInt8) -> PointerButton? {
    switch UInt32(button) {
    case UInt32(SERENA_SDL_BUTTON_LEFT):
      return .primary
    case UInt32(SERENA_SDL_BUTTON_MIDDLE):
      return .auxiliary
    case UInt32(SERENA_SDL_BUTTON_RIGHT):
      return .secondary
    case UInt32(SERENA_SDL_BUTTON_X1):
      return .back
    case UInt32(SERENA_SDL_BUTTON_X2):
      return .forward
    default:
      return nil
    }
  }

  static func mapModifiers(_ rawMod: UInt16) -> KeyModifiers {
    var result: KeyModifiers = []
    let shiftMask = UInt16(SERENA_SDL_KMOD_LSHIFT | SERENA_SDL_KMOD_RSHIFT)
    let ctrlMask = UInt16(SERENA_SDL_KMOD_LCTRL | SERENA_SDL_KMOD_RCTRL)
    let altMask = UInt16(SERENA_SDL_KMOD_LALT | SERENA_SDL_KMOD_RALT)
    let guiMask = UInt16(SERENA_SDL_KMOD_LGUI | SERENA_SDL_KMOD_RGUI)
    let capsMask: UInt16 = 0x2000
    if (rawMod & shiftMask) != 0 { result.insert(.shift) }
    if (rawMod & ctrlMask) != 0 { result.insert(.control) }
    if (rawMod & altMask) != 0 { result.insert(.alt) }
    if (rawMod & guiMask) != 0 { result.insert(.meta) }
    if (rawMod & capsMask) != 0 { result.insert(.capsLock) }
    return result
  }

  /// Resolves logical `SDL_Keycode` first (preserving AZERTY/Dvorak/Colemak shortcuts) and falls
  /// back to physical USB `SDL_Scancode` when keycode is unset or unmapped.
  static func mapKey(keycode: UInt32, scancode: UInt32) -> KeyCode {
    // Keep keypad and ISO keys distinct even on layouts assigning a printable keycode.
    if (84...99).contains(scancode) || scancode == 100 { return mapScancode(scancode) }
    if let mapped = mapKeycode(keycode) {
      return mapped
    }
    return mapScancode(scancode)
  }

  static func mapKeycode(_ keycode: UInt32) -> KeyCode? {
    let scancodeMask: UInt32 = 0x4000_0000
    if (keycode & scancodeMask) != 0 {
      let mapped = mapScancode(keycode & ~scancodeMask)
      return mapped == .unknown ? nil : mapped
    }
    switch keycode {
    case 0x0D:
      return .enter
    case 0x1B:
      return .escape
    case 0x08:
      return .backspace
    case 0x09:
      return .tab
    case 0x7F:
      return .delete
    default:
      guard keycode < 128, let scalar = UnicodeScalar(keycode) else { return nil }
      return KeyCode.printable(Character(scalar))
    }
  }

  static func mapScancode(_ scancode: UInt32) -> KeyCode {
    switch scancode {
    case 4...29:
      return KeyCode(rawValue: UInt16(scancode - 4)) ?? .unknown
    case 30...38:
      return KeyCode(rawValue: KeyCode.digit1.rawValue + UInt16(scancode - 30)) ?? .unknown
    case 39, 98:
      return .digit0
    case 40:
      return .enter
    case 41:
      return .escape
    case 42:
      return .backspace
    case 43:
      return .tab
    case 44:
      return .space
    case 45: return .minus
    case 46: return .equal
    case 47: return .leftBracket
    case 48: return .rightBracket
    case 49: return .backslash
    case 100: return .nonUSBackslash
    case 51: return .semicolon
    case 52: return .quote
    case 53: return .grave
    case 54: return .comma
    case 55: return .period
    case 56: return .slash
    case 57: return .capsLock
    case 88: return .numpadEnter
    case 87: return .numpadPlus
    case 86: return .numpadMinus
    case 85: return .numpadMultiply
    case 84: return .numpadDivide
    case 99: return .numpadDecimal
    case 50: return .backslash
    case 58...69:
      return KeyCode(rawValue: KeyCode.f1.rawValue + UInt16(scancode - 58)) ?? .unknown
    case 74:
      return .home
    case 75:
      return .pageUp
    case 76:
      return .delete
    case 77:
      return .end
    case 78:
      return .pageDown
    case 79:
      return .arrowRight
    case 80:
      return .arrowLeft
    case 81:
      return .arrowDown
    case 82:
      return .arrowUp
    case 89...97:
      return KeyCode(rawValue: KeyCode.digit1.rawValue + UInt16(scancode - 89)) ?? .unknown
    default:
      return .unknown
    }
  }

  static func isPrintableCharacterKey(_ code: KeyCode) -> Bool {
    code.character != nil
  }

  /// Converts SDL3's Unicode scalar cursor `(start, length)` offsets into UTF-8 byte offsets
  /// matching `SerenaEdit.TextEdit` marked-text ranges.
  static func utf8ByteRange(in text: String, scalarStart: Int32, scalarLength: Int32) -> Range<Int>
  {
    let totalBytes = text.utf8.count
    guard scalarStart >= 0 else {
      return totalBytes..<totalBytes
    }
    let startScalars = Int(scalarStart)
    let endScalars = startScalars + max(Int(scalarLength), 0)
    var scalarIndex = 0
    var byteOffset = 0
    var startByte = totalBytes
    var endByte = totalBytes
    for scalar in text.unicodeScalars {
      if scalarIndex == startScalars { startByte = byteOffset }
      if scalarIndex == endScalars {
        endByte = byteOffset
        break
      }
      byteOffset += scalar.utf8.count
      scalarIndex += 1
    }
    if scalarIndex == startScalars { startByte = byteOffset }
    if scalarIndex == endScalars { endByte = byteOffset }
    return min(startByte, totalBytes)..<min(max(endByte, startByte), totalBytes)
  }

  static func sanitizeCoord(_ value: Float) -> Float {
    value.isFinite ? value : 0.0
  }

  static func nanosecondsToSeconds(_ timestampNS: UInt64) -> Double {
    Double(timestampNS) / 1_000_000_000.0
  }
}
