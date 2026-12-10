public import SerenaCore
public import SerenaGPU
public import SerenaLayout
import Synchronization

/// CSS layout size, device-pixel-ratio, and active color scheme of a browser `<canvas>`.
@frozen
public struct WebCanvasMetrics: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var cssWidth: Float
  public var cssHeight: Float
  public var devicePixelRatio: Float
  public var colorScheme: HostTheme

  @inlinable
  public init(
    cssWidth: Float = 1_280.0,
    cssHeight: Float = 720.0,
    devicePixelRatio: Float = 1.0,
    colorScheme: HostTheme = .dark
  ) {
    self.cssWidth = (cssWidth.isFinite && cssWidth >= 0.0) ? cssWidth : 0.0
    self.cssHeight = (cssHeight.isFinite && cssHeight >= 0.0) ? cssHeight : 0.0
    self.devicePixelRatio =
      (devicePixelRatio.isFinite && devicePixelRatio > 0.0)
      ? min(max(devicePixelRatio, 0.25), 16.0) : 1.0
    self.colorScheme = colorScheme
  }

  public var pixelWidth: Int { WindowConfig.pixelDimension(cssWidth, scale: devicePixelRatio) }
  public var pixelHeight: Int { WindowConfig.pixelDimension(cssHeight, scale: devicePixelRatio) }
}

/// W3C `WheelEvent.deltaMode` unit discriminator.
@frozen
public enum WebWheelDeltaMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case pixels = 0
  case lines = 1
  case pages = 2
}

/// Structured browser DOM / JS-bridge input and lifecycle events accepted by `WebHostAdapter`.
public enum WebDOMEvent: Sendable, Equatable, Hashable {
  case pointerDown(
    x: Float, y: Float, button: Int32 = 0, clickCount: Int = 1,
    modifiers: KeyModifiers = [], timestampMs: Double = 0.0
  )
  case pointerMove(x: Float, y: Float, modifiers: KeyModifiers = [], timestampMs: Double = 0.0)
  case pointerUp(
    x: Float, y: Float, button: Int32 = 0, clickCount: Int = 1,
    modifiers: KeyModifiers = [], timestampMs: Double = 0.0
  )
  case pointerCancel(x: Float, y: Float, timestampMs: Double = 0.0)
  case wheel(
    x: Float, y: Float, deltaX: Float, deltaY: Float,
    deltaMode: WebWheelDeltaMode = .pixels, modifiers: KeyModifiers = [], timestampMs: Double = 0.0
  )
  case keyDown(
    code: String, key: String, modifiers: KeyModifiers = [],
    isRepeat: Bool = false, timestampMs: Double = 0.0
  )
  case keyUp(code: String, key: String, modifiers: KeyModifiers = [], timestampMs: Double = 0.0)
  case textInput(String)
  case compositionUpdate(text: String, selectionStart: Int = 0, selectionEnd: Int = 0)
  case compositionEnd(String)
  case canvasResize(WebCanvasMetrics)
  case visibilityChange(isVisible: Bool)
  case focus
  case blur
  case clipboardPaste(String)
  case colorSchemeChange(HostTheme)
}

/// Thread-safe clipboard store mirroring browser clipboard writes out to a JS bridge callback.
public final class WebClipboardStore: ClipboardStore, Sendable {
  private let memory = MemoryClipboard()
  private let writeHook: Mutex<(@Sendable (ClipboardPayload) -> Void)?> = Mutex(nil)

  public init(onWrite: (@Sendable (ClipboardPayload) -> Void)? = nil) {
    if let onWrite { self.writeHook.withLock { $0 = onWrite } }
  }

  public func setWriteHandler(_ h: (@Sendable (ClipboardPayload) -> Void)?) {
    writeHook.withLock { $0 = h }
  }
  public func read() -> ClipboardPayload? { memory.read() }
  public func availableTypes() -> [ClipboardMIME] { memory.availableTypes() }
  public func clear() { memory.clear() }
  public func write(_ payload: ClipboardPayload) {
    memory.write(payload)
    let hook = writeHook.withLock { $0 }
    hook?(payload)
  }
  internal func syncFromDOMPaste(_ text: String) { memory.write(.plainText(text)) }
}

