public import SerenaA11y
public import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaRuntime
public import SerenaText

/// Compact 64-bit bitmask recording which fields of a `StylePatch` were explicitly set.
@frozen
public struct StylePatchFields: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  public static let display = Self(rawValue: 1 << 0)
  public static let direction = Self(rawValue: 1 << 1)
  public static let wrap = Self(rawValue: 1 << 2)
  public static let alignItems = Self(rawValue: 1 << 3)
  public static let alignSelf = Self(rawValue: 1 << 4)
  public static let justifyContent = Self(rawValue: 1 << 5)
  public static let position = Self(rawValue: 1 << 6)
  public static let padding = Self(rawValue: 1 << 7)
  public static let margin = Self(rawValue: 1 << 8)
  public static let borderLayout = Self(rawValue: 1 << 9)
  public static let insets = Self(rawValue: 1 << 10)
  public static let rowGap = Self(rawValue: 1 << 11)
  public static let columnGap = Self(rawValue: 1 << 12)
  public static let width = Self(rawValue: 1 << 13)
  public static let height = Self(rawValue: 1 << 14)
  public static let minWidth = Self(rawValue: 1 << 15)
  public static let minHeight = Self(rawValue: 1 << 16)
  public static let maxWidth = Self(rawValue: 1 << 17)
  public static let maxHeight = Self(rawValue: 1 << 18)
  public static let flexGrow = Self(rawValue: 1 << 19)
  public static let flexShrink = Self(rawValue: 1 << 20)
  public static let aspectRatio = Self(rawValue: 1 << 21)
  public static let gridSpan = Self(rawValue: 1 << 22)
  public static let gridTemplate = Self(rawValue: 1 << 23)
  public static let background = Self(rawValue: 1 << 24)
  public static let gradient = Self(rawValue: 1 << 25)
  public static let border = Self(rawValue: 1 << 26)
  public static let cornerRadii = Self(rawValue: 1 << 27)
  public static let shadow = Self(rawValue: 1 << 28)
  public static let opacity = Self(rawValue: 1 << 29)
  public static let backdropBlur = Self(rawValue: 1 << 30)
  public static let layerBlur = Self(rawValue: 1 << 31)
  public static let clipToBounds = Self(rawValue: 1 << 32)
  public static let layerIsolation = Self(rawValue: 1 << 33)
  public static let liveBackground = Self(rawValue: 1 << 34)
  public static let liveOpacity = Self(rawValue: 1 << 35)
  public static let liveOffset = Self(rawValue: 1 << 36)
  public static let motion = Self(rawValue: 1 << 37)
  public static let transition = Self(rawValue: 1 << 38)
  public static let scroll = Self(rawValue: 1 << 39)
  public static let id = Self(rawValue: 1 << 40)
  public static let role = Self(rawValue: 1 << 41)
  public static let label = Self(rawValue: 1 << 42)
  public static let value = Self(rawValue: 1 << 43)
  public static let description = Self(rawValue: 1 << 44)
  public static let checked = Self(rawValue: 1 << 45)
  public static let disabled = Self(rawValue: 1 << 46)
  public static let focusable = Self(rawValue: 1 << 47)
  public static let modal = Self(rawValue: 1 << 48)
  public static let hidden = Self(rawValue: 1 << 49)
  public static let liveRegion = Self(rawValue: 1 << 50)
  public static let setIndex = Self(rawValue: 1 << 51)
  public static let setSize = Self(rawValue: 1 << 52)
  public static let textSelection = Self(rawValue: 1 << 53)
  public static let textColor = Self(rawValue: 1 << 54)
  public static let fontSize = Self(rawValue: 1 << 55)
  public static let fontWeight = Self(rawValue: 1 << 56)
  public static let onPress = Self(rawValue: 1 << 57)
  public static let onHover = Self(rawValue: 1 << 58)
  public static let onTextChange = Self(rawValue: 1 << 59)
  public static let clipFade = Self(rawValue: 1 << 60)
}

