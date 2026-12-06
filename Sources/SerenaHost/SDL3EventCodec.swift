internal import CSDL3

/// Pure-Swift, `Sendable`, memory-safe value representation decoded immediately from a C
/// `SerenaSDLEvent` union (copying any temporary SDL event `const char *` strings before the
/// next `SDL_PollEvent` / `SDL_PumpEvents` call can invalidate SDL's event string arena).
internal enum SDL3DecodedEvent: Sendable, Equatable {
  case quit(timestampNS: UInt64 = 0)
  case systemThemeChanged
  case windowCloseRequested(windowID: UInt32 = 1)
  case windowResized(windowID: UInt32 = 1, width: Int32, height: Int32)
  case windowPixelSizeChanged(windowID: UInt32 = 1, pixelWidth: Int32, pixelHeight: Int32)
  case windowDisplayScaleChanged(windowID: UInt32 = 1)
  case windowFocusGained(windowID: UInt32 = 1)
  case windowFocusLost(windowID: UInt32 = 1)
  case windowExposed(windowID: UInt32 = 1)
  case windowRestored(windowID: UInt32 = 1)
  case windowShown(windowID: UInt32 = 1)
  case windowMouseEnter(windowID: UInt32 = 1, timestampNS: UInt64 = 0)
  case windowMouseLeave(windowID: UInt32 = 1, timestampNS: UInt64 = 0)
  case mouseMotion(windowID: UInt32 = 1, x: Float, y: Float, timestampNS: UInt64 = 0)
  case mouseButton(
    windowID: UInt32 = 1,
    button: UInt8,
    down: Bool,
    clicks: UInt8 = 1,
    x: Float,
    y: Float,
    timestampNS: UInt64 = 0
  )
  case mouseWheel(
    windowID: UInt32 = 1,
    x: Float,
    y: Float,
    flipped: Bool = false,
    mouseX: Float,
    mouseY: Float,
    timestampNS: UInt64 = 0
  )
  case key(
    windowID: UInt32 = 1,
    scancode: UInt32,
    key: UInt32 = 0,
    mod: UInt16 = 0,
    down: Bool,
    repeatKey: Bool = false,
    timestampNS: UInt64 = 0
  )
  case textInput(windowID: UInt32 = 1, text: String?)
  case textEditing(windowID: UInt32 = 1, text: String?, start: Int32, length: Int32)
  case user(type: UInt32, windowID: UInt32 = 1, code: Int32 = 0)
  case ignored(type: UInt32)
}

internal typealias SDL3SyntheticEvent = SDL3DecodedEvent

