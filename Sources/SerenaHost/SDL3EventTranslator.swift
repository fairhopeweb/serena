/// Pure query callbacks injected into `SDL3EventTranslator` for SDL3 events that require
/// follow-up window or OS state inspection (display scale, system theme, logical window size).
internal struct SDL3WindowEventQueries: Sendable {
  let queryDisplayScale: @Sendable () -> Float?
  let querySystemTheme: @Sendable () -> Int32?
  let queryWindowSize: @Sendable () -> (width: Int32, height: Int32)?

  static let none = Self(
    queryDisplayScale: { nil },
    querySystemTheme: { nil },
    queryWindowSize: { nil }
  )
}

/// Output of translating a single decoded SDL3 event.
internal struct SDL3TranslationResult: Sendable, Equatable {
  var events: [HostEvent]
  var needsRedraw: Bool
  var wasWakeEvent: Bool

  static let empty = Self(events: [], needsRedraw: false, wasWakeEvent: false)
}

/// Pure, stateful translator converting decoded SDL3 events into portable `HostEvent`s.
///
/// Tracks `lastPointerPosition`, `activeWindowID`, `scaleFactor`, `pressedModifiers`,
/// `wakeEventType`, and `isTextInputActive` (suppressing duplicate character-producing `KEY_DOWN`
/// events while SDL text input is active so `SerenaAppHost` does not double-type characters).
internal struct SDL3EventTranslator: Sendable {
  static let defaultScrollLinePixels: Float = 32.0

  var activeWindowID: UInt32
  var logicalWidth: Float
  var logicalHeight: Float
  var scaleFactor: Float
  var lastPointerPosition: SIMD2<Float>
  var pressedModifiers: KeyModifiers
  var wakeEventType: UInt32
  var isTextInputActive: Bool
  var scrollLinePixels: Float
  internal var suppressedTextScancodes: Set<UInt32>

  init(
    activeWindowID: UInt32 = 0,
    logicalWidth: Float = 800.0,
    logicalHeight: Float = 600.0,
    scaleFactor: Float = 1.0,
    wakeEventType: UInt32 = 0,
    scrollLinePixels: Float = Self.defaultScrollLinePixels
  ) {
    self.activeWindowID = activeWindowID
    self.logicalWidth = logicalWidth.isFinite ? max(logicalWidth, 0.0) : 0.0
    self.logicalHeight = logicalHeight.isFinite ? max(logicalHeight, 0.0) : 0.0
    self.scaleFactor = WindowConfig.sanitizeScale(scaleFactor)
    self.lastPointerPosition = .zero
    self.pressedModifiers = []
    self.wakeEventType = wakeEventType
    self.isTextInputActive = false
    self.scrollLinePixels =
      (scrollLinePixels.isFinite && scrollLinePixels > 0.0)
      ? scrollLinePixels : Self.defaultScrollLinePixels
    self.suppressedTextScancodes = []
  }

  mutating func setTextInputActive(_ active: Bool) {
    isTextInputActive = active
    if !active {
      suppressedTextScancodes.removeAll(keepingCapacity: true)
    }
  }

  /// Round-trips `synthetic` through a real C `SerenaSDLEvent` union before translating.
  mutating func translateSynthetic(
    _ synthetic: SDL3SyntheticEvent,
    queries: SDL3WindowEventQueries = .none
  ) -> SDL3TranslationResult {
    let decoded = SDL3EventCodec.roundTripThroughCStruct(synthetic)
    return translate(decoded, queries: queries)
  }

