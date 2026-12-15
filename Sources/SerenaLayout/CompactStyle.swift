/// Compact, `BitwiseCopyable` style record stored directly inside `LayoutStore`'s flat arena.
///
/// Packs all byte-sized enums, optional alignments, dimension tags, and `aspectRatio` presence
/// into two 32-bit bitfields alongside 4-byte-aligned floats and `EdgeInsets` (`132` bytes total)
/// for zero-ARC, cache-dense layout solving.

@frozen
package struct CompactStyle: BitwiseCopyable, Sendable, Equatable {
  @usableFromInline
  internal var packedEnums0: UInt32
  @usableFromInline
  internal var packedEnums1: UInt32
  package var gridColumnSpan: UInt16
  package var gridRowSpan: UInt16
  package var gridColumnStart: Int16
  package var gridRowStart: Int16
  package var padding: EdgeInsets
  package var margin: EdgeInsets
  package var border: EdgeInsets
  package var insets: PositionInsets
  package var rowGap: Float
  package var columnGap: Float
  package var flexGrow: Float
  package var flexShrink: Float
  package var layoutPriority: Float
  @usableFromInline
  internal var rawAspectRatio: Float
  @usableFromInline
  internal var rawWidth: Float
  @usableFromInline
  internal var rawHeight: Float
  @usableFromInline
  internal var rawMinWidth: Float
  @usableFromInline
  internal var rawMinHeight: Float
  @usableFromInline
  internal var rawMaxWidth: Float
  @usableFromInline
  internal var rawMaxHeight: Float
  @usableFromInline
  internal var rawFlexBasis: Float

  @inlinable
  package init(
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
    let (wTag, wVal) = Self.encodeDimension(width)
    let (hTag, hVal) = Self.encodeDimension(height)
    let (minWTag, minWVal) = Self.encodeDimension(minWidth)
    let (minHTag, minHVal) = Self.encodeDimension(minHeight)
    let (maxWTag, maxWVal) = Self.encodeDimension(maxWidth)
    let (maxHTag, maxHVal) = Self.encodeDimension(maxHeight)
    let (fbTag, fbVal) = Self.encodeDimension(flexBasis)

    self.packedEnums0 = Self.packEnums0(
      display: display, direction: direction, wrap: wrap, alignItems: alignItems,
      alignSelf: alignSelf, alignContent: alignContent, justifyContent: justifyContent,
      justifyItems: justifyItems, justifySelf: justifySelf, position: position,
      autoMargins: autoMargins, overflowX: overflowX
    )
    self.packedEnums1 = Self.packEnums1(
      overflowY: overflowY, layoutDirection: layoutDirection,
      wTag: wTag, hTag: hTag, minWTag: minWTag, minHTag: minHTag,
      maxWTag: maxWTag, maxHTag: maxHTag, fbTag: fbTag, hasAspectRatio: aspectRatio != nil
    )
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
    self.rawAspectRatio = aspectRatio ?? 0
    (self.rawWidth, self.rawHeight) = (wVal, hVal)
    (self.rawMinWidth, self.rawMinHeight) = (minWVal, minHVal)
    (self.rawMaxWidth, self.rawMaxHeight) = (maxWVal, maxHVal)
    self.rawFlexBasis = fbVal
  }

  @inlinable
  internal static func packEnums1(
    overflowY: OverflowMode,
    layoutDirection: LayoutDirection,
    wTag: UInt32,
    hTag: UInt32,
    minWTag: UInt32,
    minHTag: UInt32,
    maxWTag: UInt32,
    maxHTag: UInt32,
    fbTag: UInt32,
    hasAspectRatio: Bool
  ) -> UInt32 {
    (UInt32(overflowY.rawValue) & 0x3)
      | ((UInt32(layoutDirection.rawValue) & 0x1) << 2)
      | (wTag << 3) | (hTag << 5) | (minWTag << 7) | (minHTag << 9)
      | (maxWTag << 11) | (maxHTag << 13) | (fbTag << 15)
      | ((hasAspectRatio ? UInt32(1) : UInt32(0)) << 17)
  }

  @inlinable
  internal static func packEnums0(
    display: DisplayMode,
    direction: FlexDirection,
    wrap: FlexWrap,
    alignItems: AlignItems,
    alignSelf: AlignItems?,
    alignContent: AlignContent,
    justifyContent: JustifyContent,
    justifyItems: AlignItems,
    justifySelf: AlignItems?,
    position: PositionType,
    autoMargins: AutoMarginEdges,
    overflowX: OverflowMode
  ) -> UInt32 {
    (UInt32(display.rawValue) & 0x7)
      | ((UInt32(direction.rawValue) & 0x3) << 3)
      | ((UInt32(wrap.rawValue) & 0x3) << 5)
      | ((UInt32(alignItems.rawValue) & 0x7) << 7)
      | ((UInt32(alignSelf?.rawValue ?? 7) & 0x7) << 10)
      | ((UInt32(alignContent.rawValue) & 0x7) << 13)
      | ((UInt32(justifyContent.rawValue) & 0x7) << 16)
      | ((UInt32(justifyItems.rawValue) & 0x7) << 19)
      | ((UInt32(justifySelf?.rawValue ?? 7) & 0x7) << 22)
      | ((UInt32(position.rawValue) & 0x1) << 25)
      | ((UInt32(autoMargins.rawValue) & 0xF) << 26)
      | ((UInt32(overflowX.rawValue) & 0x3) << 30)
  }

  /// Convenience initializer accepting `Float` `width`/`height` (mapping non-finite values to
  /// `.auto`).
  @inlinable
  package init(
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
  package init(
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

  @inlinable
  package static func == (lhs: CompactStyle, rhs: CompactStyle) -> Bool {
    lhs.packedEnums0 == rhs.packedEnums0
      && lhs.packedEnums1 == rhs.packedEnums1
      && lhs.gridColumnSpan == rhs.gridColumnSpan
      && lhs.gridRowSpan == rhs.gridRowSpan
      && lhs.gridColumnStart == rhs.gridColumnStart
      && lhs.gridRowStart == rhs.gridRowStart
      && lhs.padding == rhs.padding
      && lhs.margin == rhs.margin
      && lhs.border == rhs.border
      && lhs.insets == rhs.insets
      && lhs.rowGap == rhs.rowGap
      && lhs.columnGap == rhs.columnGap
      && lhs.flexGrow == rhs.flexGrow
      && lhs.flexShrink == rhs.flexShrink
      && lhs.layoutPriority == rhs.layoutPriority
      && lhs.rawAspectRatio == rhs.rawAspectRatio
      && lhs.rawWidth == rhs.rawWidth
      && lhs.rawHeight == rhs.rawHeight
      && lhs.rawMinWidth == rhs.rawMinWidth
      && lhs.rawMinHeight == rhs.rawMinHeight
      && lhs.rawMaxWidth == rhs.rawMaxWidth
      && lhs.rawMaxHeight == rhs.rawMaxHeight
      && lhs.rawFlexBasis == rhs.rawFlexBasis
  }
}

extension CompactStyle {
  @inlinable
  @inline(__always)
  internal static func encodeDimension(_ dim: Dimension) -> (tag: UInt32, value: Float) {
    switch dim {
    case .auto: (0, 0)
    case .points(let v): (1, v)
    case .percent(let v): (2, v)
    }
  }

  @inlinable
  @inline(__always)
  internal static func decodeDimension(tag: UInt32, value: Float) -> Dimension {
    switch tag {
    case 1: .points(value)
    case 2: .percent(value)
    default: .auto
    }
  }

  @inlinable
  @inline(__always)
  internal mutating func setField0(_ value: UInt32, mask: UInt32, shift: UInt32) {
    packedEnums0 = (packedEnums0 & ~(mask << shift)) | ((value & mask) << shift)
  }

  @inlinable
  @inline(__always)
  internal mutating func setField1(_ value: UInt32, mask: UInt32, shift: UInt32) {
    packedEnums1 = (packedEnums1 & ~(mask << shift)) | ((value & mask) << shift)
  }

  @inlinable
  package var display: DisplayMode {
    get { DisplayMode(rawValue: UInt8(packedEnums0 & 0x7)) ?? .flex }
    set { setField0(UInt32(newValue.rawValue), mask: 0x7, shift: 0) }
  }

  @inlinable
  package var direction: FlexDirection {
    get { FlexDirection(rawValue: UInt8((packedEnums0 >> 3) & 0x3)) ?? .column }
    set { setField0(UInt32(newValue.rawValue), mask: 0x3, shift: 3) }
  }

  @inlinable
  package var wrap: FlexWrap {
    get { FlexWrap(rawValue: UInt8((packedEnums0 >> 5) & 0x3)) ?? .noWrap }
    set { setField0(UInt32(newValue.rawValue), mask: 0x3, shift: 5) }
  }

  @inlinable
  package var alignItems: AlignItems {
    get { AlignItems(rawValue: UInt8((packedEnums0 >> 7) & 0x7)) ?? .stretch }
    set { setField0(UInt32(newValue.rawValue), mask: 0x7, shift: 7) }
  }

  @inlinable
  package var alignSelf: AlignItems? {
    get {
      let raw = UInt8((packedEnums0 >> 10) & 0x7)
      return raw == 7 ? nil : AlignItems(rawValue: raw)
    }
    set { setField0(UInt32(newValue?.rawValue ?? 7), mask: 0x7, shift: 10) }
  }

  @inlinable
  package var alignContent: AlignContent {
    get { AlignContent(rawValue: UInt8((packedEnums0 >> 13) & 0x7)) ?? .start }
    set { setField0(UInt32(newValue.rawValue), mask: 0x7, shift: 13) }
  }

  @inlinable
  package var justifyContent: JustifyContent {
    get { JustifyContent(rawValue: UInt8((packedEnums0 >> 16) & 0x7)) ?? .start }
    set { setField0(UInt32(newValue.rawValue), mask: 0x7, shift: 16) }
  }

  @inlinable
  package var justifyItems: AlignItems {
    get { AlignItems(rawValue: UInt8((packedEnums0 >> 19) & 0x7)) ?? .stretch }
    set { setField0(UInt32(newValue.rawValue), mask: 0x7, shift: 19) }
  }

  @inlinable
  package var justifySelf: AlignItems? {
    get {
      let raw = UInt8((packedEnums0 >> 22) & 0x7)
      return raw == 7 ? nil : AlignItems(rawValue: raw)
    }
    set { setField0(UInt32(newValue?.rawValue ?? 7), mask: 0x7, shift: 22) }
  }

  @inlinable
  package var position: PositionType {
    get { PositionType(rawValue: UInt8((packedEnums0 >> 25) & 0x1)) ?? .relative }
    set { setField0(UInt32(newValue.rawValue), mask: 0x1, shift: 25) }
  }

  @inlinable
  package var autoMargins: AutoMarginEdges {
    get { AutoMarginEdges(rawValue: UInt8((packedEnums0 >> 26) & 0xF)) }
    set { setField0(UInt32(newValue.rawValue), mask: 0xF, shift: 26) }
  }

  @inlinable
  package var overflowX: OverflowMode {
    get { OverflowMode(rawValue: UInt8((packedEnums0 >> 30) & 0x3)) ?? .visible }
    set { setField0(UInt32(newValue.rawValue), mask: 0x3, shift: 30) }
  }

  @inlinable
  package var overflowY: OverflowMode {
    get { OverflowMode(rawValue: UInt8(packedEnums1 & 0x3)) ?? .visible }
    set { setField1(UInt32(newValue.rawValue), mask: 0x3, shift: 0) }
  }

  /// Decorations consume space but do not supply their parent flexbox's text baseline.
  package var excludesBaseline: Bool {
    get { (packedEnums1 & (1 << 18)) != 0 }
    set { setField1(newValue ? 1 : 0, mask: 0x1, shift: 18) }
  }

  @inlinable
  package var layoutDirection: LayoutDirection {
    get { LayoutDirection(rawValue: UInt8((packedEnums1 >> 2) & 0x1)) ?? .leftToRight }
    set { setField1(UInt32(newValue.rawValue), mask: 0x1, shift: 2) }
  }

  @inlinable
  package var aspectRatio: Float? {
    get { ((packedEnums1 >> 17) & 0x1) != 0 ? rawAspectRatio : nil }
    set {
      if let v = newValue {
        setField1(1, mask: 0x1, shift: 17)
        rawAspectRatio = v
      } else {
        setField1(0, mask: 0x1, shift: 17)
        rawAspectRatio = 0
      }
    }
  }

  @inlinable
  package var width: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 3) & 0x3, value: rawWidth) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 3)
      rawWidth = v
    }
  }

  @inlinable
  package var height: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 5) & 0x3, value: rawHeight) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 5)
      rawHeight = v
    }
  }

  @inlinable
  package var minWidth: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 7) & 0x3, value: rawMinWidth) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 7)
      rawMinWidth = v
    }
  }

  @inlinable
  package var minHeight: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 9) & 0x3, value: rawMinHeight) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 9)
      rawMinHeight = v
    }
  }

  @inlinable
  package var maxWidth: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 11) & 0x3, value: rawMaxWidth) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 11)
      rawMaxWidth = v
    }
  }

  @inlinable
  package var maxHeight: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 13) & 0x3, value: rawMaxHeight) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 13)
      rawMaxHeight = v
    }
  }

  @inlinable
  package var flexBasis: Dimension {
    get { Self.decodeDimension(tag: (packedEnums1 >> 15) & 0x3, value: rawFlexBasis) }
    set {
      let (tag, v) = Self.encodeDimension(newValue)
      setField1(tag, mask: 0x3, shift: 15)
      rawFlexBasis = v
    }
  }

  /// Main-axis gap convenience accessor.
  @inlinable
  package var gap: Float {
    get { direction.isRow ? columnGap : rowGap }
    set {
      rowGap = newValue
      columnGap = newValue
    }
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
