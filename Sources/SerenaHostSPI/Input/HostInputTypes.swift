package import SerenaLayout

/// Native desktop titlebar chrome style requested when creating or updating a window.
@frozen
public enum TitlebarStyle: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case standard = 0
  case unified = 1
  case hiddenTitleBar = 2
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
  case minus = 62
  case equal = 63
  case leftBracket = 64
  case rightBracket = 65
  case backslash = 66
  case nonUSBackslash = 67
  case semicolon = 68
  case quote = 69
  case grave = 70
  case comma = 71
  case period = 72
  case slash = 73
  case capsLock = 74
  case numpadEnter = 75
  case numpadPlus = 76
  case numpadMinus = 77
  case numpadMultiply = 78
  case numpadDivide = 79
  case numpadDecimal = 80
  case unknown = 255
}

/// Side-specific modifier key identity supporting hold-to-talk and modifier double-tap triggers.
@frozen
public enum ModifierKeySide:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case leftShift = 0
  case rightShift = 1
  case leftControl = 2
  case rightControl = 3
  case leftAlt = 4
  case rightAlt = 5
  case leftMeta = 6
  case rightMeta = 7
  case function = 8
}

/// Native window elevation level requested for a floating overlay or panel.
@frozen
public enum OverlayWindowLevel:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case floating = 0
  case status = 1
  case overlay = 2
}

/// Automatic content-driven window sizing policy applied after layout commits.
@frozen
public enum ContentSizing:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case fit = 1
  case fitHeight = 2
  case fitWidth = 3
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
  public var hasShadow: Bool
  public var constrainToScreen: Bool
  public var collectionBehavior: OverlayCollectionBehavior
  private var opacity: Float
  public var alpha: Float {
    get { opacity }
    set { opacity = newValue.isFinite ? min(max(newValue, 0), 1) : 1 }
  }

  public init(
    layer: OverlayLayer = .overlay,
    anchors: OverlayAnchors = [],
    exclusiveZone: Int32 = 0,
    nonActivating: Bool = true,
    passThroughPointer: Bool = false,
    cornerRadius: Float = 0.0,
    behindWindowMaterial: BehindWindowMaterial = .none,
    windowLevel: OverlayWindowLevel = .overlay,
    canBecomeKey: Bool = false,
    hasShadow: Bool = true,
    constrainToScreen: Bool = true,
    collectionBehavior: OverlayCollectionBehavior = .floating,
    alpha: Float = 1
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
    self.hasShadow = hasShadow
    self.constrainToScreen = constrainToScreen
    self.collectionBehavior = collectionBehavior
    self.opacity = alpha.isFinite ? min(max(alpha, 0), 1) : 1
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

/// Sanitized desktop window frame in logical screen coordinates (top-left origin).
@frozen
package struct WindowFrame: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Float
  package var y: Float
  package var width: Float
  package var height: Float

  @inlinable
  package init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x.isFinite ? x : 0.0
    self.y = y.isFinite ? y : 0.0
    self.width = width.isFinite ? max(width, 0.0) : 0.0
    self.height = height.isFinite ? max(height, 0.0) : 0.0
  }

  @inlinable
  package init(_ rect: LayoutRect) {
    self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  @inlinable
  package var layoutRect: LayoutRect {
    LayoutRect(x: x, y: y, width: width, height: height)
  }
}

/// Sanitized collection of interactive hit-test rectangles for regional click-through overlays.
///
/// Empty regions mean the overlay uses its default `passThroughPointer` policy; non-empty regions
/// accept pointer events strictly inside the union of `rects` and pass through elsewhere.
package struct InputRegionRects: Sendable, Equatable, Hashable, ExpressibleByArrayLiteral {
  package let rects: [LayoutRect]

  package init(_ rects: [LayoutRect] = []) {
    var sanitized: [LayoutRect] = []
    sanitized.reserveCapacity(rects.count)
    for rect in rects {
      guard rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
        rect.width > 0.0 && rect.height > 0.0
      else {
        continue
      }
      sanitized.append(rect)
    }
    self.rects = sanitized
  }

  package init(arrayLiteral elements: LayoutRect...) {
    self.init(elements)
  }

  package var isEmpty: Bool { rects.isEmpty }
  package var count: Int { rects.count }

  /// Returns `true` when `(x, y)` in logical window points lies inside any interactive rectangle.
  package func contains(x: Float, y: Float) -> Bool {
    guard x.isFinite && y.isFinite else { return false }
    for rect in rects {
      if x >= rect.x && x < (rect.x + rect.width) && y >= rect.y && y < (rect.y + rect.height) {
        return true
      }
    }
    return false
  }
}

/// Raw macOS scroll phase value captured from `NSEvent.phase`.
@frozen
package enum MacScrollPhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case none = 0
  case mayBegin = 1
  case began = 2
  case changed = 3
  case ended = 4
  case cancelled = 5
  case stationary = 6
}

/// Raw macOS scroll momentum phase value captured from `NSEvent.momentumPhase`.
@frozen
package enum MacScrollMomentumPhase:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case none = 0
  case began = 1
  case changed = 2
  case ended = 3
  case cancelled = 4
}

/// Pure-Swift scroll sample captured by `SerenaMacWindow` and translated by `SerenaHost`.
@frozen
package struct MacScrollSample: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Float
  package var y: Float
  package var deltaX: Float
  package var deltaY: Float
  package var phase: UInt8
  package var momentumPhase: UInt8
  package var isPrecise: Bool
  package var isDirectionInvertedFromDevice: Bool
  package var modifiers: UInt8
  package var velocity: SIMD2<Float>
  package var timestamp: Double

  @inlinable
  package init(
    x: Float = 0.0,
    y: Float = 0.0,
    deltaX: Float = 0.0,
    deltaY: Float = 0.0,
    phase: UInt8 = 0,
    momentumPhase: UInt8 = 0,
    isPrecise: Bool = true,
    isDirectionInvertedFromDevice: Bool = false,
    velocity: SIMD2<Float> = .zero,
    modifiers: UInt8 = 0,
    timestamp: Double = 0.0
  ) {
    self.x = x
    self.y = y
    self.deltaX = deltaX
    self.deltaY = deltaY
    self.phase = phase
    self.momentumPhase = momentumPhase
    self.isPrecise = isPrecise
    self.isDirectionInvertedFromDevice = isDirectionInvertedFromDevice
    self.velocity = velocity
    self.modifiers = modifiers
    self.timestamp = timestamp
  }
}
