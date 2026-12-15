public import SerenaCore
public import SerenaLayout
private import Synchronization

/// Mouse or stylus button identifier reported by pointer events.
@frozen
public enum PointerButton: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case primary = 0
  case secondary = 1
  case auxiliary = 2
  case back = 3
  case forward = 4
}

/// Lifecycle phase of a pointer interaction event.
@frozen
public enum PointerPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case moved = 0
  case down = 1
  case up = 2
  case entered = 3
  case exited = 4
  case cancelled = 5
}

/// Pointer input event in logical window coordinates.
@frozen
public struct PointerEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var position: SIMD2<Float>
  public var button: PointerButton?
  public var phase: PointerPhase
  public var clickCount: Int
  public var modifiers: KeyModifiers
  public var timestamp: Double

  @inlinable
  public init(
    position: SIMD2<Float>,
    button: PointerButton? = nil,
    phase: PointerPhase,
    clickCount: Int = 0,
    modifiers: KeyModifiers = [],
    timestamp: Double = 0.0
  ) {
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0,
      position.y.isFinite ? position.y : 0.0
    )
    self.button = button
    self.phase = phase
    self.clickCount = max(clickCount, 0)
    self.modifiers = modifiers
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

/// Keyboard press or release event carrying optional committed text.
public struct KeyEvent: Sendable, Equatable, Hashable {
  public var code: KeyCode
  /// Base character supplied by the active keyboard layout, independent of modifiers.
  public var unshiftedCharacter: String?
  /// A native text event owns insertion. This physical event is for routing only.
  package var awaitsTextInput = false
  /// Navigation belongs to the input method only while its candidate list owns the key.
  package var belongsToPreedit = false
  public var text: String?
  public var modifiers: KeyModifiers
  public var isRepeat: Bool
  public var isDown: Bool
  public var timestamp: Double

  public init(
    code: KeyCode,
    unshiftedCharacter: String? = nil,
    text: String? = nil,
    modifiers: KeyModifiers = [],
    isRepeat: Bool = false,
    isDown: Bool = true,
    timestamp: Double = 0.0
  ) {
    self.code = code
    self.unshiftedCharacter = unshiftedCharacter ?? code.character
    self.text = text
    self.modifiers = modifiers
    self.isRepeat = isRepeat
    self.isDown = isDown
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

extension KeyEvent {
  /// Bare editing keys can arrive before the native commit or after a preedit clear.
  /// Keep shortcuts, key releases and ordinary navigation independent of the text session.
  package var isTextInputAction: Bool {
    guard isDown, modifiers.isDisjoint(with: [.control, .meta]) else { return false }
    switch code {
    case .enter, .numpadEnter, .tab, .backspace, .delete, .escape, .space:
      return true
    default:
      return belongsToPreedit || awaitsTextInput || text?.isEmpty == false
    }
  }
}

extension HostEvent {
  package var belongsToTextInputSession: Bool {
    switch self {
    case .ime: true
    case .key(let key): key.isTextInputAction
    default: false
    }
  }
}

/// Lifecycle phase used when dispatching synthetic or continuous magnification/rotation gestures.
@frozen
public enum GestureInputPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case began = 0
  case changed = 1
  case ended = 2
  case cancelled = 3
}

/// Phase of a scroll gesture or discrete wheel tick.
@frozen
public enum ScrollInputPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case began = 0
  case changed = 1
  case ended = 2
  case momentum = 3
  case cancelled = 4
  case discrete = 5
  case mayBegin = 6
}

/// Native OS-synthesized momentum phase following a trackpad flick release.
@frozen
public enum ScrollMomentumPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case began = 1
  case changed = 2
  case ended = 3
  case cancelled = 4
}