/// Portable Wasm32 / Browser DOM `LiveWindowHost` adapter translating DOM pointer, wheel, keyboard,
/// IME, canvas resize/DPR, visibility, focus, and clipboard events while managing browser
/// `requestAnimationFrame` callback scheduling with zero platform-specific imports.
public final class WebHostAdapter: LiveWindowHost, @unchecked Sendable {
  public typealias AnimationFrameCallback = @Sendable (_ timestampMs: Double) -> Void

  private final class WakeHandleBox: WindowWakeHandle, Sendable {
    private let trigger: @Sendable () -> Void
    init(owner: WebHostAdapter) {
      self.trigger = { [weak owner] in owner?.lock.withLock { $0.markWoken() } }
    }
    func wake() { trigger() }
  }

  internal struct PendingRAF: Sendable {
    let handle: UInt64
    let callback: AnimationFrameCallback?
  }

  internal struct InternalState: Sendable {
    var metrics: WebCanvasMetrics
    var windowState: WindowState
    var scenePhaseState = ScenePhaseMachine.State()
    var scenePhaseSequence = AttemptSequence()
    var eventQueue: [HostEvent] = []
    var wakeSignaled: Bool = false
    var wakeCount: UInt64 = 0
    var activeCursor: CursorStyle = .default
    var isTextInputActive: Bool = false
    var textInputRect: LayoutRect = .zero
    var textInputCursorOffset: Int32 = 0
    var nextRAFHandle: UInt64 = 0
    var pendingRAFs: [PendingRAF] = []
    var rafScheduledWithHost: Bool = false
    var lastFrameTimestampMs: Double?
    var lastFrameDeltaMs: Double = 0.0
    var animationFrameCount: UInt64 = 0
    var lastPresentedFrame: HostFramebuffer?
    var presentedFrameCount: UInt64 = 0
    var redrawRequestCount: UInt64 = 0
    var injectedSurface: NativeSurfaceDescriptor?
    var rafScheduler: (@Sendable () -> Void)?
    var cursorHandler: (@Sendable (CursorStyle, String) -> Void)?
    var titleHandler: (@Sendable (String) -> Void)?

    mutating func markWoken() {
      wakeSignaled = true
      wakeCount &+= 1
    }
  }

  public let webClipboard: WebClipboardStore
  internal let lock: Mutex<InternalState>

  public init(
    metrics: WebCanvasMetrics = WebCanvasMetrics(),
    title: String = "Serena Web",
    clipboard: WebClipboardStore = WebClipboardStore(),
    injectedSurface: NativeSurfaceDescriptor? = nil,
    rafScheduler: (@Sendable () -> Void)? = nil
  ) {
    self.webClipboard = clipboard
    let config = WindowConfig(
      title: title, width: metrics.cssWidth, height: metrics.cssHeight,
      minSize: .zero, scaleFactor: metrics.devicePixelRatio
    )
    self.lock = Mutex(
      InternalState(
        metrics: metrics, windowState: WindowState(config: config, theme: metrics.colorScheme),
        injectedSurface: injectedSurface, rafScheduler: rafScheduler
      )
    )
  }

