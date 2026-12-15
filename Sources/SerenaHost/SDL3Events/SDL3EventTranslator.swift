internal import SerenaCore
internal import SerenaHostSPI

/// Pure query callbacks injected into `SDL3EventTranslator` for SDL3 events that require
/// follow-up window or OS state inspection (display scale, system theme, logical/pixel size).
internal struct SDL3WindowEventQueries: Sendable {
  let queryDisplayScale: @Sendable () -> Float?
  let querySystemTheme: @Sendable () -> Int32?
  let queryWindowSize: @Sendable () -> (width: Int32, height: Int32)?
  let queryWindowPixelSize: @Sendable () -> (width: Int32, height: Int32)?

  init(
    queryDisplayScale: @escaping @Sendable () -> Float? = { nil },
    querySystemTheme: @escaping @Sendable () -> Int32? = { nil },
    queryWindowSize: @escaping @Sendable () -> (width: Int32, height: Int32)? = { nil },
    queryWindowPixelSize: @escaping @Sendable () -> (width: Int32, height: Int32)? = { nil }
  ) {
    self.queryDisplayScale = queryDisplayScale
    self.querySystemTheme = querySystemTheme
    self.queryWindowSize = queryWindowSize
    self.queryWindowPixelSize = queryWindowPixelSize
  }

  static let none = Self()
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
/// Tracks per-window modifiers, pointer contacts, drag batches and text-input ownership.
internal struct SDL3EventTranslator: Sendable {
  static let defaultScrollLinePixels: Float = 32.0
  static let defaultPreciseScrollPixels: Float = 10.0
  static let preciseGestureWindowNS: UInt64 = 250_000_000
  static let staleTouchFingerTimeoutNS: UInt64 = 2_000_000_000
  static let maxTrackedTouchFingers = 16
  static let maxDropPathCount = 1_024
  static let maxDropTextBytes = 1_048_576

  var activeWindowID: UInt32
  var logicalWidth: Float
  var logicalHeight: Float
  var scaleFactor: Float
  var lastPointerPosition: SIMD2<Float>
  var pressedModifiers: KeyModifiers
  var wakeEventType: UInt32
  var isTextInputActive: Bool
  var preedit = StateMachineRunner<SDL3PreeditMachine>(initialState: .idle)
  private var lastTextInputStop: (timestamp: UInt64, hadPreedit: Bool)?
  var scrollLinePixels: Float
  var preciseScrollPixels: Float
  let hasNativeMacScrollMonitor: Bool
  var wheelVelocity = ScrollVelocitySampler()
  var scrollState = SDL3ScrollMachine.State()
  private var dropState = DragDropMachine.State()
  var nativeMacDropBridgeActive = false

  var lastPreciseWheelTimestampNS: UInt64 { scrollState.lastPreciseNS ?? 0 }
  var activeTouchFingers: [TouchFingerKey: UInt64] { scrollState.fingers }
  var isTwoFingerTrackpadContact: Bool { scrollState.hasContact }
  var isDropBatchActive: Bool { dropState.hovering }

  internal var scenePhaseState: ScenePhaseMachine.State
  internal var scenePhaseSequence: AttemptSequence

  init(
    activeWindowID: UInt32 = 0,
    logicalWidth: Float = 800.0,
    logicalHeight: Float = 600.0,
    scaleFactor: Float = 1.0,
    wakeEventType: UInt32 = 0,
    scrollLinePixels: Float = Self.defaultScrollLinePixels,
    preciseScrollPixels: Float = Self.defaultPreciseScrollPixels,
    hasNativeMacScrollMonitor: Bool = false,
    initialFocused: Bool = true,
    initialVisible: Bool = true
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
    self.preciseScrollPixels =
      (preciseScrollPixels.isFinite && preciseScrollPixels > 0.0)
      ? preciseScrollPixels : Self.defaultPreciseScrollPixels
    self.hasNativeMacScrollMonitor = hasNativeMacScrollMonitor
    self.scenePhaseState = ScenePhaseMachine.State(
      focused: initialFocused,
      visible: initialVisible
    )
    self.scenePhaseSequence = AttemptSequence()
  }

