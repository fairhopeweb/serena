public import SerenaCore
public import SerenaHost
public import SerenaMotion
internal import SerenaRuntime
public import SerenaText

/// High-level semantic appearance mode for `Theme` and `UIEnvironment`.
@frozen
public enum ColorScheme: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case light = 0
  case dark = 1

  /// Maps a desktop `HostTheme` preference onto Serena's semantic color scheme.
  @inlinable
  public init(_ hostTheme: HostTheme) {
    switch hostTheme {
    case .light, .highContrastLight:
      self = .light
    case .dark, .highContrastDark:
      self = .dark
    }
  }
}

/// Brand-free semantic color palette using premultiplied linear `Color.srgb(...)` neutrals
/// and perceptually uniform `OKLab`-derived accents.
@frozen
public struct Palette: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var canvas: Color
  public var surface: Color
  public var surfaceElevated: Color
  public var surfaceSubtle: Color
  public var surfaceInteractive: Color
  public var surfacePressed: Color
  public var foreground: Color
  public var foregroundMuted: Color
  public var foregroundSubtle: Color
  public var foregroundOnAccent: Color
  public var border: Color
  public var borderStrong: Color
  public var focusRing: Color
  public var accent: Color
  public var accentHover: Color
  public var accentSubtle: Color
  public var success: Color
  public var warning: Color
  public var danger: Color
  public var controlTrack: Color
  public var controlTrackActive: Color
  public var controlThumb: Color
  public var selection: Color
  public var scrim: Color

  public init(
    canvas: Color,
    surface: Color,
    surfaceElevated: Color,
    surfaceSubtle: Color,
    surfaceInteractive: Color,
    surfacePressed: Color,
    foreground: Color,
    foregroundMuted: Color,
    foregroundSubtle: Color,
    foregroundOnAccent: Color,
    border: Color,
    borderStrong: Color,
    focusRing: Color,
    accent: Color,
    accentHover: Color,
    accentSubtle: Color,
    success: Color,
    warning: Color,
    danger: Color,
    controlTrack: Color,
    controlTrackActive: Color,
    controlThumb: Color,
    selection: Color,
    scrim: Color
  ) {
    self.canvas = canvas
    self.surface = surface
    self.surfaceElevated = surfaceElevated
    self.surfaceSubtle = surfaceSubtle
    self.surfaceInteractive = surfaceInteractive
    self.surfacePressed = surfacePressed
    self.foreground = foreground
    self.foregroundMuted = foregroundMuted
    self.foregroundSubtle = foregroundSubtle
    self.foregroundOnAccent = foregroundOnAccent
    self.border = border
    self.borderStrong = borderStrong
    self.focusRing = focusRing
    self.accent = accent
    self.accentHover = accentHover
    self.accentSubtle = accentSubtle
    self.success = success
    self.warning = warning
    self.danger = danger
    self.controlTrack = controlTrack
    self.controlTrackActive = controlTrackActive
    self.controlThumb = controlThumb
    self.selection = selection
    self.scrim = scrim
  }

  /// Derives a premultiplied linear `Color` from straight perceptual `(L, a, b, alpha)` OKLab
  /// coordinates for consistent contrast across light and dark schemes.
  public static func oklab(l: Double, a: Double, b: Double, alpha: Double = 1.0) -> Color {
    let clampedAlpha = min(max(alpha, 0.0), 1.0)
    return OKLab(
      l: l * clampedAlpha,
      a: a * clampedAlpha,
      b: b * clampedAlpha,
      alpha: clampedAlpha
    ).toColor()
  }

  /// Neutral light semantic palette.
  public static let light = Palette(
    canvas: .srgb(red: 0.97, green: 0.97, blue: 0.98),
    surface: .srgb(red: 1.0, green: 1.0, blue: 1.0),
    surfaceElevated: .srgb(red: 1.0, green: 1.0, blue: 1.0),
    surfaceSubtle: .srgb(red: 0.94, green: 0.94, blue: 0.96),
    surfaceInteractive: .srgb(red: 0.91, green: 0.92, blue: 0.94),
    surfacePressed: .srgb(red: 0.85, green: 0.86, blue: 0.89),
    foreground: .srgb(red: 0.09, green: 0.10, blue: 0.12),
    foregroundMuted: .srgb(red: 0.36, green: 0.38, blue: 0.43),
    foregroundSubtle: .srgb(red: 0.54, green: 0.56, blue: 0.61),
    foregroundOnAccent: .srgb(red: 0.99, green: 0.99, blue: 1.0),
    border: .srgb(red: 0.84, green: 0.85, blue: 0.88),
    borderStrong: .srgb(red: 0.68, green: 0.70, blue: 0.75),
    focusRing: oklab(l: 0.58, a: -0.02, b: -0.18),
    accent: oklab(l: 0.55, a: -0.02, b: -0.19),
    accentHover: oklab(l: 0.50, a: -0.02, b: -0.19),
    accentSubtle: oklab(l: 0.92, a: -0.006, b: -0.045),
    success: oklab(l: 0.57, a: -0.14, b: 0.09),
    warning: oklab(l: 0.68, a: 0.06, b: 0.14),
    danger: oklab(l: 0.54, a: 0.19, b: 0.08),
    controlTrack: .srgb(red: 0.80, green: 0.82, blue: 0.86),
    controlTrackActive: oklab(l: 0.57, a: -0.14, b: 0.09),
    controlThumb: .srgb(red: 1.0, green: 1.0, blue: 1.0),
    selection: oklab(l: 0.60, a: -0.02, b: -0.18, alpha: 0.24),
    scrim: .srgb(red: 0.04, green: 0.05, blue: 0.07, alpha: 0.42)
  )

  /// Neutral dark semantic palette.
  public static let dark = Palette(
    canvas: .srgb(red: 0.08, green: 0.08, blue: 0.10),
    surface: .srgb(red: 0.12, green: 0.13, blue: 0.15),
    surfaceElevated: .srgb(red: 0.16, green: 0.17, blue: 0.20),
    surfaceSubtle: .srgb(red: 0.11, green: 0.11, blue: 0.13),
    surfaceInteractive: .srgb(red: 0.19, green: 0.20, blue: 0.24),
    surfacePressed: .srgb(red: 0.25, green: 0.26, blue: 0.31),
    foreground: .srgb(red: 0.95, green: 0.96, blue: 0.98),
    foregroundMuted: .srgb(red: 0.69, green: 0.71, blue: 0.76),
    foregroundSubtle: .srgb(red: 0.50, green: 0.52, blue: 0.58),
    foregroundOnAccent: .srgb(red: 0.06, green: 0.07, blue: 0.10),
    border: .srgb(red: 0.24, green: 0.25, blue: 0.29),
    borderStrong: .srgb(red: 0.36, green: 0.38, blue: 0.44),
    focusRing: oklab(l: 0.72, a: -0.02, b: -0.16),
    accent: oklab(l: 0.68, a: -0.02, b: -0.17),
    accentHover: oklab(l: 0.73, a: -0.02, b: -0.16),
    accentSubtle: oklab(l: 0.26, a: -0.01, b: -0.06),
    success: oklab(l: 0.70, a: -0.15, b: 0.10),
    warning: oklab(l: 0.78, a: 0.05, b: 0.14),
    danger: oklab(l: 0.66, a: 0.18, b: 0.08),
    controlTrack: .srgb(red: 0.26, green: 0.28, blue: 0.33),
    controlTrackActive: oklab(l: 0.70, a: -0.15, b: 0.10),
    controlThumb: .srgb(red: 0.98, green: 0.98, blue: 0.99),
    selection: oklab(l: 0.68, a: -0.02, b: -0.17, alpha: 0.32),
    scrim: .srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.62)
  )
}

