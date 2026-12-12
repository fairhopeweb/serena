internal import CSDL3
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
    pressedModifiers = mods
    let code = Self.mapKey(keycode: key, scancode: scancode)
    let isRepeat = down && repeatKey

    if isTextInputActive {
      if down {
        if !mods.contains(.control) && !mods.contains(.meta) && Self.isPrintableCharacterKey(code) {
          suppressedTextScancodes.insert(scancode)
          return .empty
        }
      } else if suppressedTextScancodes.remove(scancode) != nil {
        return .empty
      }
    }

    let hostKey = KeyEvent(
      code: code,
      text: nil,
      modifiers: mods,
      isRepeat: isRepeat,
      isDown: down,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.key(hostKey)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal func translateTextInput(windowID: UInt32, text: String?) -> SDL3TranslationResult {
    guard matchesWindow(windowID), let text, !text.isEmpty else { return .empty }
    return SDL3TranslationResult(
      events: [.ime(.commit(text))],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal func translateTextEditing(
    windowID: UInt32,
    text: String?,
    start: Int32,
    length: Int32
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    guard let text, !text.isEmpty else {
      return SDL3TranslationResult(
        events: [.ime(.cancel)],
        needsRedraw: false,
        wasWakeEvent: false
      )
    }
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
    case 0x61...0x7A:
      return KeyCode(rawValue: UInt16(keycode - 0x61))
    case 0x41...0x5A:
      return KeyCode(rawValue: UInt16(keycode - 0x41))
    case 0x30...0x39:
      return KeyCode(rawValue: KeyCode.digit0.rawValue + UInt16(keycode - 0x30))
    case 0x0D:
      return .enter
    case 0x1B:
      return .escape
    case 0x08:
      return .backspace
    case 0x09:
      return .tab
    case 0x20:
      return .space
    case 0x7F:
      return .delete
    default:
      return nil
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
    case 40, 88:
      return .enter
    case 41:
      return .escape
    case 42:
      return .backspace
    case 43:
      return .tab
    case 44:
      return .space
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
    let raw = code.rawValue
    return raw <= KeyCode.z.rawValue
      || (raw >= KeyCode.digit0.rawValue && raw <= KeyCode.digit9.rawValue)
      || code == .space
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