/// Flat, non-generic style, visual, motion, semantic, scroll, and interaction patch.
///
/// Chaining modifiers mutates fields directly on one flat `StylePatch` value rather than wrapping
/// views in deeply nested generic `ModifiedContent<...>` trees.
public struct StylePatch {
  public var assigned: StylePatchFields
  public var layout: CompactStyle
  public var visual: NodeVisual
  public var gridColumns: [GridTrack]
  public var gridRows: [GridTrack]
  public var motion: MotionCurve?
  public var transition: Transition?
  public var scrollEnabled: Bool
  public var scrollAxisLock: ScrollAxisLock
  public var id: String?
  public var role: SemanticRole?
  public var label: String?
  public var value: String?
  public var accessibilityDescription: String?
  public var checked: Bool?
  public var disabled: Bool
  public var focusable: Bool?
  public var modal: Bool
  public var hidden: Bool
  public var liveRegion: LiveRegionPoliteness
  public var setIndex: Int?
  public var setSize: Int?
  public var textSelection: Range<Int>?
  public var textColor: Color?
  public var fontSize: Float?
  public var fontWeight: FontWeight?
  public var onPress: (@AppActor () -> Void)?
  public var onHover: (@AppActor (Bool) -> Void)?
  public var onTextChange: (@AppActor (String) -> Void)?

  public init(
    assigned: StylePatchFields? = nil,
    layout: CompactStyle = CompactStyle(),
    visual: NodeVisual = NodeVisual(),
    gridColumns: [GridTrack] = [],
    gridRows: [GridTrack] = [],
    motion: MotionCurve? = nil,
    transition: Transition? = nil,
    scrollEnabled: Bool = false,
    scrollAxisLock: ScrollAxisLock = .none,
    id: String? = nil,
    role: SemanticRole? = nil,
    label: String? = nil,
    value: String? = nil,
    accessibilityDescription: String? = nil,
    checked: Bool? = nil,
    disabled: Bool = false,
    focusable: Bool? = nil,
    modal: Bool = false,
    hidden: Bool = false,
    liveRegion: LiveRegionPoliteness = .off,
    setIndex: Int? = nil,
    setSize: Int? = nil,
    textSelection: Range<Int>? = nil,
    textColor: Color? = nil,
    fontSize: Float? = nil,
    fontWeight: FontWeight? = nil,
    onPress: (@AppActor () -> Void)? = nil,
    onHover: (@AppActor (Bool) -> Void)? = nil,
    onTextChange: (@AppActor (String) -> Void)? = nil
  ) {
    self.layout = layout
    self.visual = visual
    self.gridColumns = gridColumns
    self.gridRows = gridRows
    self.motion = motion
    self.transition = transition
    self.scrollEnabled = scrollEnabled
    self.scrollAxisLock = scrollAxisLock
    self.id = id
    self.role = role
    self.label = label
    self.value = value
    self.accessibilityDescription = accessibilityDescription
    self.checked = checked
    self.disabled = disabled
    self.focusable = focusable
    self.modal = modal
    self.hidden = hidden
    self.liveRegion = liveRegion
    self.setIndex = setIndex
    self.setSize = setSize
    self.textSelection = textSelection
    self.textColor = textColor
    self.fontSize = fontSize
    self.fontWeight = fontWeight
    self.onPress = onPress
    self.onHover = onHover
    self.onTextChange = onTextChange
    self.assigned = assigned ?? []
    if assigned == nil {
      self.assigned = Self.inferAssignedFields(for: self)
    }
  }

  /// Returns a copy of `self` with every explicitly assigned field of `overlay` applied on top.
  public func merged(with overlay: StylePatch) -> StylePatch {
    guard !overlay.assigned.isEmpty else {
      return self
    }
    var result = self
    result.mergeLayout(from: overlay)
    result.mergeVisual(from: overlay)
    result.mergeSemanticsAndActions(from: overlay)
    result.assigned.formUnion(overlay.assigned)
    return result
  }