/// `@safe` leaf isolating all `unsafe` `SerenaSDLEvent` C-union field reads and writes.
@safe
internal enum SDL3EventCodec {
  @unsafe
  static func decode(_ raw: SerenaSDLEvent) -> SDL3DecodedEvent {
    let eventType = unsafe raw.type
    switch eventType {
    case UInt32(SERENA_SDL_EVENT_QUIT):
      return .quit(timestampNS: unsafe raw.common.timestamp)
    case UInt32(SERENA_SDL_EVENT_SYSTEM_THEME_CHANGED):
      return .systemThemeChanged
    case UInt32(SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED),
      UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED),
      UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED),
      UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED),
      UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED),
      UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST),
      UInt32(SERENA_SDL_EVENT_WINDOW_EXPOSED),
      UInt32(SERENA_SDL_EVENT_WINDOW_RESTORED),
      UInt32(SERENA_SDL_EVENT_WINDOW_SHOWN),
      UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_ENTER),
      UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_LEAVE):
      return decodeWindow(unsafe raw.window)
    case UInt32(SERENA_SDL_EVENT_MOUSE_MOTION):
      let m = unsafe raw.motion
      return .mouseMotion(windowID: m.windowID, x: m.x, y: m.y, timestampNS: m.timestamp)
    case UInt32(SERENA_SDL_EVENT_MOUSE_BUTTON_DOWN), UInt32(SERENA_SDL_EVENT_MOUSE_BUTTON_UP):
      return decodeMouseButton(unsafe raw.button, eventType: eventType)
    case UInt32(SERENA_SDL_EVENT_MOUSE_WHEEL):
      return decodeMouseWheel(unsafe raw.wheel)
    case UInt32(SERENA_SDL_EVENT_KEY_DOWN), UInt32(SERENA_SDL_EVENT_KEY_UP):
      return decodeKey(unsafe raw.key, eventType: eventType)
    case UInt32(SERENA_SDL_EVENT_TEXT_INPUT):
      let t = unsafe raw.text
      return unsafe .textInput(windowID: t.windowID, text: decodeOptionalCString(t.text))
    case UInt32(SERENA_SDL_EVENT_TEXT_EDITING):
      let e = unsafe raw.edit
      return unsafe .textEditing(
        windowID: e.windowID,
        text: decodeOptionalCString(e.text),
        start: e.start,
        length: e.length
      )
    default:
      if eventType >= UInt32(SERENA_SDL_EVENT_USER) {
        let u = unsafe raw.user
        return unsafe .user(type: eventType, windowID: u.windowID, code: u.code)
      }
      return .ignored(type: eventType)
    }
  }

  private static func decodeMouseButton(
    _ b: SerenaSDLMouseButtonEvent,
    eventType: UInt32
  ) -> SDL3DecodedEvent {
    .mouseButton(
      windowID: b.windowID,
      button: b.button,
      down: eventType == UInt32(SERENA_SDL_EVENT_MOUSE_BUTTON_DOWN),
      clicks: b.clicks,
      x: b.x,
      y: b.y,
      timestampNS: b.timestamp
    )
  }

  private static func decodeMouseWheel(_ w: SerenaSDLMouseWheelEvent) -> SDL3DecodedEvent {
    .mouseWheel(
      windowID: w.windowID,
      x: w.x,
      y: w.y,
      flipped: w.direction == UInt32(SERENA_SDL_MOUSEWHEEL_FLIPPED),
      mouseX: w.mouse_x,
      mouseY: w.mouse_y,
      timestampNS: w.timestamp
    )
  }

  private static func decodeKey(
    _ k: SerenaSDLKeyboardEvent,
    eventType: UInt32
  ) -> SDL3DecodedEvent {
    .key(
      windowID: k.windowID,
      scancode: k.scancode,
      key: k.key,
      mod: k.mod,
      down: eventType == UInt32(SERENA_SDL_EVENT_KEY_DOWN),
      repeatKey: k.repeat,
      timestampNS: k.timestamp
    )
  }

  private static func decodeWindow(_ w: SerenaSDLWindowEvent) -> SDL3DecodedEvent {
    switch w.type {
    case UInt32(SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED):
      return .windowCloseRequested(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED):
      return .windowResized(windowID: w.windowID, width: w.data1, height: w.data2)
    case UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED):
      return .windowPixelSizeChanged(
        windowID: w.windowID,
        pixelWidth: w.data1,
        pixelHeight: w.data2
      )
    case UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED):
      return .windowDisplayScaleChanged(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED):
      return .windowFocusGained(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST):
      return .windowFocusLost(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_EXPOSED):
      return .windowExposed(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_RESTORED):
      return .windowRestored(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_SHOWN):
      return .windowShown(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_ENTER):
      return .windowMouseEnter(windowID: w.windowID, timestampNS: w.timestamp)
    case UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_LEAVE):
      return .windowMouseLeave(windowID: w.windowID, timestampNS: w.timestamp)
    default:
      return .ignored(type: w.type)
    }
  }

  @unsafe
  private static func decodeOptionalCString(_ ptr: UnsafePointer<CChar>?) -> String? {
    guard let ptr = unsafe ptr else { return nil }
    return unsafe String(cString: ptr)
  }
}

