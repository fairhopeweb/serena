internal import CSDL3
internal import SerenaHostSPI

/// Lifecycle phase of an SDL3 trackpad or touch finger contact event.
internal enum SDL3FingerPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case down = 0
  case up = 1
  case canceled = 2
}

/// Pure-Swift, `Sendable`, memory-safe value representation decoded immediately from a C
/// `SerenaSDLEvent` union (copying any temporary SDL event `const char *` strings before the
/// next `SDL_PollEvent` / `SDL_PumpEvents` call can invalidate SDL's event string arena).
internal enum SDL3DecodedEvent: Sendable, Equatable {
  case quit(timestampNS: UInt64 = 0)
  case appWillEnterBackground
  case appDidEnterForeground
  case systemThemeChanged
  case clipboardUpdate
  case windowCloseRequested(windowID: UInt32 = 1)
  case windowResized(windowID: UInt32 = 1, width: Int32, height: Int32)
  case windowPixelSizeChanged(windowID: UInt32 = 1, pixelWidth: Int32, pixelHeight: Int32)
  case metalViewResized(windowID: UInt32 = 1)
  case windowDisplayScaleChanged(windowID: UInt32 = 1)
  case windowFocusGained(windowID: UInt32 = 1)
  case windowFocusLost(windowID: UInt32 = 1)
  case windowMinimized(windowID: UInt32 = 1)
  case windowHidden(windowID: UInt32 = 1)
  case windowOccluded(windowID: UInt32 = 1)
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
  case pinch(windowID: UInt32, phase: GestureInputPhase, scale: Float, timestampNS: UInt64)
  case mouseWheel(
    windowID: UInt32 = 1,
    x: Float,
    y: Float,
    flipped: Bool = false,
    mouseX: Float,
    mouseY: Float,
    timestampNS: UInt64 = 0
  )
  case finger(
    windowID: UInt32 = 1,
    touchID: UInt64,
    fingerID: UInt64,
    phase: SDL3FingerPhase,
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
  case textInput(windowID: UInt32 = 1, text: String?, timestampNS: UInt64 = 0)
  case textEditing(
    windowID: UInt32 = 1, text: String?, start: Int32, length: Int32, timestampNS: UInt64 = 0
  )
  case dropBegin(windowID: UInt32 = 1)
  case dropFile(windowID: UInt32 = 1, path: String?, x: Float = 0.0, y: Float = 0.0)
  case dropText(windowID: UInt32 = 1, text: String?, x: Float = 0.0, y: Float = 0.0)
  case dropPosition(windowID: UInt32 = 1, x: Float, y: Float)
  case dropComplete(windowID: UInt32 = 1)
  case user(type: UInt32, windowID: UInt32 = 1, code: Int32 = 0)
  case ignored(type: UInt32)
}

internal typealias SDL3SyntheticEvent = SDL3DecodedEvent

/// `@safe` leaf isolating all `unsafe` `SerenaSDLEvent` C-union field reads and writes.
@safe
internal enum SDL3EventCodec {
  internal static let sdlEventWillEnterBackground: UInt32 = 0x103
  internal static let sdlEventDidEnterForeground: UInt32 = 0x106

