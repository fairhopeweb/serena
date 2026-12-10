public import SerenaGPU
public import SerenaLayout
import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

/// Target mobile operating system served by `MobileHostAdapter`.
@frozen
public enum MobilePlatformKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case iOS = 0
  case android = 1

  public var videoDriverName: String { self == .iOS ? "ios-metal" : "android-vulkan" }
}

/// Semantic haptic feedback style routed through `MobileHostAdapter.triggerHaptic(_:)`.
@frozen
public enum HapticFeedbackStyle:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case selection = 0
  case lightImpact = 1
  case mediumImpact = 2
  case heavyImpact = 3
  case success = 4
  case warning = 5
  case error = 6
}

/// Application foreground/background lifecycle phase reported by iOS or Android.
@frozen
public enum MobileLifecyclePhase:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case foregroundActive = 0
  case foregroundInactive = 1
  case background = 2
  case terminated = 3
}

/// Lifecycle phase of a single mobile touch contact.
@frozen
public enum TouchPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case began = 0
  case moved = 1
  case ended = 2
  case cancelled = 3
}

/// Single finger contact sample delivered from a native mobile touch bridge.
@frozen
public struct MobileTouchPoint: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var id: UInt64
  public var position: SIMD2<Float>
  public var phase: TouchPhase
  public var pressure: Float
  public var timestamp: Double

  @inlinable
  public init(
    id: UInt64,
    position: SIMD2<Float>,
    phase: TouchPhase,
    pressure: Float = 1.0,
    timestamp: Double = 0.0
  ) {
    self.id = id
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0, position.y.isFinite ? position.y : 0.0
    )
    self.phase = phase
    self.pressure = pressure.isFinite ? min(max(pressure, 0.0), 1.0) : 1.0
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

/// Hardware notch, status bar, and home-indicator safe-area insets in logical points.
@frozen
public struct SafeAreaInsets: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var top: Float
  public var leading: Float
  public var bottom: Float
  public var trailing: Float

  public static let zero = Self()

  @inlinable
  public init(top: Float = 0.0, leading: Float = 0.0, bottom: Float = 0.0, trailing: Float = 0.0) {
    self.top = (top.isFinite && top > 0.0) ? top : 0.0
    self.leading = (leading.isFinite && leading > 0.0) ? leading : 0.0
    self.bottom = (bottom.isFinite && bottom > 0.0) ? bottom : 0.0
    self.trailing = (trailing.isFinite && trailing > 0.0) ? trailing : 0.0
  }

  @inlinable
  public init(_ i: EdgeInsets) {
    self.init(top: i.top, leading: i.leading, bottom: i.bottom, trailing: i.trailing)
  }

  @inlinable
  public var edgeInsets: EdgeInsets {
    EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)
  }
}

/// Portable, zero-`UIKit` mobile (`iOS` / `Android`) `LiveWindowHost` adapter translating
/// multi-touch pointers & pinch gestures, dynamic notch/home-indicator safe-area + virtual-keyboard
/// insets, lifecycle/memory warnings, and haptics into unified Serena host semantics.
public final class MobileHostAdapter: LiveWindowHost, @unchecked Sendable {
  private final class WakeHandleBox: WindowWakeHandle, Sendable {
    private let trigger: @Sendable () -> Void
    init(owner: MobileHostAdapter) {
      self.trigger = { [weak owner] in owner?.lock.withLock { $0.markWoken() } }
    }
    func wake() { trigger() }
  }

