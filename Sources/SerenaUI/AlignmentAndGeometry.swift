private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

// MARK: - Alignment Types

/// Horizontal alignment along the leading-to-trailing axis.
@frozen
public enum HorizontalAlignment:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case leading = 0
  case center = 1
  case trailing = 2

  @inlinable
  internal var alignItems: AlignItems {
    switch self {
    case .leading: .start
    case .center: .center
    case .trailing: .end
    }
  }

  @inlinable
  internal var justifyContent: JustifyContent {
    switch self {
    case .leading: .start
    case .center: .center
    case .trailing: .end
    }
  }
}

/// Vertical alignment along the top-to-bottom axis.
@frozen
public enum VerticalAlignment:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case top = 0
  case center = 1
  case bottom = 2
  case firstTextBaseline = 3
  case lastTextBaseline = 4

  @inlinable
  internal var alignItems: AlignItems {
    switch self {
    case .top: .start
    case .center: .center
    case .bottom: .end
    case .firstTextBaseline: .firstBaseline
    case .lastTextBaseline: .lastBaseline
    }
  }

  @inlinable
  internal var justifyContent: JustifyContent {
    switch self {
    case .top, .firstTextBaseline: .start
    case .center: .center
    case .bottom, .lastTextBaseline: .end
    }
  }
}

/// Two-dimensional alignment pairing `HorizontalAlignment` and `VerticalAlignment`.
@frozen
public struct Alignment: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var horizontal: HorizontalAlignment
  public var vertical: VerticalAlignment

  @inlinable
  public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) {
    self.horizontal = horizontal
    self.vertical = vertical
  }

  public static let topLeading = Self(horizontal: .leading, vertical: .top)
  public static let top = Self(horizontal: .center, vertical: .top)
  public static let topTrailing = Self(horizontal: .trailing, vertical: .top)
  public static let leading = Self(horizontal: .leading, vertical: .center)
  public static let center = Self(horizontal: .center, vertical: .center)
  public static let trailing = Self(horizontal: .trailing, vertical: .center)
  public static let bottomLeading = Self(horizontal: .leading, vertical: .bottom)
  public static let bottom = Self(horizontal: .center, vertical: .bottom)
  public static let bottomTrailing = Self(horizontal: .trailing, vertical: .bottom)
  public static let leadingFirstTextBaseline = Self(
    horizontal: .leading,
    vertical: .firstTextBaseline
  )
  public static let centerFirstTextBaseline = Self(
    horizontal: .center,
    vertical: .firstTextBaseline
  )
  public static let trailingFirstTextBaseline = Self(
    horizontal: .trailing,
    vertical: .firstTextBaseline
  )
  public static let leadingLastTextBaseline = Self(
    horizontal: .leading,
    vertical: .lastTextBaseline
  )
  public static let centerLastTextBaseline = Self(
    horizontal: .center,
    vertical: .lastTextBaseline
  )
  public static let trailingLastTextBaseline = Self(
    horizontal: .trailing,
    vertical: .lastTextBaseline
  )
}

/// Resolved size, typographic baselines, and explicit alignment guide coordinates for a view.
public struct ViewDimensions: Sendable, Equatable {
  public let width: Float
  public let height: Float
  public let firstBaseline: Float?
  public let lastBaseline: Float?
  internal let explicitHorizontal: [HorizontalAlignment: Float]
  internal let explicitVertical: [VerticalAlignment: Float]

  public init(
    width: Float,
    height: Float,
    firstBaseline: Float? = nil,
    lastBaseline: Float? = nil,
    explicitHorizontal: [HorizontalAlignment: Float] = [:],
    explicitVertical: [VerticalAlignment: Float] = [:]
  ) {
    self.width = width.isFinite ? max(width, 0) : 0
    self.height = height.isFinite ? max(height, 0) : 0
    self.firstBaseline = firstBaseline.flatMap { $0.isFinite ? $0 : nil }
    self.lastBaseline = lastBaseline.flatMap { $0.isFinite ? $0 : nil }
    self.explicitHorizontal = explicitHorizontal
    self.explicitVertical = explicitVertical
  }

  public subscript(_ guide: HorizontalAlignment) -> Float {
    if let explicit = explicitHorizontal[guide] {
      return explicit
    }
    switch guide {
    case .leading: return 0
    case .center: return width * 0.5
    case .trailing: return width
    }
  }

  public subscript(_ guide: VerticalAlignment) -> Float {
    if let explicit = explicitVertical[guide] {
      return explicit
    }
    switch guide {
    case .top: return 0
    case .center: return height * 0.5
    case .bottom: return height
    case .firstTextBaseline: return firstBaseline ?? height
    case .lastTextBaseline: return lastBaseline ?? firstBaseline ?? height
    }
  }

  public subscript(explicit guide: HorizontalAlignment) -> Float? {
    explicitHorizontal[guide]
  }