extension SDL3EventCodec {
  /// Round-trips a decoded event through a real C `SerenaSDLEvent` union and back via `decode(_:)`
  /// so unit tests exercise the live C-ABI struct layout and pointer decoding end-to-end.
  static func roundTripThroughCStruct(_ event: SDL3DecodedEvent) -> SDL3DecodedEvent {
    switch event {
    case .textInput(let windowID, let text):
      return unsafe withOptionalCString(text) { cStr in
        var raw = unsafe SerenaSDLEvent()
        unsafe raw.text = unsafe SerenaSDLTextInputEvent(
          type: UInt32(SERENA_SDL_EVENT_TEXT_INPUT),
          reserved: 0,
          timestamp: 0,
          windowID: windowID,
          text: cStr
        )
        return unsafe decode(raw)
      }
    case .textEditing(let windowID, let text, let start, let length):
      return unsafe withOptionalCString(text) { cStr in
        var raw = unsafe SerenaSDLEvent()
        unsafe raw.edit = unsafe SerenaSDLTextEditingEvent(
          type: UInt32(SERENA_SDL_EVENT_TEXT_EDITING),
          reserved: 0,
          timestamp: 0,
          windowID: windowID,
          text: cStr,
          start: start,
          length: length
        )
        return unsafe decode(raw)
      }
    default:
      let raw = unsafe encodeSimple(event)
      return unsafe decode(raw)
    }
  }

  @unsafe
  private static func encodeSimple(_ event: SDL3DecodedEvent) -> SerenaSDLEvent {
    var raw = unsafe SerenaSDLEvent()
    if let windowEvent = encodeWindowEvent(event) {
      unsafe raw.window = windowEvent
      return unsafe raw
    }
    switch event {
    case .quit(let ts):
      unsafe raw.common = SerenaSDLCommonEvent(
        type: UInt32(SERENA_SDL_EVENT_QUIT),
        reserved: 0,
        timestamp: ts
      )
    case .systemThemeChanged:
      unsafe raw.common = SerenaSDLCommonEvent(
        type: UInt32(SERENA_SDL_EVENT_SYSTEM_THEME_CHANGED),
        reserved: 0,
        timestamp: 0
      )
    case .mouseMotion(let wid, let x, let y, let ts):
      unsafe raw.motion = encodeMotion(windowID: wid, x: x, y: y, timestamp: ts)
    case .mouseButton(let wid, let btn, let down, let clicks, let x, let y, let ts):
      unsafe raw.button = encodeButton(
        windowID: wid,
        button: btn,
        down: down,
        clicks: clicks,
        x: x,
        y: y,
        timestamp: ts
      )
    case .mouseWheel(let wid, let x, let y, let flipped, let mx, let my, let ts):
      unsafe raw.wheel = encodeWheel(
        windowID: wid,
        x: x,
        y: y,
        flipped: flipped,
        mouseX: mx,
        mouseY: my,
        timestamp: ts
      )
    case .key(let wid, let scancode, let key, let mod, let down, let repeatKey, let ts):
      unsafe raw.key = encodeKey(
        windowID: wid,
        scancode: scancode,
        key: key,
        mod: mod,
        down: down,
        repeatKey: repeatKey,
        timestamp: ts
      )
    case .user(let type, let wid, let code):
      unsafe raw.user = unsafe SerenaSDLUserEvent(
        type: type,
        reserved: 0,
        timestamp: 0,
        windowID: wid,
        code: code,
        data1: nil,
        data2: nil
      )
    case .ignored(let type):
      unsafe raw.common = SerenaSDLCommonEvent(type: type, reserved: 0, timestamp: 0)
    default:
      break
    }
    return unsafe raw
  }