  internal struct InternalState: Sendable {
    var windowState: WindowState
    var lifecyclePhase: MobileLifecyclePhase = .foregroundActive
    var rawSafeArea: SafeAreaInsets
    var keyboardHeightPt: Float = 0.0
    var surfaceHandle: NativeSurfaceHandle
    var eventQueue: [HostEvent] = []
    var activeTouches: [UInt64: SIMD2<Float>] = [:]
    var primaryTouchID: UInt64?
    var lastTapPosition: SIMD2<Float>?
    var lastTapTimestamp: Double = -10.0
    var currentClickCount: Int = 0
    var previousPinchDistance: Float?
    var wakeSignaled: Bool = false
    var wakeCount: UInt64 = 0
    var memoryWarningCount: UInt64 = 0
    var isTextInputActive: Bool = false
    var textInputRect: LayoutRect = .zero
    var textInputCursorOffset: Int32 = 0
    var activeCursor: CursorStyle = .default
    var lastPresentedFrame: HostFramebuffer?
    var presentedFrameCount: UInt64 = 0
    var redrawRequestCount: UInt64 = 0
    var lastHapticStyle: HapticFeedbackStyle?
    var hapticCount: UInt64 = 0
    var hapticHandler: (@Sendable (HapticFeedbackStyle) -> Void)?
    var lifecycleHandler: (@Sendable (MobileLifecyclePhase) -> Void)?
    var memoryWarningHandler: (@Sendable () -> Void)?

    mutating func markWoken() {
      wakeSignaled = true
      wakeCount &+= 1
    }

    mutating func drainEvents() -> [HostEvent] {
      guard windowState.isOpen else { return [] }
      wakeSignaled = false
      let drained = eventQueue
      eventQueue.removeAll(keepingCapacity: true)
      return drained
    }
  }

  public let platform: MobilePlatformKind
  public let memoryClipboard: MemoryClipboard
  internal let lock: Mutex<InternalState>

  public init(
    platform: MobilePlatformKind,
    config: WindowConfig = WindowConfig(
      title: "Serena Mobile", width: 393.0, height: 852.0, scaleFactor: 3.0
    ),
    safeAreaInsets: SafeAreaInsets = .zero,
    theme: HostTheme = .dark,
    surfaceHandle: NativeSurfaceHandle = NativeSurfaceHandle(bitPattern: 0),
    clipboard: MemoryClipboard = MemoryClipboard(),
    hapticHandler: (@Sendable (HapticFeedbackStyle) -> Void)? = nil
  ) {
    self.platform = platform
    self.memoryClipboard = clipboard
    let ws = WindowState(
      config: config, theme: theme, isFocused: true, safeAreaInsets: safeAreaInsets.edgeInsets
    )
    self.lock = Mutex(
      InternalState(
        windowState: ws, rawSafeArea: safeAreaInsets,
        surfaceHandle: surfaceHandle, hapticHandler: hapticHandler
      )
    )
  }

  public var videoDriverName: String { platform.videoDriverName }
  public var wakeHandle: any WindowWakeHandle { WakeHandleBox(owner: self) }
  public var clipboard: any ClipboardStore { memoryClipboard }
  public var windowState: WindowState { lock.withLock { $0.windowState } }
  public var lifecyclePhase: MobileLifecyclePhase { lock.withLock { $0.lifecyclePhase } }
  public var safeAreaInsets: SafeAreaInsets { lock.withLock { $0.rawSafeArea } }
  public var keyboardHeightPt: Float { lock.withLock { $0.keyboardHeightPt } }
  public var memoryWarningCount: UInt64 { lock.withLock { $0.memoryWarningCount } }
  public var activeTouchCount: Int { lock.withLock { $0.activeTouches.count } }
  public var isTextInputActive: Bool { lock.withLock { $0.isTextInputActive } }
  public var lastPresentedFrame: HostFramebuffer? { lock.withLock { $0.lastPresentedFrame } }
  public var presentedFrameCount: UInt64 { lock.withLock { $0.presentedFrameCount } }
  public var redrawRequestCount: UInt64 { lock.withLock { $0.redrawRequestCount } }
  public var lastHapticStyle: HapticFeedbackStyle? { lock.withLock { $0.lastHapticStyle } }
  public var hapticCount: UInt64 { lock.withLock { $0.hapticCount } }
  public var wakeSignalCount: UInt64 { lock.withLock { $0.wakeCount } }

  public var effectiveSafeAreaInsets: SafeAreaInsets {
    lock.withLock { Self.mergeSafeArea(raw: $0.rawSafeArea, keyboard: $0.keyboardHeightPt) }
  }