  private mutating func mergeLayout(from o: StylePatch) {
    let f = o.assigned
    if f.contains(.display) { layout.display = o.layout.display }
    if f.contains(.direction) { layout.direction = o.layout.direction }
    if f.contains(.wrap) { layout.wrap = o.layout.wrap }
    if f.contains(.alignItems) { layout.alignItems = o.layout.alignItems }
    if f.contains(.alignSelf) { layout.alignSelf = o.layout.alignSelf }
    if f.contains(.justifyContent) { layout.justifyContent = o.layout.justifyContent }
    if f.contains(.position) { layout.position = o.layout.position }
    if f.contains(.padding) { layout.padding = o.layout.padding }
    if f.contains(.margin) { layout.margin = o.layout.margin }
    if f.contains(.borderLayout) { layout.border = o.layout.border }
    if f.contains(.insets) { layout.insets = o.layout.insets }
    if f.contains(.rowGap) { layout.rowGap = o.layout.rowGap }
    if f.contains(.columnGap) { layout.columnGap = o.layout.columnGap }
    if f.contains(.width) { layout.width = o.layout.width }
    if f.contains(.height) { layout.height = o.layout.height }
    if f.contains(.minWidth) { layout.minWidth = o.layout.minWidth }
    if f.contains(.minHeight) { layout.minHeight = o.layout.minHeight }
    if f.contains(.maxWidth) { layout.maxWidth = o.layout.maxWidth }
    if f.contains(.maxHeight) { layout.maxHeight = o.layout.maxHeight }
    if f.contains(.flexGrow) { layout.flexGrow = o.layout.flexGrow }
    if f.contains(.flexShrink) { layout.flexShrink = o.layout.flexShrink }
    if f.contains(.aspectRatio) { layout.aspectRatio = o.layout.aspectRatio }
    if f.contains(.gridSpan) {
      layout.gridColumnSpan = o.layout.gridColumnSpan
      layout.gridRowSpan = o.layout.gridRowSpan
    }
    if f.contains(.gridTemplate) {
      gridColumns = o.gridColumns
      gridRows = o.gridRows
    }
  }

  private mutating func mergeVisual(from o: StylePatch) {
    let f = o.assigned
    if f.contains(.background) { visual.background = o.visual.background }
    if f.contains(.gradient) { visual.gradient = o.visual.gradient }
    if f.contains(.border) {
      visual.borderColor = o.visual.borderColor
      visual.borderWidth = o.visual.borderWidth
    }
    if f.contains(.cornerRadii) { visual.cornerRadii = o.visual.cornerRadii }
    if f.contains(.shadow) {
      visual.shadowColor = o.visual.shadowColor
      visual.shadowSigma = o.visual.shadowSigma
      visual.shadowOffset = o.visual.shadowOffset
    }
    if f.contains(.opacity) { visual.opacity = o.visual.opacity }
    if f.contains(.backdropBlur) { visual.backdropBlurSigma = o.visual.backdropBlurSigma }
    if f.contains(.layerBlur) { visual.layerBlurSigma = o.visual.layerBlurSigma }
    if f.contains(.clipToBounds) { visual.clipToBounds = o.visual.clipToBounds }
    if f.contains(.clipFade) { visual.clipFade = o.visual.clipFade }
    if f.contains(.layerIsolation) { visual.layerIsolation = o.visual.layerIsolation }
    if f.contains(.liveBackground) { visual.liveBackground = o.visual.liveBackground }
    if f.contains(.liveOpacity) { visual.liveOpacity = o.visual.liveOpacity }
    if f.contains(.liveOffset) { visual.liveOffset = o.visual.liveOffset }
  }