  public var videoDriverName: String { "web-canvas" }
  public var wakeHandle: any WindowWakeHandle { WakeHandleBox(owner: self) }
  public var clipboard: any ClipboardStore { webClipboard }
  public var windowState: WindowState { lock.withLock { $0.windowState } }
  public var canvasMetrics: WebCanvasMetrics { lock.withLock { $0.metrics } }
  public var activeCursor: CursorStyle { lock.withLock { $0.activeCursor } }
  public var isTextInputActive: Bool { lock.withLock { $0.isTextInputActive } }
  public var hasPendingAnimationFrame: Bool { lock.withLock { !$0.pendingRAFs.isEmpty } }
  public var animationFrameCount: UInt64 { lock.withLock { $0.animationFrameCount } }
  public var lastFrameTimestampMs: Double? { lock.withLock { $0.lastFrameTimestampMs } }
  public var lastFrameDeltaMs: Double { lock.withLock { $0.lastFrameDeltaMs } }
  public var lastPresentedFrame: HostFramebuffer? { lock.withLock { $0.lastPresentedFrame } }
  public var presentedFrameCount: UInt64 { lock.withLock { $0.presentedFrameCount } }
  public var redrawRequestCount: UInt64 { lock.withLock { $0.redrawRequestCount } }

  public func setAnimationFrameScheduler(_ s: (@Sendable () -> Void)?) {
    lock.withLock { $0.rafScheduler = s }
  }
  public func setCursorHandler(_ h: (@Sendable (CursorStyle, String) -> Void)?) {
    lock.withLock { $0.cursorHandler = h }
  }
  public func setTitleHandler(_ h: (@Sendable (String) -> Void)?) {
    lock.withLock { $0.titleHandler = h }
  }

  public func deliverDOMEvent(_ event: WebDOMEvent) { deliverDOMEvents([event]) }

  public func deliverDOMEvents(_ events: [WebDOMEvent]) {
    guard !events.isEmpty else { return }
    var pastedTexts: [String] = []
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      for event in events {
        if case .clipboardPaste(let text) = event { pastedTexts.append(text) }
        Self.translateDOMEvent(event, into: &current)
      }
      current.wakeSignaled = true
    }
    for text in pastedTexts { webClipboard.syncFromDOMPaste(text) }
  }

  @discardableResult
  public func requestAnimationFrame(_ callback: AnimationFrameCallback? = nil) -> UInt64 {
    let result = lock.withLock { current -> (handle: UInt64, scheduler: (@Sendable () -> Void)?) in
      guard current.windowState.isOpen else { return (0, nil) }
      current.nextRAFHandle &+= 1
      let handle = current.nextRAFHandle
      current.pendingRAFs.append(PendingRAF(handle: handle, callback: callback))
      let shouldSchedule = !current.rafScheduledWithHost
      if shouldSchedule { current.rafScheduledWithHost = true }
      return (handle, shouldSchedule ? current.rafScheduler : nil)
    }
    result.scheduler?()
    return result.handle
  }

  public func cancelAnimationFrame(_ handle: UInt64) {
    lock.withLock { current in
      current.pendingRAFs.removeAll { $0.handle == handle }
      if current.pendingRAFs.isEmpty { current.rafScheduledWithHost = false }
    }
  }

  @discardableResult
  public func deliverAnimationFrame(timestampMs: Double) -> Int {
    let safeTS = timestampMs.isFinite ? max(timestampMs, 0.0) : 0.0
    let batch = lock.withLock { current -> [PendingRAF] in
      guard current.windowState.isOpen else { return [] }
      if let prev = current.lastFrameTimestampMs, safeTS >= prev {
        current.lastFrameDeltaMs = safeTS - prev
      } else {
        current.lastFrameDeltaMs = 0.0
      }
      current.lastFrameTimestampMs = safeTS
      current.animationFrameCount &+= 1
      current.rafScheduledWithHost = false
      let taken = current.pendingRAFs
      current.pendingRAFs.removeAll(keepingCapacity: true)
      current.wakeSignaled = true
      return taken
    }
    for entry in batch { entry.callback?(safeTS) }
    return batch.count
  }

  public func pollEvents() -> [HostEvent] {
    lock.withLock { current in
      guard current.windowState.isOpen else { return [] }
      current.wakeSignaled = false
      let drained = current.eventQueue
      current.eventQueue.removeAll(keepingCapacity: true)
      return drained
    }
  }

  public func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] { pollEvents() }

  public func enqueueSynthetic(_ event: HostEvent) {
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      Self.applySyntheticEffects(event, to: &current)
      current.eventQueue.append(event)
      current.wakeSignaled = true
    }
  }

  public func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    let snap = lock.withLock { (isOpen: $0.windowState.isOpen, surface: $0.injectedSurface) }
    guard snap.isOpen else { throw SDL3HostError.alreadyClosed }
    guard let surface = snap.surface else {
      throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
    }
    return surface
  }

  public func present(framebuffer: HostFramebuffer) {
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      current.lastPresentedFrame = framebuffer
      current.presentedFrameCount &+= 1
      current.windowState.needsRedraw = false
    }
  }
  public func requestRedraw() {
    let scheduler = lock.withLock { current -> (@Sendable () -> Void)? in
      guard current.windowState.isOpen else { return nil }
      current.windowState.needsRedraw = true
      current.redrawRequestCount &+= 1
      guard !current.rafScheduledWithHost else { return nil }
      current.rafScheduledWithHost = true
      return current.rafScheduler
    }
    scheduler?()
  }
  public func close() {
    lock.withLock { current in
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.isVisible = false
      current.windowState.needsRedraw = false
      current.pendingRAFs.removeAll(keepingCapacity: false)
      current.rafScheduledWithHost = false
      current.eventQueue.removeAll(keepingCapacity: false)
      current.wakeSignaled = true
    }
  }
  public func setCursor(_ style: CursorStyle) {
    let handler = lock.withLock { current -> (@Sendable (CursorStyle, String) -> Void)? in
      guard current.windowState.isOpen else { return nil }
      current.activeCursor = style
      return current.cursorHandler
    }
    handler?(style, Self.cssCursor(for: style))
  }
  public func setTitle(_ title: String) {
    let handler = lock.withLock { current -> (@Sendable (String) -> Void)? in
      guard current.windowState.isOpen else { return nil }
      current.windowState.title = title
      return current.titleHandler
    }
    handler?(title)
  }
  public func startTextInput() {
    lock.withLock { if $0.windowState.isOpen { $0.isTextInputActive = true } }
  }
  public func stopTextInput() { lock.withLock { $0.isTextInputActive = false } }
  public func setTextInputArea(rect: LayoutRect, cursorOffset: Int32) {
    lock.withLock {
      $0.textInputRect = rect
      $0.textInputCursorOffset = cursorOffset
    }
  }
}

