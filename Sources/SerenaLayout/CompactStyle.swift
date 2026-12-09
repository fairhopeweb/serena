/// Compact, `BitwiseCopyable` style record stored directly inside `LayoutStore`'s flat arena.
///
/// Field layout groups byte-sized enums, 16-bit grid indices/spans, and 4-byte floats/dimensions
/// to minimize struct padding while keeping the hot layout solvers zero-ARC.

@frozen
public struct CompactStyle: BitwiseCopyable, Sendable, Equatable {
  public var display: DisplayMode
  public var direction: FlexDirection
  public var wrap: FlexWrap
  public var alignItems: AlignItems
  public var alignSelf: AlignItems?
  public var alignContent: AlignContent
  public var justifyContent: JustifyContent
  public var justifyItems: AlignItems
  public var justifySelf: AlignItems?
  public var position: PositionType
  public var autoMargins: AutoMarginEdges
  public var overflowX: OverflowMode
  public var overflowY: OverflowMode
  public var layoutDirection: LayoutDirection
  public var gridColumnSpan: UInt16
  public var gridRowSpan: UInt16
  public var gridColumnStart: Int16
  public var gridRowStart: Int16
  public var padding: EdgeInsets
  public var margin: EdgeInsets
  public var border: EdgeInsets
  public var insets: PositionInsets
  public var rowGap: Float
  public var columnGap: Float
  public var flexGrow: Float
  public var flexShrink: Float
  public var layoutPriority: Float
  public var aspectRatio: Float?
  public var width: Dimension
  public var height: Dimension
  public var minWidth: Dimension
  public var minHeight: Dimension
  public var maxWidth: Dimension
  public var maxHeight: Dimension
  public var flexBasis: Dimension

  /// Main-axis gap convenience accessor.
  @inlinable
  public var gap: Float {
    get { direction.isRow ? columnGap : rowGap }
    set {
      rowGap = newValue
      columnGap = newValue
    }
  }

  @inlinable
  public init(
    display: DisplayMode = .flex,
    direction: FlexDirection = .column,
    wrap: FlexWrap = .noWrap,
    alignItems: AlignItems = .stretch,
    alignSelf: AlignItems? = nil,
    alignContent: AlignContent = .start,
    justifyContent: JustifyContent = .start,
    justifyItems: AlignItems = .stretch,
    justifySelf: AlignItems? = nil,
    position: PositionType = .relative,
    padding: EdgeInsets = .zero,
    margin: EdgeInsets = .zero,
    autoMargins: AutoMarginEdges = [],
    border: EdgeInsets = .zero,
    insets: PositionInsets = .none,
    overflowX: OverflowMode = .visible,
    overflowY: OverflowMode = .visible,
    layoutDirection: LayoutDirection = .leftToRight,
    gap: Float = 0,
    rowGap: Float? = nil,
    columnGap: Float? = nil,
    width: Dimension = .auto,
    height: Dimension = .auto,
    minWidth: Dimension = .auto,
    minHeight: Dimension = .auto,
    maxWidth: Dimension = .auto,
    maxHeight: Dimension = .auto,
    flexBasis: Dimension = .auto,
    flexGrow: Float = 0,
    flexShrink: Float = 1,
    layoutPriority: Float = 0,
    aspectRatio: Float? = nil,
    gridColumnSpan: UInt16 = 1,
    gridRowSpan: UInt16 = 1,
    gridColumnStart: Int16 = 0,
    gridRowStart: Int16 = 0
  ) {
    self.display = display
    self.direction = direction
    self.wrap = wrap
    self.alignItems = alignItems
    self.alignSelf = alignSelf
    self.alignContent = alignContent
    self.justifyContent = justifyContent
    self.justifyItems = justifyItems
    self.justifySelf = justifySelf
    self.position = position
    self.autoMargins = autoMargins
    self.overflowX = overflowX
    self.overflowY = overflowY
    self.layoutDirection = layoutDirection
    self.gridColumnSpan = max(1, gridColumnSpan)
    self.gridRowSpan = max(1, gridRowSpan)
    self.gridColumnStart = gridColumnStart
    self.gridRowStart = gridRowStart
    self.padding = padding
    self.margin = margin
    self.border = border
    self.insets = insets
    self.rowGap = rowGap ?? gap
    self.columnGap = columnGap ?? gap
    self.flexGrow = flexGrow
    self.flexShrink = flexShrink
    self.layoutPriority = layoutPriority.isFinite ? layoutPriority : 0
    self.aspectRatio = aspectRatio
    self.width = width
    self.height = height
    self.minWidth = minWidth
    self.minHeight = minHeight
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.flexBasis = flexBasis
  }

