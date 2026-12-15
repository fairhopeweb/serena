internal import CSDL3
private import SerenaHostSPI

extension SDL3EventCodec {
  /// Round-trips a decoded event through a real C `SerenaSDLEvent` union and back via `decode(_:)`
  /// so unit tests exercise the live C-ABI struct layout and pointer decoding end-to-end.
  static func roundTripThroughCStruct(_ event: SDL3DecodedEvent) -> SDL3DecodedEvent {
    switch event {
    case .textInput(let windowID, let text, let timestamp):
      return unsafe withOptionalCString(text) { cStr in
        var raw = unsafe SerenaSDLEvent()
        unsafe raw.text = unsafe SerenaSDLTextInputEvent(
          type: UInt32(SERENA_SDL_EVENT_TEXT_INPUT),
          reserved: 0,
          timestamp: timestamp,
          windowID: windowID,
          text: cStr
        )
        return unsafe decode(raw)
      }
    case .textEditing(let windowID, let text, let start, let length, let timestamp):
      return unsafe withOptionalCString(text) { cStr in
        var raw = unsafe SerenaSDLEvent()
        unsafe raw.edit = unsafe SerenaSDLTextEditingEvent(
          type: UInt32(SERENA_SDL_EVENT_TEXT_EDITING),
          reserved: 0,
          timestamp: timestamp,
          windowID: windowID,
          text: cStr,
          start: start,
          length: length
        )
        return unsafe decode(raw)
      }
    case .dropFile(let windowID, let path, let x, let y):
      return unsafe roundTripDropPayload(
        type: UInt32(SERENA_SDL_EVENT_DROP_FILE),
        windowID: windowID,
        payload: path,
        x: x,
        y: y
      )
    case .dropText(let windowID, let text, let x, let y):
      return unsafe roundTripDropPayload(
        type: UInt32(SERENA_SDL_EVENT_DROP_TEXT),
        windowID: windowID,
        payload: text,
        x: x,
        y: y
      )
    default:
      guard let raw = unsafe encodeScalarEvent(event) else {
        return .ignored(type: 0)
      }
      return unsafe decode(raw)
    }
  }

  /// Encodes pointer-free scalar events into a C `SerenaSDLEvent` union suitable for
  /// `SDL_PushEvent`. Returns `nil` for pointer-bearing events (`textInput`, `textEditing`,
  /// `dropFile`, `dropText`) so callers never push dangling C string pointers into SDL's queue.
  @unsafe
  static func encodeScalarEvent(_ event: SDL3DecodedEvent) -> SerenaSDLEvent? {
    var raw = unsafe SerenaSDLEvent()
    if let windowEvent = encodeWindowEvent(event) {
      unsafe raw.window = windowEvent
      return unsafe raw
    }
    switch event {
    case .quit, .appWillEnterBackground, .appDidEnterForeground, .systemThemeChanged,
      .clipboardUpdate, .ignored:
      unsafe raw.common = encodeCommonScalar(event)
    case .mouseMotion(let wid, let x, let y, let ts):
      unsafe raw.motion = encodeMotion(windowID: wid, x: x, y: y, timestamp: ts)
    case .mouseButton(let wid, let btn, let down, let clicks, let x, let y, let ts):
      unsafe raw.button = encodeButton(
        windowID: wid, button: btn, down: down, clicks: clicks, x: x, y: y, timestamp: ts
      )
    case .pinch(let wid, let phase, let scale, let ts):
      let type =
        switch phase {
        case .began: SERENA_SDL_EVENT_PINCH_BEGIN
        case .changed: SERENA_SDL_EVENT_PINCH_UPDATE
        case .ended, .cancelled: SERENA_SDL_EVENT_PINCH_END
        }
      unsafe raw.pinch = SerenaSDLPinchFingerEvent(
        type: UInt32(type), reserved: 0, timestamp: ts, scale: scale, windowID: wid
      )
    case .mouseWheel(let wid, let x, let y, let flipped, let mx, let my, let ts):
      unsafe raw.wheel = encodeWheel(
        windowID: wid, x: x, y: y, flipped: flipped, mouseX: mx, mouseY: my, timestamp: ts
      )
    case .finger(let wid, let touchID, let fingerID, let phase, let ts):
      unsafe raw.tfinger = encodeFinger(
        windowID: wid, touchID: touchID, fingerID: fingerID, phase: phase, timestamp: ts
      )
    case .key(let wid, let scancode, let key, let mod, let down, let repeatKey, let ts):
      unsafe raw.key = encodeKey(
        windowID: wid, scancode: scancode, key: key, mod: mod, down: down, repeatKey: repeatKey,
        timestamp: ts
      )
    case .dropBegin(let wid):
      unsafe raw.drop = unsafe makeDrop(UInt32(SERENA_SDL_EVENT_DROP_BEGIN), wid, 0.0, 0.0)
    case .dropPosition(let wid, let x, let y):
      unsafe raw.drop = unsafe makeDrop(UInt32(SERENA_SDL_EVENT_DROP_POSITION), wid, x, y)
    case .dropComplete(let wid):
      unsafe raw.drop = unsafe makeDrop(UInt32(SERENA_SDL_EVENT_DROP_COMPLETE), wid, 0.0, 0.0)
    case .user(let type, let wid, let code):
      unsafe raw.user = unsafe SerenaSDLUserEvent(
        type: type, reserved: 0, timestamp: 0, windowID: wid, code: code, data1: nil, data2: nil
      )
    case .textInput, .textEditing, .dropFile, .dropText:
      return nil
    default:
      return nil
    }
    return unsafe raw
  }