/// Trackpad or mouse-wheel scroll event in logical points.
@frozen
public struct ScrollEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var position: SIMD2<Float>
  public var delta: SIMD2<Float>
  public var phase: ScrollInputPhase
  public var momentumPhase: ScrollMomentumPhase
  public var isPrecise: Bool
  public var isDirectionInvertedFromDevice: Bool
  /// Instantaneous velocity in logical points per second.
  public var velocity: SIMD2<Float>
  public var hasNativePhases: Bool
  public var modifiers: KeyModifiers
  public var timestamp: Double

  @inlinable
  public init(
    position: SIMD2<Float>,
    delta: SIMD2<Float>,
    phase: ScrollInputPhase = .changed,
    momentumPhase: ScrollMomentumPhase = .none,
    isPrecise: Bool = true,
    isDirectionInvertedFromDevice: Bool = false,
    velocity: SIMD2<Float> = .zero,
    hasNativePhases: Bool = false,
    modifiers: KeyModifiers = [],
    timestamp: Double = 0.0
  ) {
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0,
      position.y.isFinite ? position.y : 0.0
    )
    self.delta = SIMD2(
      delta.x.isFinite ? delta.x : 0.0,
      delta.y.isFinite ? delta.y : 0.0
    )
    self.phase = phase
    self.momentumPhase = momentumPhase
    self.isPrecise = isPrecise
    self.isDirectionInvertedFromDevice = isDirectionInvertedFromDevice
    self.velocity = SIMD2(
      velocity.x.isFinite ? velocity.x : 0, velocity.y.isFinite ? velocity.y : 0)
    self.hasNativePhases = hasNativePhases
    self.modifiers = modifiers
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

/// Input Method Editor composition event delivered by the host shell.
public enum IMEHostEvent: Sendable, Equatable, Hashable {
  case preedit(String, Range<Int>)
  case commit(String, isIMECommit: Bool = true)
  case cancel
}

/// OS appearance preference reported by the host desktop environment.
@frozen
public enum HostTheme: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case light = 0
  case dark = 1
  case highContrastLight = 2
  case highContrastDark = 3
}

/// OS file or text drag-and-drop payload delivered in logical window coordinates.
public struct FileDropEvent: Sendable, Equatable, Hashable {
  public var paths: [String]
  public var payload: ClipboardPayload
  public var text: String?
  public var position: SIMD2<Float>
  package var receipt: FileDropReceipt?

  public init(
    paths: [String] = [],
    payload: ClipboardPayload = .init(),
    text: String? = nil,
    position: SIMD2<Float> = .zero
  ) {
    self.paths = paths
    self.payload = payload
    self.text = text
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0,
      position.y.isFinite ? position.y : 0.0
    )
  }
}

/// All copies of a native transfer share one decision. An event dropped by the host queue
/// releases its files when the last copy goes away.
package final class FileDropReceipt: Sendable, Hashable {
  package let attempt: Attempt
  private let cleanup: Mutex<(@Sendable () -> Void)?>

  package init(attempt: Attempt, cleanup: @escaping @Sendable () -> Void) {
    self.attempt = attempt
    self.cleanup = Mutex(cleanup)
  }

  private func take() -> (@Sendable () -> Void)? {
    cleanup.withLock { action in
      defer { action = nil }
      return action
    }
  }

  package func accept() -> Bool { take() != nil }
  package func discard() { take()?() }
  deinit { discard() }

  package static func == (lhs: FileDropReceipt, rhs: FileDropReceipt) -> Bool { lhs === rhs }
  package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Pinch-to-zoom magnification gesture event in logical window coordinates.
@frozen
public struct MagnifyEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var delta: Float
  public var phase: GestureInputPhase
  public var position: SIMD2<Float>

  @inlinable
  public init(
    delta: Float, position: SIMD2<Float> = .zero, phase: GestureInputPhase = .changed
  ) {
    self.phase = phase
    self.delta = delta.isFinite ? delta : 0.0
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0,
      position.y.isFinite ? position.y : 0.0
    )
  }
}

/// Unified host event emitted by `PlatformHost.pollEvents()`.
public enum HostEvent: Sendable, Equatable, Hashable {
  case pointer(PointerEvent)
  case key(KeyEvent)
  case modifiersChanged(KeyModifiers)
  case scroll(ScrollEvent)
  case ime(IMEHostEvent)
  case resize(width: Float, height: Float)
  case scaleChange(Float)
  case focusChange(Bool)
  /// A child responder now owns keyboard input inside this key window.
  case nativeSurfaceFocused
  /// A declared window chord intercepted before dispatch to the native responder.
  case nativeSurfaceShortcut(KeyEvent)
  case closeRequested
  case themeChange(HostTheme)
  case accessibilityDisplayChange(AccessibilityDisplayOptions)
  case fileDragHover(FileDragEvent)
  case fileDragLeave
  /// The source committed to an asynchronous transfer. Pick the destination at this point.
  case fileDropBegan(Attempt, FileDragEvent)
  /// Complete that transfer once, or cancel it with a nil payload.
  case fileDropResolved(Attempt, FileDropEvent?)
  /// An immediately available payload.
  case fileDrop(FileDropEvent)
  case magnify(MagnifyEvent)
  case safeAreaChange(EdgeInsets)
  case liveResizeChange(Bool)
  case scenePhaseChange(ScenePhase)
  case systemWake
  case displaysDidWake
  case openURL(String)
}

