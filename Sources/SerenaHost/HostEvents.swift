/// Cross-platform windowing, input, IME, and overlay configuration primitives for `SerenaHost`.

public import SerenaCore
public import SerenaLayout

/// Native desktop titlebar chrome style requested when creating or updating a window.
@frozen
public enum TitlebarStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case standard = 0
  case unified = 1
  case hiddenTitleBar = 2
}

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

/// Bitmask of active keyboard modifier keys.
@frozen
public struct KeyModifiers: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let shift = Self(rawValue: 1 << 0)
  public static let control = Self(rawValue: 1 << 1)
  public static let alt = Self(rawValue: 1 << 2)
  public static let meta = Self(rawValue: 1 << 3)
  public static let capsLock = Self(rawValue: 1 << 4)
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

/// Platform-independent logical key code.
@frozen
public enum KeyCode: UInt16, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case a = 0
  case b = 1
  case c = 2
  case d = 3
  case e = 4
  case f = 5
  case g = 6
  case h = 7
  case i = 8
  case j = 9
  case k = 10
  case l = 11
  case m = 12
  case n = 13
  case o = 14
  case p = 15
  case q = 16
  case r = 17
  case s = 18
  case t = 19
  case u = 20
  case v = 21
  case w = 22
  case x = 23
  case y = 24
  case z = 25
  case digit0 = 26
  case digit1 = 27
  case digit2 = 28
  case digit3 = 29
  case digit4 = 30
  case digit5 = 31
  case digit6 = 32
  case digit7 = 33
  case digit8 = 34
  case digit9 = 35
  case arrowUp = 36
  case arrowDown = 37
  case arrowLeft = 38
  case arrowRight = 39
  case enter = 40
  case escape = 41
  case tab = 42
  case backspace = 43
  case delete = 44
  case home = 45
  case end = 46
  case pageUp = 47
  case pageDown = 48
  case space = 49
  case f1 = 50
  case f2 = 51
  case f3 = 52
  case f4 = 53
  case f5 = 54
  case f6 = 55
  case f7 = 56
  case f8 = 57
  case f9 = 58
  case f10 = 59
  case f11 = 60
  case f12 = 61
  case unknown = 255
}

/// Keyboard press or release event carrying optional committed text.
public struct KeyEvent: Sendable, Equatable, Hashable {
  public var code: KeyCode
  public var text: String?
  public var modifiers: KeyModifiers
  public var isRepeat: Bool
  public var isDown: Bool
  public var timestamp: Double

  public init(
    code: KeyCode,
    text: String? = nil,
    modifiers: KeyModifiers = [],
    isRepeat: Bool = false,
    isDown: Bool = true,
    timestamp: Double = 0.0
  ) {
    self.code = code
    self.text = text
    self.modifiers = modifiers
    self.isRepeat = isRepeat
    self.isDown = isDown
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

/// Phase of a scroll gesture or discrete wheel tick.
@frozen
public enum ScrollPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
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
  public var phase: ScrollPhase
  public var momentumPhase: ScrollMomentumPhase
  public var isPrecise: Bool
  public var hasNativePhases: Bool
  public var modifiers: KeyModifiers
  public var timestamp: Double

  @inlinable
  public init(
    position: SIMD2<Float>,
    delta: SIMD2<Float>,
    phase: ScrollPhase = .changed,
    momentumPhase: ScrollMomentumPhase = .none,
    isPrecise: Bool = true,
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
    self.hasNativePhases = hasNativePhases
    self.modifiers = modifiers
    self.timestamp = timestamp.isFinite ? timestamp : 0.0
  }
}

/// Input Method Editor composition event delivered by the host shell.
public enum IMEHostEvent: Sendable, Equatable, Hashable {
  case preedit(String, Range<Int>)
  case commit(String)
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
  public var text: String?
  public var position: SIMD2<Float>

  public init(
    paths: [String] = [],
    text: String? = nil,
    position: SIMD2<Float> = .zero
  ) {
    self.paths = paths
    self.text = text
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0.0,
      position.y.isFinite ? position.y : 0.0
    )
  }
}

/// Pinch-to-zoom magnification gesture event in logical window coordinates.
@frozen
public struct MagnifyEvent: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var delta: Float
  public var position: SIMD2<Float>

  @inlinable
  public init(delta: Float, position: SIMD2<Float> = .zero) {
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
  case scroll(ScrollEvent)
  case ime(IMEHostEvent)
  case resize(width: Float, height: Float)
  case scaleChange(Float)
  case focusChange(Bool)
  case closeRequested
  case themeChange(HostTheme)
  case fileDrop(FileDropEvent)
  case magnify(MagnifyEvent)
  case safeAreaChange(EdgeInsets)
  case liveResizeChange(Bool)
  case scenePhaseChange(ScenePhase)
  case openURL(String)
}