  /// Convenience initializer accepting `Float` `width`/`height` (mapping non-finite values to
  /// `.auto`).
  @inlinable
  public init(
    direction: FlexDirection = .column,
    padding: EdgeInsets = .zero,
    gap: Float = 0,
    width: Float,
    height: Float = .nan,
    flexGrow: Float = 0,
    flexShrink: Float = 1
  ) {
    self.init(
      direction: direction,
      padding: padding,
      gap: gap,
      width: width.isFinite ? .points(width) : .auto,
      height: height.isFinite ? .points(height) : .auto,
      flexGrow: flexGrow,
      flexShrink: flexShrink
    )
  }

  /// Convenience initializer accepting only a `Float` `height`.
  @inlinable
  public init(
    direction: FlexDirection = .column,
    padding: EdgeInsets = .zero,
    gap: Float = 0,
    height: Float,
    flexGrow: Float = 0,
    flexShrink: Float = 1
  ) {
    self.init(
      direction: direction,
      padding: padding,
      gap: gap,
      width: .auto,
      height: height.isFinite ? .points(height) : .auto,
      flexGrow: flexGrow,
      flexShrink: flexShrink
    )
  }
}

internal enum LayoutSanitize {
  @inline(__always)
  internal static func finiteNonNegative(_ value: Float) -> Float {
    value.isFinite ? max(0, value) : 0
  }

  @inline(__always)
  internal static func finiteOrZero(_ value: Float) -> Float {
    value.isFinite ? value : 0
  }

  @inline(__always)
  internal static func finiteEdgesNonNegative(_ edges: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: finiteNonNegative(edges.top),
      leading: finiteNonNegative(edges.leading),
      bottom: finiteNonNegative(edges.bottom),
      trailing: finiteNonNegative(edges.trailing)
    )
  }

  @inline(__always)
  internal static func finiteEdges(_ edges: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: finiteOrZero(edges.top),
      leading: finiteOrZero(edges.leading),
      bottom: finiteOrZero(edges.bottom),
      trailing: finiteOrZero(edges.trailing)
    )
  }

  /// Resolves logical `EdgeInsets` to physical `(left, right, top, bottom)` margins, zeroing out
  /// any edge flagged in `autoMargins` so auto margins do not add fixed offsets before resolution.
  @inline(__always)
  internal static func physicalMargins(
    _ margin: EdgeInsets,
    auto: AutoMarginEdges,
    isRTL: Bool
  ) -> (left: Float, right: Float, top: Float, bottom: Float, autoLeft: Bool, autoRight: Bool) {
    let lead = auto.contains(.leading) ? 0 : finiteOrZero(margin.leading)
    let trail = auto.contains(.trailing) ? 0 : finiteOrZero(margin.trailing)
    let top = auto.contains(.top) ? 0 : finiteOrZero(margin.top)
    let bottom = auto.contains(.bottom) ? 0 : finiteOrZero(margin.bottom)
    let autoLead = auto.contains(.leading)
    let autoTrail = auto.contains(.trailing)
    if isRTL {
      return (
        left: trail, right: lead, top: top, bottom: bottom, autoLeft: autoTrail, autoRight: autoLead
      )
    }
    return (
      left: lead, right: trail, top: top, bottom: bottom, autoLeft: autoLead, autoRight: autoTrail
    )
  }
}