  public subscript(explicit guide: VerticalAlignment) -> Float? {
    explicitVertical[guide]
  }
}

// MARK: - UnitPoint, Axis, & Edge

/// Normalized point in a view's unit coordinate space (`(0, 0)` top-leading to `(1, 1)`
/// bottom-trailing).
@frozen
public struct UnitPoint: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Float
  public var y: Float

  @inlinable
  public init(x: Float = 0, y: Float = 0) {
    self.x = x.isFinite ? x : 0
    self.y = y.isFinite ? y : 0
  }

  public static let zero = Self(x: 0, y: 0)
  public static let center = Self(x: 0.5, y: 0.5)
  public static let leading = Self(x: 0, y: 0.5)
  public static let trailing = Self(x: 1, y: 0.5)
  public static let top = Self(x: 0.5, y: 0)
  public static let bottom = Self(x: 0.5, y: 1)
  public static let topLeading = Self(x: 0, y: 0)
  public static let topTrailing = Self(x: 1, y: 0)
  public static let bottomLeading = Self(x: 0, y: 1)
  public static let bottomTrailing = Self(x: 1, y: 1)
}

/// Primary layout axis for stacks, scroll containers, and rules.
@frozen
public enum Axis: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case horizontal = 0
  case vertical = 1

  /// Bitset selecting one or both layout axes.
  @frozen
  public struct Set: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    @inlinable
    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    public static let horizontal = Self(rawValue: 1 << 0)
    public static let vertical = Self(rawValue: 1 << 1)
  }
}

/// Logical rectangle edge in leading/trailing layout coordinates.
@frozen
public enum Edge: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case top = 0
  case leading = 1
  case bottom = 2
  case trailing = 3

  /// Bitset selecting any combination of logical rectangle edges.
  @frozen
  public struct Set: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    @inlinable
    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    @inlinable
    public init(_ edge: Edge) {
      self.rawValue = UInt8(1) << edge.rawValue
    }

    public static let top = Self(rawValue: 1 << 0)
    public static let leading = Self(rawValue: 1 << 1)
    public static let bottom = Self(rawValue: 1 << 2)
    public static let trailing = Self(rawValue: 1 << 3)
    public static let horizontal: Self = [.leading, .trailing]
    public static let vertical: Self = [.top, .bottom]
    public static let all: Self = [.top, .leading, .bottom, .trailing]
  }
}

// MARK: - CoordinateSpace & GeometryProxy

/// Type-erased `Hashable & Sendable` identifier box safe across strict Swift 6 concurrency domains.
public struct AnySendableHashable: Sendable, Equatable, Hashable {
  private let typeID: ObjectIdentifier
  public let base: any Hashable & Sendable
  private let hashFn: @Sendable (inout Hasher) -> Void
  private let equalsFn: @Sendable (any Sendable) -> Bool

  public init<T: Hashable & Sendable>(_ value: T) {
    if let already = value as? Self {
      self = already
      return
    }
    self.typeID = ObjectIdentifier(T.self)
    self.base = value
    self.hashFn = { hasher in
      hasher.combine(ObjectIdentifier(T.self))
      value.hash(into: &hasher)
    }
    self.equalsFn = { other in
      (other as? T) == value
    }
  }

  /// Unboxes the wrapped value as `T`, returning `nil` when the dynamic type differs.
  public func value<T: Hashable & Sendable>(as _: T.Type = T.self) -> T? {
    base as? T
  }

  internal static func boxing(_ existential: any Hashable & Sendable) -> Self {
    func open<T: Hashable & Sendable>(_ concrete: T) -> Self {
      Self(concrete)
    }
    return open(existential)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.typeID == rhs.typeID && lhs.equalsFn(rhs.base)
  }

  public func hash(into hasher: inout Hasher) {
    hashFn(&hasher)
  }
}

/// Coordinate space reference queried via `GeometryProxy.frame(in:)`.
public struct CoordinateSpace: Sendable, Equatable, Hashable {
  internal enum Backing: Sendable, Equatable, Hashable {
    case local
    case global
    case named(AnySendableHashable)
  }

  internal let backing: Backing

  private init(_ backing: Backing) {
    self.backing = backing
  }

  /// Coordinates relative to the queried view's own top-leading origin.
  public static let local = Self(.local)

  /// Coordinates relative to the root window viewport.
  public static let global = Self(.global)

  /// Coordinates relative to an ancestor tagged with `.coordinateSpace(name:)`.
  public static func named(_ name: String) -> Self {
    Self(.named(AnySendableHashable(name)))
  }

  /// Coordinates relative to an ancestor tagged with `.coordinateSpace(name:)` for any
  /// `Hashable & Sendable` identifier.
  public static func named<T: Hashable & Sendable>(_ name: T) -> Self {
    Self(.named(AnySendableHashable(name)))
  }

  public var isGlobal: Bool { backing == .global }
  public var isLocal: Bool { backing == .local }
}