/// Semantic typography scale bound to `SerenaText.TextStyle`.
public struct Typography: Sendable, Equatable, Hashable {
  public var display: TextStyle
  public var headline: TextStyle
  public var title: TextStyle
  public var body: TextStyle
  public var callout: TextStyle
  public var caption: TextStyle
  public var mono: TextStyle

  public init(
    display: TextStyle,
    headline: TextStyle,
    title: TextStyle,
    body: TextStyle,
    callout: TextStyle,
    caption: TextStyle,
    mono: TextStyle
  ) {
    self.display = display
    self.headline = headline
    self.title = title
    self.body = body
    self.callout = callout
    self.caption = caption
    self.mono = mono
  }

  /// Builds a semantic typography scale tinted for `palette`.
  public static func standard(for palette: Palette) -> Typography {
    Typography(
      display: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 32,
        weight: .bold,
        color: palette.foreground,
        lineHeightMultiple: 1.15
      ),
      headline: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 22,
        weight: .bold,
        color: palette.foreground,
        lineHeightMultiple: 1.2
      ),
      title: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 17,
        weight: .semiBold,
        color: palette.foreground,
        lineHeightMultiple: 1.25
      ),
      body: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 14,
        weight: .regular,
        color: palette.foreground,
        lineHeightMultiple: 1.35
      ),
      callout: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 13,
        weight: .medium,
        color: palette.foregroundMuted,
        lineHeightMultiple: 1.3
      ),
      caption: TextStyle(
        fontFamily: "SerenaSans",
        fontSize: 11,
        weight: .regular,
        color: palette.foregroundSubtle,
        lineHeightMultiple: 1.3
      ),
      mono: TextStyle(
        fontFamily: "SerenaMono",
        fontSize: 13,
        weight: .regular,
        color: palette.foreground,
        lineHeightMultiple: 1.35
      )
    )
  }
}