  public func setHapticHandler(_ h: (@Sendable (HapticFeedbackStyle) -> Void)?) {
    lock.withLock { $0.hapticHandler = h }
  }
  public func setLifecycleHandler(_ h: (@Sendable (MobileLifecyclePhase) -> Void)?) {
    lock.withLock { $0.lifecycleHandler = h }
  }
  public func setMemoryWarningHandler(_ h: (@Sendable () -> Void)?) {
    lock.withLock { $0.memoryWarningHandler = h }
  }
  public func setNativeSurfaceHandle(_ h: NativeSurfaceHandle) {
    lock.withLock { $0.surfaceHandle = h }
  }

  public func triggerHaptic(_ style: HapticFeedbackStyle) {
    let handler = lock.withLock { current -> (@Sendable (HapticFeedbackStyle) -> Void)? in
      guard current.windowState.isOpen else { return nil }
      current.lastHapticStyle = style
      current.hapticCount &+= 1
      return current.hapticHandler
    }
    handler?(style)
  }

  public func deliverTouch(_ touch: MobileTouchPoint) { deliverTouches([touch]) }

  public func deliverTouches(_ touches: [MobileTouchPoint]) {
    guard !touches.isEmpty else { return }
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      for touch in touches { Self.processTouch(touch, in: &current) }
      current.wakeSignaled = true
    }
  }

  public func updateSafeAreaInsets(_ insets: SafeAreaInsets) {
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      current.rawSafeArea = insets
      Self.publishSafeArea(in: &current)
    }
  }

  public func updateKeyboardHeight(_ heightPt: Float) {
    let sanitized = (heightPt.isFinite && heightPt > 0.0) ? heightPt : 0.0
    lock.withLock { current in
      guard current.windowState.isOpen, current.keyboardHeightPt != sanitized else { return }
      current.keyboardHeightPt = sanitized
      Self.publishSafeArea(in: &current)
    }
  }

  public func updateViewport(width: Float, height: Float, scaleFactor: Float? = nil) {
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      if width.isFinite && width >= 0.0 && height.isFinite && height >= 0.0 {
        current.windowState.width = width
        current.windowState.height = height
        current.eventQueue.append(.resize(width: width, height: height))
      }
      if let scale = scaleFactor, scale.isFinite && scale > 0.0 {
        let clamped = WindowConfig.sanitizeScale(scale)
        current.windowState.scaleFactor = clamped
        current.eventQueue.append(.scaleChange(clamped))
      }
      current.windowState.needsRedraw = true
      current.wakeSignaled = true
    }
  }

  public func transitionLifecycle(to phase: MobileLifecyclePhase) {
    let handler = lock.withLock { current -> (@Sendable (MobileLifecyclePhase) -> Void)? in
      guard current.windowState.isOpen, current.lifecyclePhase != phase else { return nil }
      current.lifecyclePhase = phase
      let isActive = phase == .foregroundActive
      if current.windowState.isFocused != isActive {
        current.windowState.isFocused = isActive
        current.eventQueue.append(.focusChange(isActive))
      }
      current.windowState.isVisible = phase == .foregroundActive || phase == .foregroundInactive
      if phase == .background || phase == .terminated {
        if let primaryID = current.primaryTouchID {
          let pos = current.activeTouches[primaryID] ?? .zero
          Self.emitPointer(pos, phase: .cancelled, clicks: 0, ts: 0.0, into: &current)
        }
        current.activeTouches.removeAll(keepingCapacity: true)
        current.primaryTouchID = nil
        current.previousPinchDistance = nil
      }
      if phase == .terminated {
        current.windowState.hasPendingCloseRequest = true
        current.eventQueue.append(.closeRequested)
      } else if isActive {
        current.windowState.needsRedraw = true
      }
      current.wakeSignaled = true
      return current.lifecycleHandler
    }
    handler?(phase)
  }

  public func deliverMemoryWarning() {
    let handler = lock.withLock { current -> (@Sendable () -> Void)? in
      guard current.windowState.isOpen else { return nil }
      current.memoryWarningCount &+= 1
      return current.memoryWarningHandler
    }
    handler?()
  }
}

// MARK: - LiveWindowHost & Multi-Touch Translation