  mutating func setTextInputActive(_ active: Bool, stoppedAtNS: UInt64? = nil) {
    isTextInputActive = active
    if !active {
      if let stoppedAtNS { lastTextInputStop = (stoppedAtNS, preedit.state != .idle) }
      preedit.send(.reset)
    }
  }

  private func acceptsTextInput(at timestamp: UInt64) -> Bool {
    isTextInputActive && (lastTextInputStop.map { timestamp > $0.timestamp } ?? true)
  }

  func staleTextInputStop(at timestamp: UInt64) -> Bool? {
    guard let stop = lastTextInputStop, timestamp <= stop.timestamp else { return nil }
    return stop.hadPreedit
  }

  mutating func resetDropBatch() {
    dropState = .init()
  }

  private mutating func translateClose() -> SDL3TranslationResult {
    scrollState = .init()
    resetDropBatch()
    return SDL3TranslationResult(events: [.closeRequested], needsRedraw: false, wasWakeEvent: false)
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
    case .user(let type, let windowID, _):
      guard matchesWindow(windowID) else { return .empty }
      if wakeEventType != 0 && type == wakeEventType {
        return SDL3TranslationResult(events: [], needsRedraw: false, wasWakeEvent: true)
      }
      return .empty
    case .quit:
      return translateClose()
    case .appWillEnterBackground:
      return translateScenePhaseSignal(.appBackgroundedChanged(true), needsRedraw: false)
    case .appDidEnterForeground:
      return translateScenePhaseSignal(.appBackgroundedChanged(false), needsRedraw: true)
    case .systemThemeChanged:
      return translateSystemTheme(queries: queries)
    case .clipboardUpdate, .ignored:
      return .empty
    case .windowCloseRequested,
      .windowResized,
      .windowPixelSizeChanged,
      .metalViewResized,
      .windowDisplayScaleChanged,
      .windowFocusGained,
      .windowFocusLost,
      .windowMinimized,
      .windowHidden,
      .windowOccluded,
      .windowExposed,
      .windowRestored,
      .windowShown,
      .windowMouseEnter,
      .windowMouseLeave:
      return translateWindowEvent(event, queries: queries)
    case .mouseMotion,
      .mouseButton,
      .mouseWheel, .pinch,
      .finger,
      .key,
      .textInput,
      .textEditing,
      .dropBegin,
      .dropFile,
      .dropText,
      .dropPosition,
      .dropComplete:
      return translateInputOrDropEvent(event)
    }
  }