/// Corner radius scale in logical points.
@frozen
public struct Radii: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var none: Float
  public var xs: Float
  public var sm: Float
  public var md: Float
  public var lg: Float
  public var xl: Float
  public var pill: Float

  public static let standard = Radii(none: 0, xs: 4, sm: 6, md: 10, lg: 14, xl: 20, pill: 9_999)

  @inlinable
  public init(
    none: Float = 0,
    xs: Float = 4,
    sm: Float = 6,
    md: Float = 10,
    lg: Float = 14,
    xl: Float = 20,
    pill: Float = 9_999
  ) {
    self.none = none
    self.xs = xs
    self.sm = sm
    self.md = md
    self.lg = lg
    self.xl = xl
    self.pill = pill
  }
}

/// Spatial rhythm scale in logical points.
@frozen
public struct Spacing: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var xxs: Float
  public var xs: Float
  public var sm: Float
  public var md: Float
  public var lg: Float
  public var xl: Float
  public var xxl: Float

  public static let standard = Spacing(xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32)

  @inlinable
  public init(
    xxs: Float = 2,
    xs: Float = 4,
    sm: Float = 8,
    md: Float = 12,
    lg: Float = 16,
    xl: Float = 24,
    xxl: Float = 32
  ) {
    self.xxs = xxs
    self.xs = xs
    self.sm = sm
    self.md = md
    self.lg = lg
    self.xl = xl
    self.xxl = xxl
  }
}

/// Shadow parameters representing one elevation level.
@frozen
public struct ElevationToken: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var color: Color
  public var sigma: Float
  public var offset: SIMD2<Float>

  public static let none = ElevationToken(color: .clear, sigma: 0, offset: .zero)

  @inlinable
  public init(color: Color, sigma: Float, offset: SIMD2<Float>) {
    self.color = color
    self.sigma = sigma
    self.offset = offset
  }
}

/// Semantic elevation scale for cards, controls, and overlays.
@frozen
public struct Elevation: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var none: ElevationToken
  public var sm: ElevationToken
  public var md: ElevationToken
  public var lg: ElevationToken

  public static let light = Elevation(
    none: .none,
    sm: ElevationToken(
      color: .srgb(red: 0.04, green: 0.05, blue: 0.08, alpha: 0.10),
      sigma: 3,
      offset: SIMD2(0, 1)
    ),
    md: ElevationToken(
      color: .srgb(red: 0.04, green: 0.05, blue: 0.08, alpha: 0.14),
      sigma: 8,
      offset: SIMD2(0, 4)
    ),
    lg: ElevationToken(
      color: .srgb(red: 0.04, green: 0.05, blue: 0.08, alpha: 0.20),
      sigma: 16,
      offset: SIMD2(0, 10)
    )
  )

  public static let dark = Elevation(
    none: .none,
    sm: ElevationToken(
      color: .srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.28),
      sigma: 4,
      offset: SIMD2(0, 1)
    ),
    md: ElevationToken(
      color: .srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.38),
      sigma: 10,
      offset: SIMD2(0, 5)
    ),
    lg: ElevationToken(
      color: .srgb(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.50),
      sigma: 20,
      offset: SIMD2(0, 12)
    )
  )

  @inlinable
  public init(
    none: ElevationToken = .none,
    sm: ElevationToken,
    md: ElevationToken,
    lg: ElevationToken
  ) {
    self.none = none
    self.sm = sm
    self.md = md
    self.lg = lg
  }
}