/// Portable top-level window creation parameters.
public struct WindowConfig: Sendable, Equatable, Hashable {
  public var title: String
  public var width: Float
  public var height: Float
  public var minSize: SIMD2<Float>
  public var maxSize: SIMD2<Float>?
  public var resizable: Bool
  public var transparent: Bool
  public var decorations: Bool
  public var titlebarStyle: TitlebarStyle
  public var scaleFactor: Float
  public var visible: Bool

  public init(
    title: String = "Serena",
    width: Float = 800.0,
    height: Float = 600.0,
    minSize: SIMD2<Float> = SIMD2(160.0, 120.0),
    maxSize: SIMD2<Float>? = nil,
    resizable: Bool = true,
    transparent: Bool = false,
    decorations: Bool = true,
    titlebarStyle: TitlebarStyle = .standard,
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
    self.titlebarStyle = titlebarStyle
    self.scaleFactor = Self.sanitizeScale(scaleFactor)
    self.visible = visible
  }

  /// Logical viewport size in points.
  public var viewport: SIMD2<Float> {
    SIMD2(width, height)
  }

  /// Backing framebuffer width in device pixels.
  public var pixelWidth: Int {
    Self.pixelDimension(width, scale: scaleFactor)
  }

  /// Backing framebuffer height in device pixels.
  public var pixelHeight: Int {
    Self.pixelDimension(height, scale: scaleFactor)
  }

  internal static func sanitizeScale(_ scale: Float) -> Float {
    (scale.isFinite && scale > 0.0) ? min(max(scale, 0.25), 16.0) : 1.0
  }

  internal static func sanitizeInsets(_ insets: EdgeInsets) -> EdgeInsets {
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

/// Z-layer plane matching Wayland `wlr-layer-shell` (`zwlr_layer_shell_v1_layer`).
@frozen
public enum OverlayLayer: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case background = 0
  case bottom = 1
  case top = 2
  case overlay = 3
}

/// Screen edge anchors matching `zwlr_layer_surface_v1_anchor` bit values.
@frozen
public struct OverlayAnchors: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt8

  @inlinable
  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let top = Self(rawValue: 1 << 0)
  public static let bottom = Self(rawValue: 1 << 1)
  public static let left = Self(rawValue: 1 << 2)
  public static let right = Self(rawValue: 1 << 3)
  public static let all: Self = [.top, .bottom, .left, .right]
}

/// Portable overlay surface specification modeling Wayland `wlr-layer-shell`, X11
/// override-redirect, macOS `NSPanel`, Win32 `WS_EX_NOACTIVATE`, and floating HUD surfaces.
@frozen
public struct OverlaySpec: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var layer: OverlayLayer
  public var anchors: OverlayAnchors
  public var exclusiveZone: Int32
  public var nonActivating: Bool
  public var passThroughPointer: Bool
  public var cornerRadius: Float
  public var behindWindowMaterial: BehindWindowMaterial
  public var windowLevel: OverlayWindowLevel
  public var canBecomeKey: Bool

  @inlinable
  public init(
    layer: OverlayLayer = .overlay,
    anchors: OverlayAnchors = [],
    exclusiveZone: Int32 = 0,
    nonActivating: Bool = true,
    passThroughPointer: Bool = false,
    cornerRadius: Float = 0.0,
    behindWindowMaterial: BehindWindowMaterial = .none,
    windowLevel: OverlayWindowLevel = .overlay,
    canBecomeKey: Bool = false
  ) {
    self.layer = layer
    self.anchors = anchors
    self.exclusiveZone = exclusiveZone
    self.nonActivating = nonActivating
    self.passThroughPointer = passThroughPointer
    self.cornerRadius = cornerRadius.isFinite ? max(cornerRadius, 0.0) : 0.0
    self.behindWindowMaterial = behindWindowMaterial
    self.windowLevel = windowLevel
    self.canBecomeKey = canBecomeKey
  }

  /// Non-activating click-through HUD pinned in the top-most overlay plane.
  public static let floatingHUD = Self(
    layer: .overlay,
    anchors: [.top, .right],
    exclusiveZone: 0,
    nonActivating: true,
    passThroughPointer: true,
    cornerRadius: 12.0,
    behindWindowMaterial: .hudWindow,
    windowLevel: .overlay,
    canBecomeKey: false
  )

  /// Non-activating translucent floating command palette that accepts keyboard input on demand.
  public static let commandPalette = Self(
    layer: .overlay,
    anchors: [],
    exclusiveZone: 0,
    nonActivating: true,
    passThroughPointer: false,
    cornerRadius: 14.0,
    behindWindowMaterial: .hudWindow,
    windowLevel: .floating,
    canBecomeKey: true
  )
}