  private static func encodeWindowEvent(_ event: SDL3DecodedEvent) -> SerenaSDLWindowEvent? {
    switch event {
    case .windowCloseRequested(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED), wid, 0, 0, 0)
    case .windowResized(let wid, let w, let h):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED), wid, w, h, 0)
    case .windowPixelSizeChanged(let wid, let pw, let ph):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED), wid, pw, ph, 0)
    case .windowDisplayScaleChanged(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED), wid, 0, 0, 0)
    case .windowFocusGained(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED), wid, 0, 0, 0)
    case .windowFocusLost(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST), wid, 0, 0, 0)
    case .windowExposed(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_EXPOSED), wid, 0, 0, 0)
    case .windowRestored(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_RESTORED), wid, 0, 0, 0)
    case .windowShown(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_SHOWN), wid, 0, 0, 0)
    case .windowMouseEnter(let wid, let ts):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_ENTER), wid, 0, 0, ts)
    case .windowMouseLeave(let wid, let ts):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_MOUSE_LEAVE), wid, 0, 0, ts)
    default:
      return nil
    }
  }

  private static func encodeMotion(
    windowID: UInt32,
    x: Float,
    y: Float,
    timestamp: UInt64
  ) -> SerenaSDLMouseMotionEvent {
    SerenaSDLMouseMotionEvent(
      type: UInt32(SERENA_SDL_EVENT_MOUSE_MOTION),
      reserved: 0,
      timestamp: timestamp,
      windowID: windowID,
      which: 0,
      state: 0,
      x: x,
      y: y,
      xrel: 0,
      yrel: 0
    )
  }

  private static func encodeButton(
    windowID: UInt32,
    button: UInt8,
    down: Bool,
    clicks: UInt8,
    x: Float,
    y: Float,
    timestamp: UInt64
  ) -> SerenaSDLMouseButtonEvent {
    let kind = UInt32(
      down ? SERENA_SDL_EVENT_MOUSE_BUTTON_DOWN : SERENA_SDL_EVENT_MOUSE_BUTTON_UP
    )
    return SerenaSDLMouseButtonEvent(
      type: kind,
      reserved: 0,
      timestamp: timestamp,
      windowID: windowID,
      which: 0,
      button: button,
      down: down,
      clicks: clicks,
      padding: 0,
      x: x,
      y: y
    )
  }

  private static func encodeWheel(
    windowID: UInt32,
    x: Float,
    y: Float,
    flipped: Bool,
    mouseX: Float,
    mouseY: Float,
    timestamp: UInt64
  ) -> SerenaSDLMouseWheelEvent {
    let dir = UInt32(flipped ? SERENA_SDL_MOUSEWHEEL_FLIPPED : SERENA_SDL_MOUSEWHEEL_NORMAL)
    return SerenaSDLMouseWheelEvent(
      type: UInt32(SERENA_SDL_EVENT_MOUSE_WHEEL),
      reserved: 0,
      timestamp: timestamp,
      windowID: windowID,
      which: 0,
      x: x,
      y: y,
      direction: dir,
      mouse_x: mouseX,
      mouse_y: mouseY,
      integer_x: clampToInt32(x),
      integer_y: clampToInt32(y),
      reserved_tail: 0
    )
  }

  private static func encodeKey(
    windowID: UInt32,
    scancode: UInt32,
    key: UInt32,
    mod: UInt16,
    down: Bool,
    repeatKey: Bool,
    timestamp: UInt64
  ) -> SerenaSDLKeyboardEvent {
    let kind = UInt32(down ? SERENA_SDL_EVENT_KEY_DOWN : SERENA_SDL_EVENT_KEY_UP)
    return SerenaSDLKeyboardEvent(
      type: kind,
      reserved: 0,
      timestamp: timestamp,
      windowID: windowID,
      which: 0,
      scancode: scancode,
      key: key,
      mod: mod,
      raw: 0,
      down: down,
      repeat: repeatKey
    )
  }

  private static func clampToInt32(_ value: Float) -> Int32 {
    guard value.isFinite else { return 0 }
    let rounded = value.rounded()
    if rounded >= Float(Int32.max) { return Int32.max }
    if rounded <= Float(Int32.min) { return Int32.min }
    return Int32(rounded)
  }

  private static func makeWindow(
    _ type: UInt32,
    _ windowID: UInt32,
    _ data1: Int32,
    _ data2: Int32,
    _ timestamp: UInt64
  ) -> SerenaSDLWindowEvent {
    SerenaSDLWindowEvent(
      type: type,
      reserved: 0,
      timestamp: timestamp,
      windowID: windowID,
      data1: data1,
      data2: data2
    )
  }

  private static func withOptionalCString<R>(
    _ text: String?,
    _ body: (UnsafePointer<CChar>?) -> R
  ) -> R {
    guard let text else {
      return body(nil)
    }
    return text.withCString { cStr in
      unsafe body(cStr)
    }
  }
}