// MARK: - DOM & CSS Translation

extension WebHostAdapter {
  private static let cssCursorNames: [CursorStyle: String] = [
    .default: "default", .text: "text", .pointer: "pointer", .wait: "wait",
    .crosshair: "crosshair", .ewResize: "ew-resize", .nsResize: "ns-resize", .move: "move",
    .notAllowed: "not-allowed", .grab: "grab", .grabbing: "grabbing", .colResize: "col-resize",
    .rowResize: "row-resize", .nwseResize: "nwse-resize", .neswResize: "nesw-resize",
  ]

  private static let domNamedKeyTable: [String: KeyCode] = [
    "ArrowUp": .arrowUp, "ArrowDown": .arrowDown, "ArrowLeft": .arrowLeft,
    "ArrowRight": .arrowRight, "Enter": .enter, "NumpadEnter": .enter, "Escape": .escape,
    "Tab": .tab, "Backspace": .backspace, "Delete": .delete, "Home": .home, "End": .end,
    "PageUp": .pageUp, "PageDown": .pageDown, "Space": .space,
    "F1": .f1, "F2": .f2, "F3": .f3, "F4": .f4, "F5": .f5, "F6": .f6,
    "F7": .f7, "F8": .f8, "F9": .f9, "F10": .f10, "F11": .f11, "F12": .f12,
  ]

  /// Maps Serena `CursorStyle` to its standard CSS `cursor` keyword.
  public static func cssCursor(for style: CursorStyle) -> String {
    cssCursorNames[style] ?? "default"
  }

