private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime

// MARK: - Angle

/// Geometric 2D angle storing radians with degree conversion and arithmetic operators.
@frozen
public struct Angle: BitwiseCopyable, Sendable, Equatable, Hashable, Comparable {
  public var radians: Double

  @inlinable
  public var degrees: Double {
    get { radians * (180.0 / Double.pi) }
    set { radians = Self.sanitize(newValue * (Double.pi / 180.0)) }
  }

  public static let zero = Self(radians: 0.0)

  @inlinable
  public init() {
    self.radians = 0.0
  }

  @inlinable
  public init(radians: Double) {
    self.radians = Self.sanitize(radians)
  }

  @inlinable
  public init(degrees: Double) {
    self.radians = Self.sanitize(degrees * (Double.pi / 180.0))
  }

  @inlinable
  public static func radians(_ radians: Double) -> Self {
    Self(radians: radians)
  }

  @inlinable
  public static func degrees(_ degrees: Double) -> Self {
    Self(degrees: degrees)
  }

  @inlinable
  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.radians < rhs.radians
  }

  @inlinable
  public static prefix func - (value: Self) -> Self {
    Self(radians: -value.radians)
  }

  @inlinable
  public static func + (lhs: Self, rhs: Self) -> Self {
    Self(radians: lhs.radians + rhs.radians)
  }

  @inlinable
  public static func - (lhs: Self, rhs: Self) -> Self {
    Self(radians: lhs.radians - rhs.radians)
  }

  @inlinable
  public static func * (lhs: Self, rhs: Double) -> Self {
    Self(radians: lhs.radians * rhs)
  }

  @inlinable
  public static func * (lhs: Double, rhs: Self) -> Self {
    Self(radians: lhs * rhs.radians)
  }

  @inlinable
  public static func / (lhs: Self, rhs: Double) -> Self {
    guard rhs.isFinite && rhs != 0.0 else { return .zero }
    return Self(radians: lhs.radians / rhs)
  }

  @inlinable
  public static func += (lhs: inout Self, rhs: Self) {
    lhs = lhs + rhs
  }

  @inlinable
  public static func -= (lhs: inout Self, rhs: Self) {
    lhs = lhs - rhs
  }

  @usableFromInline
  internal static func sanitize(_ value: Double) -> Double {
    (value.isFinite && value != 0.0) ? value : 0.0
  }
}

// MARK: - Gradient, LinearGradient, RadialGradient, & AngularGradient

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

  internal var runtimeStops: [GradientStop] {
    stops.map { GradientStop(color: $0.color, location: $0.location) }
  }
}

/// Multi-stop linear color gradient usable directly as both a `View` and a `ShapeStyle`.
public struct LinearGradient: PrimitiveView, ShapeStyle, Equatable, Hashable, ViewLowerable,
  PaintedLeafView
{
  public let gradient: Gradient
  public let startPoint: UnitPoint
  public let endPoint: UnitPoint
  internal let provenance: SourceProvenance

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
    .linear(
      stops: gradient.runtimeStops,
      start: SIMD2(startPoint.x, startPoint.y),
      end: SIMD2(endPoint.x, endPoint.y)
    )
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
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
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

/// Multi-stop radial color gradient usable directly as both a `View` and a `ShapeStyle`.
public struct RadialGradient: PrimitiveView, ShapeStyle, Equatable, Hashable, ViewLowerable,
  PaintedLeafView
{
  public let gradient: Gradient
  public let center: UnitPoint
  public let startRadius: Float
  public let endRadius: Float
  internal let provenance: SourceProvenance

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
    .radialStops(
      stops: gradient.runtimeStops,
      center: SIMD2(center.x, center.y),
      startRadius: startRadius,
      endRadius: endRadius
    )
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
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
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

/// Multi-stop angular (conic) color gradient usable directly as both a `View` and a `ShapeStyle`.
public struct AngularGradient: PrimitiveView, ShapeStyle, Equatable, Hashable, ViewLowerable,
  PaintedLeafView
{
  public let gradient: Gradient
  public let center: UnitPoint
  public let startAngle: Angle
  public let endAngle: Angle
  internal let provenance: SourceProvenance

  public init(
    gradient: Gradient,
    center: UnitPoint = .center,
    startAngle: Angle = .zero,
    endAngle: Angle = .degrees(360),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.gradient = gradient
    self.center = center
    self.startAngle = startAngle
    self.endAngle = endAngle
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    colors: [Color],
    center: UnitPoint = .center,
    startAngle: Angle = .zero,
    endAngle: Angle = .degrees(360),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(colors: colors),
      center: center,
      startAngle: startAngle,
      endAngle: endAngle,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    stops: [Gradient.Stop],
    center: UnitPoint = .center,
    startAngle: Angle = .zero,
    endAngle: Angle = .degrees(360),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: Gradient(stops: stops),
      center: center,
      startAngle: startAngle,
      endAngle: endAngle,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public init(
    gradient: Gradient,
    center: UnitPoint = .center,
    angle: Angle,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      gradient: gradient,
      center: center,
      startAngle: angle,
      endAngle: angle + .degrees(360),
      fileID: fileID,
      line: line,
      column: column
    )
  }

  internal var nodeGradient: NodeGradient {
    .angular(
      stops: gradient.runtimeStops,
      center: SIMD2(center.x, center.y),
      startAngle: Float(startAngle.radians),
      endAngle: Float(endAngle.radians)
    )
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
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
    ]
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.gradient == rhs.gradient
      && lhs.center == rhs.center
      && lhs.startAngle == rhs.startAngle
      && lhs.endAngle == rhs.endAngle
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(gradient)
    hasher.combine(center)
    hasher.combine(startAngle)
    hasher.combine(endAngle)
  }
}