  private mutating func mergeSemanticsAndActions(from o: StylePatch) {
    let f = o.assigned
    if f.contains(.motion) { motion = o.motion }
    if f.contains(.transition) { transition = o.transition }
    if f.contains(.scroll) {
      scrollEnabled = o.scrollEnabled
      scrollAxisLock = o.scrollAxisLock
    }
    if f.contains(.id) { id = o.id }
    if f.contains(.role) { role = o.role }
    if f.contains(.label) { label = o.label }
    if f.contains(.value) { value = o.value }
    if f.contains(.description) { accessibilityDescription = o.accessibilityDescription }
    if f.contains(.checked) { checked = o.checked }
    if f.contains(.disabled) { disabled = o.disabled }
    if f.contains(.focusable) { focusable = o.focusable }
    if f.contains(.modal) { modal = o.modal }
    if f.contains(.hidden) { hidden = o.hidden }
    if f.contains(.liveRegion) { liveRegion = o.liveRegion }
    if f.contains(.setIndex) { setIndex = o.setIndex }
    if f.contains(.setSize) { setSize = o.setSize }
    if f.contains(.textSelection) { textSelection = o.textSelection }
    if f.contains(.textColor) { textColor = o.textColor }
    if f.contains(.fontSize) { fontSize = o.fontSize }
    if f.contains(.fontWeight) { fontWeight = o.fontWeight }
    if f.contains(.onPress) { onPress = o.onPress }
    if f.contains(.onHover) { onHover = o.onHover }
    if f.contains(.onTextChange) { onTextChange = o.onTextChange }
  }
}

extension StylePatch {
  private static func inferAssignedFields(for patch: StylePatch) -> StylePatchFields {
    var fields: StylePatchFields = []
    inferLayoutFields(patch, into: &fields)
    inferVisualFields(patch, into: &fields)
    inferSemanticFields(patch, into: &fields)
    return fields
  }

  private static func inferLayoutFields(_ p: StylePatch, into f: inout StylePatchFields) {
    let d = CompactStyle()
    if p.layout.display != d.display { f.insert(.display) }
    if p.layout.direction != d.direction { f.insert(.direction) }
    if p.layout.wrap != d.wrap { f.insert(.wrap) }
    if p.layout.alignItems != d.alignItems { f.insert(.alignItems) }
    if p.layout.alignSelf != d.alignSelf { f.insert(.alignSelf) }
    if p.layout.justifyContent != d.justifyContent { f.insert(.justifyContent) }
    if p.layout.position != d.position { f.insert(.position) }
    if p.layout.padding != d.padding { f.insert(.padding) }
    if p.layout.margin != d.margin { f.insert(.margin) }
    if p.layout.border != d.border { f.insert(.borderLayout) }
    if p.layout.insets != d.insets { f.insert(.insets) }
    if p.layout.rowGap != d.rowGap { f.insert(.rowGap) }
    if p.layout.columnGap != d.columnGap { f.insert(.columnGap) }
    if p.layout.width != d.width { f.insert(.width) }
    if p.layout.height != d.height { f.insert(.height) }
    if p.layout.minWidth != d.minWidth { f.insert(.minWidth) }
    if p.layout.minHeight != d.minHeight { f.insert(.minHeight) }
    if p.layout.maxWidth != d.maxWidth { f.insert(.maxWidth) }
    if p.layout.maxHeight != d.maxHeight { f.insert(.maxHeight) }
    if p.layout.flexGrow != d.flexGrow { f.insert(.flexGrow) }
    if p.layout.flexShrink != d.flexShrink { f.insert(.flexShrink) }
    if p.layout.aspectRatio != d.aspectRatio { f.insert(.aspectRatio) }
    if p.layout.gridColumnSpan != d.gridColumnSpan || p.layout.gridRowSpan != d.gridRowSpan {
      f.insert(.gridSpan)
    }
    if !p.gridColumns.isEmpty || !p.gridRows.isEmpty { f.insert(.gridTemplate) }
  }