/// Portable top-level window creation parameters.
package struct WindowConfig: Sendable, Equatable, Hashable {
  package var title: String
  package var width: Float
  package var height: Float
  package var minSize: SIMD2<Float>
  package var maxSize: SIMD2<Float>?
  package var resizable: Bool
  package var transparent: Bool
  package var decorations: Bool
  package var drawsWhileInactive: Bool
  package var titlebarStyle: TitlebarStyle
  package var chrome: WindowChrome
  package var scaleFactor: Float
  package var visible: Bool

  package init(
    title: String = "Serena",
    width: Float = 800.0,
    height: Float = 600.0,
    minSize: SIMD2<Float> = SIMD2(160.0, 120.0),
    maxSize: SIMD2<Float>? = nil,
    resizable: Bool = true,
    transparent: Bool = false,
    decorations: Bool = true,
    drawsWhileInactive: Bool = false,
    titlebarStyle: TitlebarStyle = .standard,
    chrome: WindowChrome = .init(),
    scaleFactor: Float = 1.0,
    visible: Bool = true
  ) {
    self.title = title
    let safeMinW = minSize.x.isFinite ? max(minSize.x, 0.0) : 0.0
    let safeMinH = minSize.y.isFinite ? max(minSize.y, 0.0) : 0.0
    self.minSize = SIMD2(safeMinW, safeMinH)
    if let rawMax = maxSize {
      let safeMaxW: Float = (rawMax.x.isFinite && rawMax.x > 0.0) ? max(rawMax.x, safeMinW) : 0.0
      let safeMaxH: Float = (rawMax.y.isFinite && rawMax.y > 0.0) ? max(rawMax.y, safeMinH) : 0.0
      self.maxSize = (safeMaxW > 0.0 || safeMaxH > 0.0) ? SIMD2(safeMaxW, safeMaxH) : nil
    } else {
      self.maxSize = nil
    }
    let safeW = width.isFinite ? max(width, 0.0) : 800.0
    let safeH = height.isFinite ? max(height, 0.0) : 600.0
    var clampedW = max(safeW, safeMinW)
    var clampedH = max(safeH, safeMinH)
    if let resolvedMax = self.maxSize {
      if resolvedMax.x > 0.0 {
        clampedW = min(clampedW, resolvedMax.x)
      }
      if resolvedMax.y > 0.0 {
        clampedH = min(clampedH, resolvedMax.y)
      }
    }
    self.width = clampedW
    self.height = clampedH
    self.resizable = resizable
    self.transparent = transparent
    self.decorations = decorations
    self.drawsWhileInactive = drawsWhileInactive
    self.titlebarStyle = titlebarStyle
    self.chrome = chrome
    self.scaleFactor = Self.sanitizeScale(scaleFactor)
    self.visible = visible
  }

  /// Logical viewport size in points.
  package var viewport: SIMD2<Float> {
    SIMD2(width, height)
  }

  /// Backing framebuffer width in device pixels.
  package var pixelWidth: Int {
    Self.pixelDimension(width, scale: scaleFactor)
  }

  /// Backing framebuffer height in device pixels.
  package var pixelHeight: Int {
    Self.pixelDimension(height, scale: scaleFactor)
  }

  package static func sanitizeScale(_ scale: Float) -> Float {
    (scale.isFinite && scale > 0.0) ? min(max(scale, 0.25), 16.0) : 1.0
  }

  package static func sanitizeInsets(_ insets: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: (insets.top.isFinite && insets.top > 0.0) ? insets.top : 0.0,
      leading: (insets.leading.isFinite && insets.leading > 0.0) ? insets.leading : 0.0,
      bottom: (insets.bottom.isFinite && insets.bottom > 0.0) ? insets.bottom : 0.0,
      trailing: (insets.trailing.isFinite && insets.trailing > 0.0) ? insets.trailing : 0.0
    )
  }

  package static func pixelDimension(_ logical: Float, scale: Float) -> Int {
    let raw = Double(logical) * Double(scale)
    guard raw.isFinite && raw > 0.0 else {
      return 0
    }
    return Int(min(raw.rounded(), 16_384.0))
  }
}
