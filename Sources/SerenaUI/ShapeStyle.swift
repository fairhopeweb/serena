private import SerenaA11y
public import SerenaCore
private import SerenaLayout
public import SerenaRuntime

// MARK: - ShapeStyle Protocol & Concrete Resolution

/// Concrete GPU-ready paint resolved from any `ShapeStyle` against `EnvironmentValues`.
@frozen
public enum ResolvedShapeStyle: BitwiseCopyable, Sendable, Equatable, Hashable {
  case color(Color)
  case gradient(NodeGradient)

  /// Primary representative color used by text and template-mode images.
  @inlinable
  internal var primaryColor: Color {
    switch self {
    case .color(let color):
      return color
    case .gradient(.vertical(let top, _)):
      return top
    case .gradient(.radial(let inner, _)):
      return inner
    }
  }
}

/// Paint style resolved dynamically against active `EnvironmentValues` during `@AppActor` lowering.
public protocol ShapeStyle: Sendable {
  @AppActor
  func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle
}

/// Type-erased `ShapeStyle` preserving value equality when the wrapped style is `Equatable`.
///
/// Backed by a single immutable reference box so `AnyShapeStyle` and `AnyShapeStyle?` occupy one
/// pointer word on lowering stacks.
public struct AnyShapeStyle: ShapeStyle, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any ShapeStyle
    let resolver: @AppActor @Sendable (EnvironmentValues) -> ResolvedShapeStyle

    init<S: ShapeStyle>(_ style: S) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.resolver = { env in style.resolve(in: env) }
    }
  }

  private let storage: Storage

  public init<S: ShapeStyle>(_ style: S) {
    if let existing = style as? AnyShapeStyle {
      self = existing
      return
    }
    self.storage = Storage(style)
  }

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    storage.resolver(environment)
  }

  internal var concreteColor: Color? {
    storage.boxed as? Color
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    guard let lhsEq = lhs.storage.boxed as? any Equatable else { return false }
    return Self.openEqual(lhsEq, rhs.storage.boxed)
  }

  private static func openEqual<T: Equatable>(_ lhs: T, _ rhs: any ShapeStyle) -> Bool {
    guard let rhsTyped = rhs as? T else { return false }
    return lhs == rhsTyped
  }
}

// MARK: - Semantic ShapeStyle Tokens

/// Foreground hierarchy token resolved dynamically from `EnvironmentValues.theme.palette`.
@frozen
public struct HierarchicalShapeStyle:
  ShapeStyle, BitwiseCopyable, Sendable, Equatable, Hashable
{
  @usableFromInline
  internal let rawLevel: UInt8

  @inlinable
  internal init(rawLevel: UInt8) {
    self.rawLevel = rawLevel
  }

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    let palette = environment.theme.palette
    switch rawLevel {
    case 0:
      return .color(palette.foreground)
    case 1:
      return .color(palette.foregroundMuted)
    default:
      return .color(palette.foregroundSubtle)
    }
  }
}

/// Semantic accent/tint style resolving `environment.tintColor ?? theme.palette.accent`.
@frozen
public struct TintShapeStyle: ShapeStyle, BitwiseCopyable, Sendable, Equatable, Hashable {
  @inlinable
  public init() {}

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    .color(environment.tintColor ?? environment.theme.palette.accent)
  }
}

/// Semantic canvas background style resolving `environment.theme.palette.canvas`.
@frozen
public struct BackgroundStyle: ShapeStyle, BitwiseCopyable, Sendable, Equatable, Hashable {
  @inlinable
  public init() {}

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    .color(environment.theme.palette.canvas)
  }
}

extension ShapeStyle where Self == HierarchicalShapeStyle {
  public static var primary: HierarchicalShapeStyle { HierarchicalShapeStyle(rawLevel: 0) }
  public static var secondary: HierarchicalShapeStyle { HierarchicalShapeStyle(rawLevel: 1) }
  public static var tertiary: HierarchicalShapeStyle { HierarchicalShapeStyle(rawLevel: 2) }
}

extension ShapeStyle where Self == TintShapeStyle {
  public static var tint: TintShapeStyle { TintShapeStyle() }
  public static var accentColor: TintShapeStyle { TintShapeStyle() }
}

extension ShapeStyle where Self == BackgroundStyle {
  public static var background: BackgroundStyle { BackgroundStyle() }
}

extension ShapeStyle where Self == Color {
  public static var clear: Color { .clear }
  public static var black: Color { .black }
  public static var white: Color { .white }
  public static var red: Color { .red }
  public static var orange: Color { .orange }
  public static var yellow: Color { .yellow }
  public static var green: Color { .green }
  public static var mint: Color { .mint }
  public static var teal: Color { .teal }
  public static var cyan: Color { .cyan }
  public static var blue: Color { .blue }
  public static var indigo: Color { .indigo }
  public static var purple: Color { .purple }
  public static var pink: Color { .pink }
  public static var brown: Color { .brown }
  public static var gray: Color { .gray }

  public static func srgb(
    red: Float,
    green: Float,
    blue: Float,
    alpha: Float = 1.0
  ) -> Color {
    Color.srgb(red: red, green: green, blue: blue, alpha: alpha)
  }
}

// MARK: - Color Conformance to ShapeStyle & View

extension Color: ShapeStyle {
  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    _ = environment
    return .color(self)
  }
}

extension Color: PrimitiveView, ViewLowerable, PaintedLeafView {
  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    base.visual.background = self
    base.assigned.insert(.background)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: SourceProvenance()
      )
    ]
  }
}