/// Resolved layout geometry passed into `GeometryReader` and `.onGeometryChange`.
public struct GeometryProxy: Sendable, Equatable, Hashable {
  public let size: SIMD2<Float>
  public let safeAreaInsets: EdgeInsets
  public let frame: LayoutRect
  internal let namedOrigins: [CoordinateSpace: SIMD2<Float>]

  public init(frame: LayoutRect, safeAreaInsets: EdgeInsets = .zero) {
    self.init(frame: frame, safeAreaInsets: safeAreaInsets, namedOrigins: [:])
  }

  public init(
    size: SIMD2<Float>,
    frame: LayoutRect? = nil,
    safeAreaInsets: EdgeInsets = .zero
  ) {
    let safeW = size.x.isFinite ? max(size.x, 0) : 0
    let safeH = size.y.isFinite ? max(size.y, 0) : 0
    let resolvedFrame: LayoutRect
    if let frame {
      resolvedFrame = LayoutRect(
        x: frame.x.isFinite ? frame.x : 0,
        y: frame.y.isFinite ? frame.y : 0,
        width: frame.width.isFinite ? max(frame.width, 0) : safeW,
        height: frame.height.isFinite ? max(frame.height, 0) : safeH
      )
    } else {
      resolvedFrame = LayoutRect(x: 0, y: 0, width: safeW, height: safeH)
    }
    self.size = SIMD2(safeW, safeH)
    self.frame = resolvedFrame
    self.safeAreaInsets = EnvironmentValues.sanitizeInsets(safeAreaInsets)
    self.namedOrigins = [:]
  }

  internal init(
    frame: LayoutRect,
    safeAreaInsets: EdgeInsets,
    namedOrigins: [CoordinateSpace: SIMD2<Float>]
  ) {
    let safeX = frame.x.isFinite ? frame.x : 0
    let safeY = frame.y.isFinite ? frame.y : 0
    let safeW = frame.width.isFinite ? max(frame.width, 0) : 0
    let safeH = frame.height.isFinite ? max(frame.height, 0) : 0
    self.frame = LayoutRect(x: safeX, y: safeY, width: safeW, height: safeH)
    self.size = SIMD2(safeW, safeH)
    self.safeAreaInsets = EnvironmentValues.sanitizeInsets(safeAreaInsets)
    self.namedOrigins = namedOrigins
  }

  /// Returns this view's rectangle expressed in `coordinateSpace`.
  public func frame(in coordinateSpace: CoordinateSpace) -> LayoutRect {
    switch coordinateSpace.backing {
    case .local:
      return LayoutRect(x: 0, y: 0, width: size.x, height: size.y)
    case .global:
      return frame
    case .named:
      guard let origin = namedOrigins[coordinateSpace] else {
        return frame
      }
      let dx = frame.x - origin.x
      let dy = frame.y - origin.y
      return LayoutRect(
        x: dx.isFinite ? dx : 0,
        y: dy.isFinite ? dy : 0,
        width: size.x,
        height: size.y
      )
    }
  }
}

/// Container tagging its committed layout bounds as a named `CoordinateSpace` for descendants.
package struct CoordinateSpaceModifierView<Content: View>: PrimitiveView, ViewLowerable {
  package let space: CoordinateSpace
  package let provenance: SourceProvenance
  package let content: Content

  package init(
    space: CoordinateSpace,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.space = space
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.role = .generic
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let spaceNodeID = nodePath.nodeID

    var children = session.withCoordinateSpace(space, nodeID: spaceNodeID) { session in
      session.withContainerDepth { session in
        session.lowerView(content, path: nodePath.child(tag: 0x10, value: 0), overlayPatch: nil)
      }
    }
    BackgroundLayerView<EmptyView, EmptyView>.adoptForegroundBounds(
      from: &children,
      into: &merged
    )
    if children.count == 1 {
      Self.propagateFlexHints(from: &children[0], into: &merged)
    }
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }

  private static func propagateFlexHints(
    from child: inout LoweredNode,
    into merged: inout StylePatch
  ) {
    let style = child.descriptor.style
    if !merged.assigned.contains(.flexGrow) && style.flexGrow > 0 {
      merged.layout.flexGrow = style.flexGrow
      child.descriptor.style.flexGrow = 1
    }
    if !merged.assigned.contains(.alignSelf), let alignSelf = style.alignSelf {
      merged.layout.alignSelf = alignSelf
    }
  }
}

extension View {
  /// Assigns a named coordinate space to this view for descendant `GeometryProxy.frame(in:)`
  /// queries.
  public func coordinateSpace(
    name: String,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    CoordinateSpaceModifierView(
      space: .named(name),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Assigns a typed named coordinate space to this view for descendant
  /// `GeometryProxy.frame(in:)` queries.
  public func coordinateSpace<T: Hashable & Sendable>(
    name: T,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    CoordinateSpaceModifierView(
      space: .named(name),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}