/// Semantic motion curves and presence transitions.
@frozen
public struct MotionTokens: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var micro: MotionCurve
  public var standard: MotionCurve
  public var expressive: MotionCurve
  public var smooth: MotionCurve
  public var fade: Transition
  public var panel: Transition

  public static let `default` = MotionTokens(
    micro: .spring(Spring(duration: 0.18, bounce: 0.0)),
    standard: .spring(.snappy),
    expressive: .spring(.bouncy),
    smooth: .spring(.smooth),
    fade: .fade,
    panel: Transition(
      opacity: 0.0,
      scale: 0.96,
      offset: SIMD2(0.0, 6.0),
      enterCurve: .spring(.snappy),
      exitCurve: .spring(.snappy)
    )
  )

  @inlinable
  public init(
    micro: MotionCurve,
    standard: MotionCurve,
    expressive: MotionCurve,
    smooth: MotionCurve,
    fade: Transition,
    panel: Transition
  ) {
    self.micro = micro
    self.standard = standard
    self.expressive = expressive
    self.smooth = smooth
    self.fade = fade
    self.panel = panel
  }
}

/// Complete brand-free semantic design token bundle.
public struct Theme: Sendable, Equatable, Hashable {
  public var colorScheme: ColorScheme
  public var palette: Palette
  public var typography: Typography
  public var radii: Radii
  public var spacing: Spacing
  public var elevation: Elevation
  public var motion: MotionTokens

  public init(
    colorScheme: ColorScheme,
    palette: Palette,
    typography: Typography? = nil,
    radii: Radii = .standard,
    spacing: Spacing = .standard,
    elevation: Elevation? = nil,
    motion: MotionTokens = .default
  ) {
    self.colorScheme = colorScheme
    self.palette = palette
    self.typography = typography ?? .standard(for: palette)
    self.radii = radii
    self.spacing = spacing
    self.elevation = elevation ?? (colorScheme == .dark ? .dark : .light)
    self.motion = motion
  }

  /// Neutral light preset.
  public static let light = Theme(colorScheme: .light, palette: .light)

  /// Neutral dark preset.
  public static let dark = Theme(colorScheme: .dark, palette: .dark)

  /// Returns the neutral preset matching `scheme`.
  public static func preset(for scheme: ColorScheme) -> Theme {
    switch scheme {
    case .light:
      return .light
    case .dark:
      return .dark
    }
  }
}

/// Immutable environment values propagated during `@AppActor` view evaluation and lowering.
public struct UIEnvironment: Sendable, Equatable {
  public var values: EnvironmentValues

  /// Current active environment during `@AppActor` view evaluation.
  @AppActor
  public internal(set) static var current = UIEnvironment()

  public init(
    theme: Theme = .light,
    colorScheme: ColorScheme? = nil,
    reducedMotion: Bool = false,
    viewportSize: SIMD2<Float> = SIMD2(800, 600)
  ) {
    self.values = EnvironmentValues(
      theme: theme,
      colorScheme: colorScheme,
      reducedMotion: reducedMotion,
      viewportSize: viewportSize
    )
  }

  public var theme: Theme {
    get { values.theme }
    set { values.theme = newValue }
  }

  public var colorScheme: ColorScheme {
    get { values.colorScheme }
    set { values.colorScheme = newValue }
  }

  public var reducedMotion: Bool {
    get { values.reducedMotion }
    set { values.reducedMotion = newValue }
  }

  public var viewportSize: SIMD2<Float> {
    get { values.viewportSize }
    set { values.viewportSize = EnvironmentValues.sanitizeViewport(newValue) }
  }

  /// Executes `body` on `@AppActor` with `self` installed as `UIEnvironment.current`.
  @AppActor
  internal func withActive<T>(_ body: () throws -> T) rethrows -> T {
    let previous = Self.current
    Self.current = self
    defer { Self.current = previous }
    return try body()
  }
}