  mutating func translate(
    _ event: SDL3DecodedEvent,
    queries: SDL3WindowEventQueries = .none
  ) -> SDL3TranslationResult {
    switch event {
    case .user(let type, _, _):
      if wakeEventType != 0 && type == wakeEventType {
        return SDL3TranslationResult(events: [], needsRedraw: false, wasWakeEvent: true)
      }
      return .empty
    case .quit:
      return SDL3TranslationResult(
        events: [.closeRequested],
        needsRedraw: false,
        wasWakeEvent: false
      )
    case .systemThemeChanged:
      return translateSystemTheme(queries: queries)
    case .windowCloseRequested(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return SDL3TranslationResult(
        events: [.closeRequested],
        needsRedraw: false,
        wasWakeEvent: false
      )
    case .windowResized(let windowID, let width, let height):
      return translateResized(windowID: windowID, width: width, height: height)
    case .windowPixelSizeChanged(let windowID, let pixelWidth, let pixelHeight):
      return translatePixelSizeChanged(
        windowID: windowID,
        pixelWidth: pixelWidth,
        pixelHeight: pixelHeight,
        queries: queries
      )
    case .windowDisplayScaleChanged(let windowID):
      return translateDisplayScaleChanged(windowID: windowID, queries: queries)
    case .windowFocusGained(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return SDL3TranslationResult(
        events: [.focusChange(true)],
        needsRedraw: false,
        wasWakeEvent: false
      )
    case .windowFocusLost(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      pressedModifiers = []
      suppressedTextScancodes.removeAll(keepingCapacity: true)
      return SDL3TranslationResult(
        events: [.focusChange(false)],
        needsRedraw: false,
        wasWakeEvent: false
      )
    case .windowExposed(let windowID),
      .windowRestored(let windowID),
      .windowShown(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return SDL3TranslationResult(events: [], needsRedraw: true, wasWakeEvent: false)
    case .windowMouseEnter(let windowID, let ts):
      return translateMouseCrossing(windowID: windowID, phase: .entered, timestampNS: ts)
    case .windowMouseLeave(let windowID, let ts):
      return translateMouseCrossing(windowID: windowID, phase: .exited, timestampNS: ts)
    case .mouseMotion(let windowID, let x, let y, let ts):
      return translateMouseMotion(windowID: windowID, x: x, y: y, timestampNS: ts)
    case .mouseButton(let windowID, let button, let down, let clicks, let x, let y, let ts):
      return translateMouseButton(
        windowID: windowID,
        button: button,
        down: down,
        clicks: clicks,
        x: x,
        y: y,
        timestampNS: ts
      )
    case .mouseWheel(let windowID, let x, let y, _, let mx, let my, let ts):
      return translateMouseWheel(
        windowID: windowID,
        x: x,
        y: y,
        mouseX: mx,
        mouseY: my,
        timestampNS: ts
      )
    case .key(let windowID, let scancode, let key, let mod, let down, let repeatKey, let ts):
      return translateKey(
        windowID: windowID,
        scancode: scancode,
        key: key,
        mod: mod,
        down: down,
        repeatKey: repeatKey,
        timestampNS: ts
      )
    case .textInput(let windowID, let text):
      return translateTextInput(windowID: windowID, text: text)
    case .textEditing(let windowID, let text, let start, let length):
      return translateTextEditing(windowID: windowID, text: text, start: start, length: length)
    case .ignored:
      return .empty
    }
  }

  // MARK: - Window & System Translation

  internal func matchesWindow(_ windowID: UInt32) -> Bool {
    activeWindowID == 0 || windowID == 0 || windowID == activeWindowID
  }

  private mutating func translateResized(
    windowID: UInt32,
    width: Int32,
    height: Int32
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let w = Float(max(width, 0))
    let h = Float(max(height, 0))
    logicalWidth = w
    logicalHeight = h
    return SDL3TranslationResult(
      events: [.resize(width: w, height: h)],
      needsRedraw: w > 0.0 && h > 0.0,
      wasWakeEvent: false
    )
  }

  private mutating func translatePixelSizeChanged(
    windowID: UInt32,
    pixelWidth: Int32,
    pixelHeight: Int32,
    queries: SDL3WindowEventQueries
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    var emitted: [HostEvent] = []
    if let queried = queries.queryWindowSize() {
      let qW = Float(max(queried.width, 0))
      let qH = Float(max(queried.height, 0))
      if abs(qW - logicalWidth) > 0.001 || abs(qH - logicalHeight) > 0.001 {
        logicalWidth = qW
        logicalHeight = qH
        emitted.append(.resize(width: qW, height: qH))
      }
    }
    guard pixelWidth > 0 && pixelHeight > 0 else {
      return SDL3TranslationResult(events: emitted, needsRedraw: false, wasWakeEvent: false)
    }
    if let queriedScale = queries.queryDisplayScale(), queriedScale.isFinite, queriedScale > 0.0 {
      let nextScale = WindowConfig.sanitizeScale(queriedScale)
      if abs(nextScale - scaleFactor) > 0.001 {
        scaleFactor = nextScale
        emitted.append(.scaleChange(nextScale))
      }
    } else if logicalWidth > 0.0 {
      let pxW = Float(pixelWidth)
      let expectedPx = (logicalWidth * scaleFactor).rounded()
      let derived = WindowConfig.sanitizeScale(pxW / logicalWidth)
      if abs(pxW - expectedPx) > 1.0 && abs(derived - scaleFactor) > 0.01 {
        scaleFactor = derived
        emitted.append(.scaleChange(derived))
      }
    }
    return SDL3TranslationResult(events: emitted, needsRedraw: true, wasWakeEvent: false)
  }

  private mutating func translateDisplayScaleChanged(
    windowID: UInt32,
    queries: SDL3WindowEventQueries
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    guard let queried = queries.queryDisplayScale(), queried.isFinite, queried > 0.0 else {
      return SDL3TranslationResult(events: [], needsRedraw: true, wasWakeEvent: false)
    }
    let nextScale = WindowConfig.sanitizeScale(queried)
    if abs(nextScale - scaleFactor) > 0.001 {
      scaleFactor = nextScale
      return SDL3TranslationResult(
        events: [.scaleChange(nextScale)],
        needsRedraw: true,
        wasWakeEvent: false
      )
    }
    return SDL3TranslationResult(events: [], needsRedraw: true, wasWakeEvent: false)
  }

  private func translateSystemTheme(queries: SDL3WindowEventQueries) -> SDL3TranslationResult {
    guard let rawTheme = queries.querySystemTheme(), let theme = Self.mapTheme(rawTheme) else {
      return .empty
    }
    return SDL3TranslationResult(
      events: [.themeChange(theme)],
      needsRedraw: true,
      wasWakeEvent: false
    )
  }
}

extension SDL3EventTranslator {
  // MARK: - Pointer & Scroll Translation

  internal func translateMouseCrossing(
    windowID: UInt32,
    phase: PointerPhase,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pointer = PointerEvent(
      position: lastPointerPosition,
      phase: phase,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseMotion(
    windowID: UInt32,
    x: Float,
    y: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pos = SIMD2(Self.sanitizeCoord(x), Self.sanitizeCoord(y))
    lastPointerPosition = pos
    let pointer = PointerEvent(
      position: pos,
      button: nil,
      phase: .moved,
      clickCount: 0,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseButton(
    windowID: UInt32,
    button: UInt8,
    down: Bool,
    clicks: UInt8,
    x: Float,
    y: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pos = SIMD2(Self.sanitizeCoord(x), Self.sanitizeCoord(y))
    lastPointerPosition = pos
    let pointer = PointerEvent(
      position: pos,
      button: Self.mapMouseButton(button),
      phase: down ? .down : .up,
      clickCount: Int(clicks),
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.pointer(pointer)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }

  internal mutating func translateMouseWheel(
    windowID: UInt32,
    x: Float,
    y: Float,
    mouseX: Float,
    mouseY: Float,
    timestampNS: UInt64
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let pos: SIMD2<Float>
    if mouseX.isFinite && mouseY.isFinite {
      pos = SIMD2(mouseX, mouseY)
      lastPointerPosition = pos
    } else {
      pos = lastPointerPosition
    }
    // SDL3 wheel deltas already incorporate OS natural scrolling when direction == FLIPPED.
    let rawX = Self.sanitizeCoord(x)
    let rawY = Self.sanitizeCoord(y)
    let delta = SIMD2(rawX * scrollLinePixels, -rawY * scrollLinePixels)
    let isFractional = (rawX.rounded() != rawX) || (rawY.rounded() != rawY)
    let scroll = ScrollEvent(
      position: pos,
      delta: delta,
      phase: isFractional ? .changed : .discrete,
      isPrecise: isFractional,
      modifiers: pressedModifiers,
      timestamp: Self.nanosecondsToSeconds(timestampNS)
    )
    return SDL3TranslationResult(
      events: [.scroll(scroll)],
      needsRedraw: false,
      wasWakeEvent: false
    )
  }
}