// MARK: - Gradient, LinearGradient, & RadialGradient

/// Ordered color stops describing a multi-point gradient ramp.
public struct Gradient: Sendable, Equatable, Hashable {
  /// Single color stop at a normalized `0...1` position.
  @frozen
  public struct Stop: BitwiseCopyable, Sendable, Equatable, Hashable {
    public var color: Color
    public var location: Float

    @inlinable
    public init(color: Color, location: Float) {
      self.color = color
      self.location = location.isFinite ? min(max(location, 0), 1) : 0
    }
  }

  public var stops: [Stop]

  public init(stops: [Stop]) {
    self.stops = stops
  }

  public init(colors: [Color]) {
    if colors.isEmpty {
      self.stops = []
    } else if colors.count == 1 {
      self.stops = [Stop(color: colors[0], location: 0)]
    } else {
      let denom = Float(colors.count - 1)
      self.stops = colors.enumerated().map { idx, color in
        Stop(color: color, location: Float(idx) / denom)
      }
    }
  }

  internal var endpointColors: (first: Color, last: Color) {
    guard let first = stops.first?.color else {
      return (.clear, .clear)
    }
    return (first, stops.last?.color ?? first)
  }
}

/// Linear color gradient usable directly as both a `View` and a `ShapeStyle`.
public struct LinearGradient: PrimitiveView, ShapeStyle, Equatable, Hashable, ViewLowerable,
  PaintedLeafView
{
  public let gradient: Gradient
  public let startPoint: UnitPoint
  public let endPoint: UnitPoint
  public let provenance: SourceProvenance

  public init(
    gradient: Gradient,
    startPoint: UnitPoint,
    endPoint: UnitPoint,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.gradient = gradient
    self.startPoint = startPoint
    self.endPoint = endPoint
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    colors: [Color],
    startPoint: UnitPoint,
    endPoint: UnitPoint,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(colors: colors),
      startPoint: startPoint,
      endPoint: endPoint,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    stops: [Gradient.Stop],
    startPoint: UnitPoint,
    endPoint: UnitPoint,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(stops: stops),
      startPoint: startPoint,
      endPoint: endPoint,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  internal var nodeGradient: NodeGradient {
    let (first, last) = gradient.endpointColors
    if startPoint.y > endPoint.y {
      return .vertical(top: last, bottom: first)
    }
    return .vertical(top: first, bottom: last)
  }

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    _ = environment
    return .gradient(nodeGradient)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    base.visual.gradient = nodeGradient
    base.assigned.insert(.gradient)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.gradient == rhs.gradient
      && lhs.startPoint == rhs.startPoint
      && lhs.endPoint == rhs.endPoint
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(gradient)
    hasher.combine(startPoint)
    hasher.combine(endPoint)
  }
}

/// Radial color gradient usable directly as both a `View` and a `ShapeStyle`.
public struct RadialGradient: PrimitiveView, ShapeStyle, Equatable, Hashable, ViewLowerable,
  PaintedLeafView
{
  public let gradient: Gradient
  public let center: UnitPoint
  public let startRadius: Float
  public let endRadius: Float
  public let provenance: SourceProvenance

  public init(
    gradient: Gradient,
    center: UnitPoint,
    startRadius: Float,
    endRadius: Float,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.gradient = gradient
    self.center = center
    self.startRadius = startRadius.isFinite ? max(startRadius, 0) : 0
    self.endRadius = endRadius.isFinite ? max(endRadius, 0) : 0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    colors: [Color],
    center: UnitPoint,
    startRadius: Float,
    endRadius: Float,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(colors: colors),
      center: center,
      startRadius: startRadius,
      endRadius: endRadius,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    stops: [Gradient.Stop],
    center: UnitPoint,
    startRadius: Float,
    endRadius: Float,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(stops: stops),
      center: center,
      startRadius: startRadius,
      endRadius: endRadius,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  internal var nodeGradient: NodeGradient {
    let (inner, outer) = gradient.endpointColors
    return .radial(inner: inner, outer: outer)
  }

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    _ = environment
    return .gradient(nodeGradient)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    base.visual.gradient = nodeGradient
    base.assigned.insert(.gradient)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.gradient == rhs.gradient
      && lhs.center == rhs.center
      && lhs.startRadius == rhs.startRadius
      && lhs.endRadius == rhs.endRadius
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(gradient)
    hasher.combine(center)
    hasher.combine(startRadius)
    hasher.combine(endRadius)
  }
}

private enum ShapeStyleViewHelper {
  @AppActor
  static func flexibleBoxPatch(
    overlay: StylePatch?,
    session: LoweringSession
  ) -> StylePatch {
    var base = StylePatch()
    base.role = .generic
    let hasW = overlay?.assigned.contains(.width) == true
    let hasH = overlay?.assigned.contains(.height) == true
    if session.containerDepth == 0 {
      if !hasW { base.layout.width = .percent(1.0) }
      if !hasH { base.layout.height = .percent(1.0) }
    } else if !hasW && !hasH {
      base.layout.flexGrow = 1
      base.layout.alignSelf = .stretch
    } else if !hasW {
      if session.parentStackAxis == .horizontal {
        base.layout.flexGrow = 1
      } else {
        base.layout.alignSelf = .stretch
      }
    } else if !hasH {
      if session.parentStackAxis == .horizontal {
        base.layout.alignSelf = .stretch
      } else {
        base.layout.flexGrow = 1
      }
    }
    return base
  }
}