  internal static func translateDOMEvent(_ event: WebDOMEvent, into state: inout InternalState) {
    switch event {
    case .pointerDown, .pointerMove, .pointerUp, .pointerCancel, .wheel:
      translatePointerAndWheel(event, into: &state)
    case .keyDown, .keyUp, .textInput, .compositionUpdate, .compositionEnd:
      translateKeyboardAndIME(event, into: &state)
    case .canvasResize, .visibilityChange, .focus, .blur, .clipboardPaste, .colorSchemeChange:
      translateCanvasAndLifecycle(event, into: &state)
    }
  }

  private static func translatePointerAndWheel(_ e: WebDOMEvent, into state: inout InternalState) {
    switch e {
    case .pointerDown(let x, let y, let btn, let clicks, let mods, let tsMs):
      let ev = PointerEvent(
        position: SIMD2(x, y), button: mapMouseButton(btn), phase: .down,
        clickCount: max(clicks, 1), modifiers: mods, timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.pointer(ev))
    case .pointerMove(let x, let y, let mods, let tsMs):
      let ev = PointerEvent(
        position: SIMD2(x, y), phase: .moved, modifiers: mods, timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.pointer(ev))
    case .pointerUp(let x, let y, let btn, let clicks, let mods, let tsMs):
      let ev = PointerEvent(
        position: SIMD2(x, y), button: mapMouseButton(btn), phase: .up,
        clickCount: max(clicks, 0), modifiers: mods, timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.pointer(ev))
    case .pointerCancel(let x, let y, let tsMs):
      let ev = PointerEvent(position: SIMD2(x, y), phase: .cancelled, timestamp: tsMs / 1_000.0)
      state.eventQueue.append(.pointer(ev))
    case .wheel(let x, let y, let dx, let dy, let mode, let mods, let tsMs):
      let scale: Float =
        mode == .pixels ? 1.0 : (mode == .lines ? 16.0 : max(state.metrics.cssHeight * 0.85, 100.0))
      let delta = SIMD2(dx.isFinite ? dx * scale : 0.0, dy.isFinite ? dy * scale : 0.0)
      let ev = ScrollEvent(
        position: SIMD2(x, y), delta: delta, phase: mode == .pixels ? .changed : .discrete,
        isPrecise: mode == .pixels, modifiers: mods, timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.scroll(ev))
    default: break
    }
  }

  private static func translateKeyboardAndIME(_ e: WebDOMEvent, into state: inout InternalState) {
    switch e {
    case .keyDown(let code, let key, let mods, let isRepeat, let tsMs):
      let printable =
        (key.count == 1 && !mods.contains(.control) && !mods.contains(.meta)) ? key : nil
      let ev = KeyEvent(
        code: mapDOMKey(code: code, key: key), text: printable, modifiers: mods,
        isRepeat: isRepeat, isDown: true, timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.key(ev))
    case .keyUp(let code, let key, let mods, let tsMs):
      let ev = KeyEvent(
        code: mapDOMKey(code: code, key: key), modifiers: mods, isDown: false,
        timestamp: tsMs / 1_000.0
      )
      state.eventQueue.append(.key(ev))
    case .textInput(let text) where !text.isEmpty:
      state.eventQueue.append(.ime(.commit(text)))
    case .compositionUpdate(let text, let start, let end):
      if text.isEmpty {
        state.eventQueue.append(.ime(.cancel))
      } else {
        let lo = min(max(start, 0), text.utf8.count)
        let hi = min(max(end, lo), text.utf8.count)
        state.eventQueue.append(.ime(.preedit(text, lo..<hi)))
      }
    case .compositionEnd(let text):
      state.eventQueue.append(text.isEmpty ? .ime(.cancel) : .ime(.commit(text)))
    default: break
    }
  }