  private static func encodeCommonScalar(_ event: SDL3DecodedEvent) -> SerenaSDLCommonEvent {
    switch event {
    case .quit(let ts):
      return makeCommon(UInt32(SERENA_SDL_EVENT_QUIT), timestamp: ts)
    case .appWillEnterBackground:
      return makeCommon(Self.sdlEventWillEnterBackground)
    case .appDidEnterForeground:
      return makeCommon(Self.sdlEventDidEnterForeground)
    case .systemThemeChanged:
      return makeCommon(UInt32(SERENA_SDL_EVENT_SYSTEM_THEME_CHANGED))
    case .clipboardUpdate:
      return makeCommon(UInt32(SERENA_SDL_EVENT_CLIPBOARD_UPDATE))
    case .ignored(let type):
      return makeCommon(type)
    default:
      return makeCommon(0)
    }
  }

  private static func makeCommon(_ type: UInt32, timestamp: UInt64 = 0) -> SerenaSDLCommonEvent {
    SerenaSDLCommonEvent(type: type, reserved: 0, timestamp: timestamp)
  }

  private static func encodeWindowEvent(_ event: SDL3DecodedEvent) -> SerenaSDLWindowEvent? {
    switch event {
    case .windowCloseRequested(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED), wid, 0, 0, 0)
    case .windowResized(let wid, let w, let h):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED), wid, w, h, 0)
    case .windowPixelSizeChanged(let wid, let pw, let ph):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED), wid, pw, ph, 0)
    case .metalViewResized(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_METAL_VIEW_RESIZED), wid, 0, 0, 0)
    case .windowDisplayScaleChanged(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED), wid, 0, 0, 0)
    case .windowFocusGained(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED), wid, 0, 0, 0)
    case .windowFocusLost(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST), wid, 0, 0, 0)
    case .windowMinimized(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_MINIMIZED), wid, 0, 0, 0)
    case .windowHidden(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_HIDDEN), wid, 0, 0, 0)
    case .windowOccluded(let wid):
      return makeWindow(UInt32(SERENA_SDL_EVENT_WINDOW_OCCLUDED), wid, 0, 0, 0)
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
}

extension SDL3EventCodec {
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

  private static func encodeFinger(
    windowID: UInt32,
    touchID: UInt64,
    fingerID: UInt64,
    phase: SDL3FingerPhase,
    timestamp: UInt64
  ) -> SerenaSDLTouchFingerEvent {
    let kind: UInt32
    switch phase {
    case .down:
      kind = UInt32(SERENA_SDL_EVENT_FINGER_DOWN)
    case .up:
      kind = UInt32(SERENA_SDL_EVENT_FINGER_UP)
    case .canceled:
      kind = UInt32(SERENA_SDL_EVENT_FINGER_CANCELED)
    }
    return SerenaSDLTouchFingerEvent(
      type: kind,
      reserved: 0,
      timestamp: timestamp,
      touchID: touchID,
      fingerID: fingerID,
      x: 0.0,
      y: 0.0,
      dx: 0.0,
      dy: 0.0,
      pressure: 0.0,
      windowID: windowID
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

  @unsafe
  private static func roundTripDropPayload(
    type: UInt32,
    windowID: UInt32,
    payload: String?,
    x: Float,
    y: Float
  ) -> SDL3DecodedEvent {
    unsafe withOptionalCString(payload) { cStr in
      var raw = unsafe SerenaSDLEvent()
      unsafe raw.drop = unsafe SerenaSDLDropEvent(
        type: type,
        reserved: 0,
        timestamp: 0,
        windowID: windowID,
        x: x,
        y: y,
        source: nil,
        data: cStr
      )
      return unsafe decode(raw)
    }
  }

  @unsafe
  private static func makeDrop(
    _ type: UInt32,
    _ windowID: UInt32,
    _ x: Float,
    _ y: Float
  ) -> SerenaSDLDropEvent {
    unsafe SerenaSDLDropEvent(
      type: type,
      reserved: 0,
      timestamp: 0,
      windowID: windowID,
      x: x,
      y: y,
      source: nil,
      data: nil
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