extension MobileHostAdapter {
  private static let doubleTapMaxInterval: Double = 0.35
  private static let doubleTapMaxDistanceSq: Float = 24.0 * 24.0

  public func pollEvents() -> [HostEvent] { lock.withLock { $0.drainEvents() } }

  public func waitEvents(timeoutMilliseconds: Int32) -> [HostEvent] {
    let ready = lock.withLock { current -> [HostEvent]? in
      guard current.windowState.isOpen else { return [] }
      guard !current.eventQueue.isEmpty || current.wakeSignaled else { return nil }
      return current.drainEvents()
    }
    if let ready { return ready }
    if timeoutMilliseconds > 0 {
      let sleepUs = min(Int(timeoutMilliseconds), 5) * 1_000
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        var req = timespec(tv_sec: 0, tv_nsec: sleepUs * 1_000)
        unsafe _ = nanosleep(&req, nil)
      #else
        _ = sleepUs
      #endif
    }
    return pollEvents()
  }

  public func enqueueSynthetic(_ event: HostEvent) {
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      Self.applySyntheticEffects(event, to: &current.windowState)
      current.eventQueue.append(event)
      current.wakeSignaled = true
    }
  }

  public func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    let snap = lock.withLock { (isOpen: $0.windowState.isOpen, handle: $0.surfaceHandle) }
    guard snap.isOpen else { throw SDL3HostError.alreadyClosed }
    guard !snap.handle.isNull else {
      throw SDL3HostError.surfaceExtractionFailed(
        "No native surface handle on MobileHostAdapter (\(platform.videoDriverName))"
      )
    }
    return platform == .iOS ? .metalLayer(snap.handle) : .androidNativeWindow(snap.handle)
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
    lock.withLock { current in
      guard current.windowState.isOpen else { return }
      current.windowState.needsRedraw = true
      current.redrawRequestCount &+= 1
    }
  }

  public func close() {
    lock.withLock { current in
      current.windowState.isOpen = false
      current.windowState.isFocused = false
      current.windowState.isVisible = false
      current.windowState.needsRedraw = false
      current.lifecyclePhase = .terminated
      current.activeTouches.removeAll(keepingCapacity: false)
      current.primaryTouchID = nil
      current.previousPinchDistance = nil
      current.eventQueue.removeAll(keepingCapacity: false)
      current.wakeSignaled = true
    }
  }

  public func setCursor(_ style: CursorStyle) { lock.withLock { $0.activeCursor = style } }
  public func stopTextInput() { lock.withLock { $0.isTextInputActive = false } }

  public func setTitle(_ title: String) {
    lock.withLock { if $0.windowState.isOpen { $0.windowState.title = title } }
  }
  public func startTextInput() {
    lock.withLock { if $0.windowState.isOpen { $0.isTextInputActive = true } }
  }
  public func setTextInputArea(rect: LayoutRect, cursorOffset: Int32) {
    lock.withLock {
      $0.textInputRect = rect
      $0.textInputCursorOffset = cursorOffset
    }
  }

  internal static func mergeSafeArea(raw: SafeAreaInsets, keyboard: Float) -> SafeAreaInsets {
    SafeAreaInsets(
      top: raw.top, leading: raw.leading, bottom: max(raw.bottom, keyboard), trailing: raw.trailing
    )
  }

  internal static func publishSafeArea(in state: inout InternalState) {
    let effective = mergeSafeArea(raw: state.rawSafeArea, keyboard: state.keyboardHeightPt)
    state.windowState.safeAreaInsets = effective.edgeInsets
    state.windowState.needsRedraw = true
    state.eventQueue.append(.safeAreaChange(effective.edgeInsets))
    state.wakeSignaled = true
  }

  internal static func processTouch(_ touch: MobileTouchPoint, in state: inout InternalState) {
    switch touch.phase {
    case .began:
      state.activeTouches[touch.id] = touch.position
      if state.primaryTouchID == nil {
        state.primaryTouchID = touch.id
        state.currentClickCount = isRapidTap(touch, in: state) ? state.currentClickCount + 1 : 1
        state.lastTapPosition = touch.position
        state.lastTapTimestamp = touch.timestamp
        emitPointer(
          touch.position, phase: .down, clicks: state.currentClickCount,
          ts: touch.timestamp, into: &state
        )
      }
      updatePinchBaseline(in: &state)
    case .moved:
      guard state.activeTouches[touch.id] != nil else { return }
      state.activeTouches[touch.id] = touch.position
      if state.activeTouches.count == 2 {
        emitPinchIfChanged(in: &state)
      } else if state.primaryTouchID == touch.id {
        emitPointer(touch.position, phase: .moved, clicks: 0, ts: touch.timestamp, into: &state)
      }
    case .ended, .cancelled:
      state.activeTouches.removeValue(forKey: touch.id)
      if state.primaryTouchID == touch.id {
        state.primaryTouchID = nil
        let phase: PointerPhase = touch.phase == .ended ? .up : .cancelled
        let clicks = touch.phase == .ended ? state.currentClickCount : 0
        emitPointer(touch.position, phase: phase, clicks: clicks, ts: touch.timestamp, into: &state)
      }
      updatePinchBaseline(in: &state)
    }
  }

  internal static func emitPointer(
    _ pos: SIMD2<Float>, phase: PointerPhase, clicks: Int, ts: Double,
    into state: inout InternalState
  ) {
    let ev = PointerEvent(
      position: pos, button: .primary, phase: phase, clickCount: clicks, timestamp: ts
    )
    state.eventQueue.append(.pointer(ev))
  }

  private static func isRapidTap(_ touch: MobileTouchPoint, in state: InternalState) -> Bool {
    guard let prev = state.lastTapPosition else { return false }
    let dx = touch.position.x - prev.x
    let dy = touch.position.y - prev.y
    let dt = touch.timestamp - state.lastTapTimestamp
    return dt >= 0.0 && dt <= doubleTapMaxInterval && (dx * dx + dy * dy) <= doubleTapMaxDistanceSq
  }

  private static func updatePinchBaseline(in state: inout InternalState) {
    state.previousPinchDistance = twoFingerPair(state.activeTouches).flatMap {
      let d = distance($0.0, $0.1)
      return d > 1.0 ? d : nil
    }
  }

  private static func emitPinchIfChanged(in state: inout InternalState) {
    guard let pair = twoFingerPair(state.activeTouches) else {
      state.previousPinchDistance = nil
      return
    }
    let currentDist = distance(pair.0, pair.1)
    guard currentDist > 1.0 else { return }
    if let prev = state.previousPinchDistance, prev > 1.0 {
      let delta = (currentDist - prev) / prev
      if delta.isFinite && abs(delta) > 0.0001 {
        let mid = (pair.0 + pair.1) * 0.5
        state.eventQueue.append(.magnify(MagnifyEvent(delta: delta, position: mid)))
      }
    }
    state.previousPinchDistance = currentDist
  }

  private static func twoFingerPair(
    _ touches: [UInt64: SIMD2<Float>]
  ) -> (SIMD2<Float>, SIMD2<Float>)? {
    guard touches.count == 2 else { return nil }
    var iter = touches.values.makeIterator()
    guard let a = iter.next(), let b = iter.next() else { return nil }
    return (a, b)
  }

  private static func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
    let d = a - b
    return (d.x * d.x + d.y * d.y).squareRoot()
  }

  private static func applySyntheticEffects(_ event: HostEvent, to ws: inout WindowState) {
    switch event {
    case .resize(let w, let h) where w.isFinite && h.isFinite && w >= 0.0 && h >= 0.0:
      ws.width = w
      ws.height = h
      ws.needsRedraw = true
    case .scaleChange(let s) where s.isFinite && s > 0.0:
      ws.scaleFactor = WindowConfig.sanitizeScale(s)
      ws.needsRedraw = true
    case .focusChange(let f): ws.isFocused = f
    case .themeChange(let t):
      ws.theme = t
      ws.needsRedraw = true
    case .safeAreaChange(let i):
      ws.safeAreaInsets = WindowConfig.sanitizeInsets(i)
      ws.needsRedraw = true
    case .closeRequested: ws.hasPendingCloseRequest = true
    default: break
    }
  }
}