  @unsafe
  static func decode(_ raw: SerenaSDLEvent) -> SDL3DecodedEvent {
    let eventType = unsafe raw.type
    switch eventType {
    case UInt32(SERENA_SDL_EVENT_QUIT):
      return .quit(timestampNS: unsafe raw.common.timestamp)
    case Self.sdlEventWillEnterBackground:
      return .appWillEnterBackground
    case Self.sdlEventDidEnterForeground:
      return .appDidEnterForeground
    case UInt32(SERENA_SDL_EVENT_SYSTEM_THEME_CHANGED):
      return .systemThemeChanged
    case UInt32(SERENA_SDL_EVENT_CLIPBOARD_UPDATE):
      return .clipboardUpdate
    case UInt32(SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED),
      UInt32(SERENA_SDL_EVENT_WINDOW_RESIZED),
      UInt32(SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED),
      UInt32(SERENA_SDL_EVENT_WINDOW_METAL_VIEW_RESIZED),
      UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED),
      UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED),
      UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST),
      UInt32(SERENA_SDL_EVENT_WINDOW_MINIMIZED),
      UInt32(SERENA_SDL_EVENT_WINDOW_HIDDEN),
      UInt32(SERENA_SDL_EVENT_WINDOW_OCCLUDED),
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
    case UInt32(SERENA_SDL_EVENT_PINCH_BEGIN), UInt32(SERENA_SDL_EVENT_PINCH_UPDATE),
      UInt32(SERENA_SDL_EVENT_PINCH_END):
      let pinch = unsafe raw.pinch
      let phase: GestureInputPhase =
        switch eventType {
        case UInt32(SERENA_SDL_EVENT_PINCH_BEGIN): .began
        case UInt32(SERENA_SDL_EVENT_PINCH_END): .ended
        default: .changed
        }
      return .pinch(
        windowID: pinch.windowID, phase: phase, scale: pinch.scale, timestampNS: pinch.timestamp
      )
    case UInt32(SERENA_SDL_EVENT_MOUSE_WHEEL):
      return decodeMouseWheel(unsafe raw.wheel)
    case UInt32(SERENA_SDL_EVENT_FINGER_DOWN),
      UInt32(SERENA_SDL_EVENT_FINGER_UP),
      UInt32(SERENA_SDL_EVENT_FINGER_CANCELED):
      return decodeFinger(unsafe raw.tfinger, eventType: eventType)
    case UInt32(SERENA_SDL_EVENT_KEY_DOWN), UInt32(SERENA_SDL_EVENT_KEY_UP):
      return decodeKey(unsafe raw.key, eventType: eventType)
    case UInt32(SERENA_SDL_EVENT_TEXT_INPUT):
      let t = unsafe raw.text
      return unsafe .textInput(
        windowID: t.windowID, text: decodeOptionalCString(t.text), timestampNS: t.timestamp
      )
    case UInt32(SERENA_SDL_EVENT_TEXT_EDITING):
      let e = unsafe raw.edit
      return unsafe .textEditing(
        windowID: e.windowID, text: decodeOptionalCString(e.text),
        start: e.start, length: e.length, timestampNS: e.timestamp
      )
    case UInt32(SERENA_SDL_EVENT_DROP_BEGIN),
      UInt32(SERENA_SDL_EVENT_DROP_FILE),
      UInt32(SERENA_SDL_EVENT_DROP_TEXT),
      UInt32(SERENA_SDL_EVENT_DROP_POSITION),
      UInt32(SERENA_SDL_EVENT_DROP_COMPLETE):
      return unsafe decodeDrop(unsafe raw.drop)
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

  private static func decodeFinger(
    _ f: SerenaSDLTouchFingerEvent,
    eventType: UInt32
  ) -> SDL3DecodedEvent {
    let phase: SDL3FingerPhase
    switch eventType {
    case UInt32(SERENA_SDL_EVENT_FINGER_DOWN):
      phase = .down
    case UInt32(SERENA_SDL_EVENT_FINGER_CANCELED):
      phase = .canceled
    default:
      phase = .up
    }
    return .finger(
      windowID: f.windowID,
      touchID: f.touchID,
      fingerID: f.fingerID,
      phase: phase,
      timestampNS: f.timestamp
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
    case UInt32(SERENA_SDL_EVENT_WINDOW_METAL_VIEW_RESIZED):
      return .metalViewResized(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED):
      return .windowDisplayScaleChanged(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED):
      return .windowFocusGained(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_FOCUS_LOST):
      return .windowFocusLost(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_MINIMIZED):
      return .windowMinimized(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_HIDDEN):
      return .windowHidden(windowID: w.windowID)
    case UInt32(SERENA_SDL_EVENT_WINDOW_OCCLUDED):
      return .windowOccluded(windowID: w.windowID)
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
  private static func decodeDrop(_ d: SerenaSDLDropEvent) -> SDL3DecodedEvent {
    switch unsafe d.type {
    case UInt32(SERENA_SDL_EVENT_DROP_BEGIN):
      return unsafe .dropBegin(windowID: d.windowID)
    case UInt32(SERENA_SDL_EVENT_DROP_FILE):
      return unsafe .dropFile(
        windowID: d.windowID,
        path: decodeOptionalCString(d.data),
        x: d.x,
        y: d.y
      )
    case UInt32(SERENA_SDL_EVENT_DROP_TEXT):
      return unsafe .dropText(
        windowID: d.windowID,
        text: decodeOptionalCString(d.data),
        x: d.x,
        y: d.y
      )
    case UInt32(SERENA_SDL_EVENT_DROP_POSITION):
      return unsafe .dropPosition(windowID: d.windowID, x: d.x, y: d.y)
    case UInt32(SERENA_SDL_EVENT_DROP_COMPLETE):
      return unsafe .dropComplete(windowID: d.windowID)
    default:
      return unsafe .ignored(type: d.type)
    }
  }

  @unsafe
  private static func decodeOptionalCString(_ ptr: UnsafePointer<CChar>?) -> String? {
    guard let ptr = unsafe ptr else { return nil }
    return unsafe String(cString: ptr)
  }
}