  private static func inferVisualFields(_ p: StylePatch, into f: inout StylePatchFields) {
    let d = NodeVisual()
    if p.visual.background != d.background { f.insert(.background) }
    if p.visual.gradient != d.gradient { f.insert(.gradient) }
    if p.visual.borderColor != d.borderColor || p.visual.borderWidth != d.borderWidth {
      f.insert(.border)
    }
    if p.visual.cornerRadii != d.cornerRadii { f.insert(.cornerRadii) }
    if p.visual.shadowColor != d.shadowColor || p.visual.shadowSigma != d.shadowSigma
      || p.visual.shadowOffset != d.shadowOffset
    {
      f.insert(.shadow)
    }
    if p.visual.opacity != d.opacity { f.insert(.opacity) }
    if p.visual.backdropBlurSigma != d.backdropBlurSigma { f.insert(.backdropBlur) }
    if p.visual.layerBlurSigma != d.layerBlurSigma { f.insert(.layerBlur) }
    if p.visual.clipToBounds != d.clipToBounds { f.insert(.clipToBounds) }
    if p.visual.clipFade != d.clipFade { f.insert(.clipFade) }
    if p.visual.layerIsolation != d.layerIsolation { f.insert(.layerIsolation) }
    if p.visual.liveBackground != nil { f.insert(.liveBackground) }
    if p.visual.liveOpacity != nil { f.insert(.liveOpacity) }
    if p.visual.liveOffset != nil { f.insert(.liveOffset) }
  }

  private static func inferSemanticFields(_ p: StylePatch, into f: inout StylePatchFields) {
    if p.motion != nil { f.insert(.motion) }
    if p.transition != nil { f.insert(.transition) }
    if p.scrollEnabled || p.scrollAxisLock != .none { f.insert(.scroll) }
    if p.id != nil { f.insert(.id) }
    if p.role != nil { f.insert(.role) }
    if p.label != nil { f.insert(.label) }
    if p.value != nil { f.insert(.value) }
    if p.accessibilityDescription != nil { f.insert(.description) }
    if p.checked != nil { f.insert(.checked) }
    if p.disabled { f.insert(.disabled) }
    if p.focusable != nil { f.insert(.focusable) }
    if p.modal { f.insert(.modal) }
    if p.hidden { f.insert(.hidden) }
    if p.liveRegion != .off { f.insert(.liveRegion) }
    if p.setIndex != nil { f.insert(.setIndex) }
    if p.setSize != nil { f.insert(.setSize) }
    if p.textSelection != nil { f.insert(.textSelection) }
    if p.textColor != nil { f.insert(.textColor) }
    if p.fontSize != nil { f.insert(.fontSize) }
    if p.fontWeight != nil { f.insert(.fontWeight) }
    if p.onPress != nil { f.insert(.onPress) }
    if p.onHover != nil { f.insert(.onHover) }
    if p.onTextChange != nil { f.insert(.onTextChange) }
  }
}

/// Concrete, non-generic styled view holding a single flat `StylePatch`.
///
/// Chaining arbitrarily many modifiers keeps the static type permanently `StyledView` with zero
/// generic wrapper nesting.
public struct StyledView: PrimitiveView, ViewLowerable {
  public var stylePatch: StylePatch
  public let provenance: SourceProvenance
  internal let wrapped: any View

  public init<Content: View>(
    _ content: Content,
    patch: StylePatch = StylePatch(),
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    if let existing = content as? StyledView {
      self.stylePatch = existing.stylePatch.merged(with: patch)
      self.provenance = existing.provenance
      self.wrapped = existing.wrapped
    } else {
      self.stylePatch = patch
      self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
      self.wrapped = content
    }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let effective = overlayPatch.map { stylePatch.merged(with: $0) } ?? stylePatch
    return session.lowerView(wrapped, path: path, overlayPatch: effective)
  }
}