  private mutating func translateInputOrDropEvent(
    _ event: SDL3DecodedEvent
  ) -> SDL3TranslationResult {
    switch event {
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
    case .pinch(let windowID, let phase, let scale, _):
      guard matchesWindow(windowID), !hasNativeMacScrollMonitor else { return .empty }
      let magnify = MagnifyEvent(
        delta: phase == .changed ? scale - 1 : 0, position: lastPointerPosition, phase: phase
      )
      return SDL3TranslationResult(
        events: [.magnify(magnify)], needsRedraw: false, wasWakeEvent: false)
    case .mouseWheel(let windowID, let x, let y, let flipped, let mx, let my, let ts):
      return translateMouseWheel(
        windowID: windowID,
        x: x,
        y: y,
        flipped: flipped, mouseX: mx,
        mouseY: my,
        timestampNS: ts
      )
    case .finger(let windowID, let touchID, let fingerID, let phase, let ts):
      return translateFinger(
        windowID: windowID,
        touchID: touchID,
        fingerID: fingerID,
        phase: phase,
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
    case .textInput(let windowID, let text, let timestamp):
      guard acceptsTextInput(at: timestamp) else { return .empty }
      return translateTextInput(windowID: windowID, text: text)
    case .textEditing(let windowID, let text, let start, let length, let timestamp):
      guard acceptsTextInput(at: timestamp) else { return .empty }
      return translateTextEditing(windowID: windowID, text: text, start: start, length: length)
    case .dropBegin(let id):
      return translateDrop(.begin, windowID: id)
    case .dropFile(let id, let path, let x, let y):
      return translateDrop(.file(path, SIMD2(x, y)), windowID: id)
    case .dropText(let id, let text, let x, let y):
      return translateDrop(.text(text, SIMD2(x, y)), windowID: id)
    case .dropPosition(let id, let x, let y):
      return translateDrop(.position(SIMD2(x, y)), windowID: id)
    case .dropComplete(let id):
      return translateDrop(.complete, windowID: id)
    default:
      return .empty
    }
  }

  private mutating func translateDrop(
    _ event: DragDropMachine.Event, windowID: UInt32
  ) -> SDL3TranslationResult {
    guard !nativeMacDropBridgeActive, matchesWindow(windowID) else { return .empty }
    var result = SDL3TranslationResult.empty
    DragDropMachine.step(state: &dropState, event: event).forEachEffect {
      result.events.append($0)
    }
    return result
  }

  internal func matchesWindow(_ windowID: UInt32) -> Bool {
    activeWindowID == 0 || windowID == 0 || windowID == activeWindowID
  }

  private mutating func translateWindowEvent(
    _ event: SDL3DecodedEvent,
    queries: SDL3WindowEventQueries
  ) -> SDL3TranslationResult {
    switch event {
    case .windowCloseRequested(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateClose()
    case .windowResized(let windowID, let width, let height):
      return translateResized(windowID: windowID, width: width, height: height)
    case .windowPixelSizeChanged(let windowID, let pixelWidth, let pixelHeight):
      return translatePixelSizeChanged(
        windowID: windowID,
        pixelWidth: pixelWidth,
        pixelHeight: pixelHeight,
        queries: queries
      )
    case .metalViewResized(let windowID):
      return translateMetalViewResized(windowID: windowID, queries: queries)
    case .windowDisplayScaleChanged(let windowID):
      return translateDisplayScaleChanged(windowID: windowID, queries: queries)
    case .windowFocusGained(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      var events: [HostEvent] = [.focusChange(true)]
      appendScenePhaseTransition(.focusChanged(true), to: &events)
      return SDL3TranslationResult(events: events, needsRedraw: false, wasWakeEvent: false)
    case .windowFocusLost(let windowID):
      return translateWindowFocusLost(windowID: windowID)
    case .windowMinimized(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.minimizedChanged(true), needsRedraw: false)
    case .windowHidden(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.visibilityChanged(false), needsRedraw: false)
    case .windowOccluded(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.occludedChanged(true), needsRedraw: false)
    case .windowExposed(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.occludedChanged(false), needsRedraw: true)
    case .windowRestored(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.minimizedChanged(false), needsRedraw: true)
    case .windowShown(let windowID):
      guard matchesWindow(windowID) else { return .empty }
      return translateScenePhaseSignal(.visibilityChanged(true), needsRedraw: true)
    case .windowMouseEnter(let windowID, let ts):
      return translateMouseCrossing(windowID: windowID, phase: .entered, timestampNS: ts)
    case .windowMouseLeave(let windowID, let ts):
      guard matchesWindow(windowID) else { return .empty }
      let cancelScroll = cancelScrollGesture(timestampNS: ts)
      var result = translateMouseCrossing(windowID: windowID, phase: .exited, timestampNS: ts)
      if let cancelScroll {
        result.events.insert(.scroll(cancelScroll), at: 0)
      }
      return result
    default:
      return .empty
    }
  }
}

extension SDL3EventTranslator {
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
    updateScaleFromQueriesOrPixels(
      pixelWidth: pixelWidth,
      queries: queries,
      emitted: &emitted
    )
    return SDL3TranslationResult(events: emitted, needsRedraw: true, wasWakeEvent: false)
  }

  private mutating func translateMetalViewResized(
    windowID: UInt32,
    queries: SDL3WindowEventQueries
  ) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    var emitted: [HostEvent] = []
    if let queried = queries.queryWindowSize() {
      logicalWidth = Float(max(queried.width, 0))
      logicalHeight = Float(max(queried.height, 0))
    }
    let pixels = queries.queryWindowPixelSize()
    if let pixels, pixels.width <= 0 || pixels.height <= 0 {
      if logicalWidth == 0.0 || logicalHeight == 0.0 {
        emitted.append(.resize(width: logicalWidth, height: logicalHeight))
      }
      return SDL3TranslationResult(events: emitted, needsRedraw: false, wasWakeEvent: false)
    }
    let hasPositiveLogical = logicalWidth > 0.0 && logicalHeight > 0.0
    emitted.append(.resize(width: logicalWidth, height: logicalHeight))
    if hasPositiveLogical {
      updateScaleFromQueriesOrPixels(
        pixelWidth: pixels?.width,
        queries: queries,
        emitted: &emitted
      )
    }
    return SDL3TranslationResult(
      events: emitted,
      needsRedraw: hasPositiveLogical,
      wasWakeEvent: false
    )
  }

  private mutating func updateScaleFromQueriesOrPixels(
    pixelWidth: Int32?,
    queries: SDL3WindowEventQueries,
    emitted: inout [HostEvent]
  ) {
    if let queriedScale = queries.queryDisplayScale(), queriedScale.isFinite, queriedScale > 0.0 {
      let nextScale = WindowConfig.sanitizeScale(queriedScale)
      if abs(nextScale - scaleFactor) > 0.001 {
        scaleFactor = nextScale
        emitted.append(.scaleChange(nextScale))
      }
    } else if let pixelWidth, pixelWidth > 0, logicalWidth > 0.0 {
      let pxW = Float(pixelWidth)
      let expectedPx = (logicalWidth * scaleFactor).rounded()
      let derived = WindowConfig.sanitizeScale(pxW / logicalWidth)
      if abs(pxW - expectedPx) > 1.0 && abs(derived - scaleFactor) > 0.01 {
        scaleFactor = derived
        emitted.append(.scaleChange(derived))
      }
    }
  }
}

extension SDL3EventTranslator {
  internal mutating func translateDisplayScaleChanged(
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

  internal func translateSystemTheme(queries: SDL3WindowEventQueries) -> SDL3TranslationResult {
    guard let rawTheme = queries.querySystemTheme(), let theme = Self.mapTheme(rawTheme) else {
      return .empty
    }
    return SDL3TranslationResult(
      events: [.themeChange(theme)],
      needsRedraw: true,
      wasWakeEvent: false
    )
  }

  private mutating func translateWindowFocusLost(windowID: UInt32) -> SDL3TranslationResult {
    guard matchesWindow(windowID) else { return .empty }
    let cancelScroll = cancelScrollGesture(timestampNS: 0)
    preedit.send(.reset)
    let hadModifiers = !pressedModifiers.isEmpty
    pressedModifiers = []
    var events = translateDrop(.cancel, windowID: windowID).events
    if let cancelScroll {
      events.append(.scroll(cancelScroll))
    }
    if hadModifiers { events.append(.modifiersChanged([])) }
    events.append(.focusChange(false))
    appendScenePhaseTransition(.focusChanged(false), to: &events)
    return SDL3TranslationResult(events: events, needsRedraw: false, wasWakeEvent: false)
  }

  private mutating func appendScenePhaseTransition(
    _ signal: ScenePhaseMachine.Event,
    to events: inout [HostEvent]
  ) {
    let effects = ScenePhaseMachine.step(
      state: &scenePhaseState,
      sequence: &scenePhaseSequence,
      event: signal
    )
    effects.forEachEffect { effect in
      if case .phaseChanged(_, let to) = effect {
        if to != .active { preedit.send(.reset) }
        if to != .active && !pressedModifiers.isEmpty {
          pressedModifiers = []
          events.append(.modifiersChanged([]))
        }
        events.append(.scenePhaseChange(to))
      }
    }
  }

  private mutating func translateScenePhaseSignal(
    _ signal: ScenePhaseMachine.Event,
    needsRedraw: Bool
  ) -> SDL3TranslationResult {
    var events: [HostEvent] = []
    appendScenePhaseTransition(signal, to: &events)
    return SDL3TranslationResult(events: events, needsRedraw: needsRedraw, wasWakeEvent: false)
  }
}