  private static func translateCanvasAndLifecycle(
    _ e: WebDOMEvent, into state: inout InternalState
  ) {
    switch e {
    case .canvasResize(let next):
      let prev = state.metrics
      state.metrics = next
      if next.cssWidth != prev.cssWidth || next.cssHeight != prev.cssHeight {
        state.windowState.width = next.cssWidth
        state.windowState.height = next.cssHeight
        state.eventQueue.append(.resize(width: next.cssWidth, height: next.cssHeight))
      }
      if next.devicePixelRatio != prev.devicePixelRatio {
        state.windowState.scaleFactor = next.devicePixelRatio
        state.eventQueue.append(.scaleChange(next.devicePixelRatio))
      }
      if next.colorScheme != prev.colorScheme {
        state.windowState.theme = next.colorScheme
        state.eventQueue.append(.themeChange(next.colorScheme))
      }
      state.windowState.needsRedraw = true
    case .visibilityChange(let visible):
      Self.handleWebVisibilityChange(visible, in: &state)
    case .focus:
      state.windowState.isFocused = true
      state.eventQueue.append(.focusChange(true))
      Self.stepWebScenePhase(.focusChanged(true), in: &state)
    case .blur:
      state.windowState.isFocused = false
      state.eventQueue.append(.focusChange(false))
      Self.stepWebScenePhase(.focusChanged(false), in: &state)
    case .clipboardPaste(let text) where state.isTextInputActive && !text.isEmpty:
      state.eventQueue.append(.ime(.commit(text)))
    case .colorSchemeChange(let theme):
      state.metrics.colorScheme = theme
      state.windowState.theme = theme
      state.windowState.needsRedraw = true
      state.eventQueue.append(.themeChange(theme))
    default: break
    }
  }

  private static func mapMouseButton(_ button: Int32) -> PointerButton? {
    let table: [PointerButton] = [.primary, .auxiliary, .secondary, .back, .forward]
    return (button >= 0 && Int(button) < table.count) ? table[Int(button)] : nil
  }

  internal static func mapDOMKey(code: String, key: String) -> KeyCode {
    if code.hasPrefix("Key"), code.count == 4, let s = code.unicodeScalars.last,
      s.value >= 65 && s.value <= 90, let mapped = KeyCode(rawValue: UInt16(s.value - 65))
    {
      return mapped
    }
    if code.hasPrefix("Digit"), code.count == 6, let s = code.unicodeScalars.last,
      s.value >= 48 && s.value <= 57,
      let mapped = KeyCode(rawValue: KeyCode.digit0.rawValue + UInt16(s.value - 48))
    {
      return mapped
    }
    if let named = domNamedKeyTable[code] ?? domNamedKeyTable[key] { return named }
    guard key.unicodeScalars.count == 1, let s = key.unicodeScalars.first else { return .unknown }
    if s.value >= 97 && s.value <= 122 {
      return KeyCode(rawValue: UInt16(s.value - 97)) ?? .unknown
    }
    if s.value >= 65 && s.value <= 90 {
      return KeyCode(rawValue: UInt16(s.value - 65)) ?? .unknown
    }
    if s.value >= 48 && s.value <= 57 {
      return KeyCode(rawValue: KeyCode.digit0.rawValue + UInt16(s.value - 48)) ?? .unknown
    }
    return s.value == 32 ? .space : .unknown
  }

  internal static func applySyntheticEffects(_ event: HostEvent, to state: inout InternalState) {
    switch event {
    case .resize(let w, let h) where w.isFinite && h.isFinite && w >= 0.0 && h >= 0.0:
      state.metrics.cssWidth = w
      state.metrics.cssHeight = h
      state.windowState.width = w
      state.windowState.height = h
      state.windowState.needsRedraw = true
    case .scaleChange(let s) where s.isFinite && s > 0.0:
      let clamped = WindowConfig.sanitizeScale(s)
      state.metrics.devicePixelRatio = clamped
      state.windowState.scaleFactor = clamped
      state.windowState.needsRedraw = true
    case .focusChange(let f): state.windowState.isFocused = f
    case .themeChange(let t):
      state.metrics.colorScheme = t
      state.windowState.theme = t
      state.windowState.needsRedraw = true
    case .closeRequested: state.windowState.hasPendingCloseRequest = true
    case .openURL: break
    default: break
    }
  }
}
