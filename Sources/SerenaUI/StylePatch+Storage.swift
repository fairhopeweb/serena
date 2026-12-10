import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaText

private let defaultCompactStyle = CompactStyle()

/// Heap-allocated Copy-on-Write backing storage for `StylePatch`.
///
/// Keeping all style, visual, motion, semantic, scroll, and interaction fields behind one
/// reference shrinks `StylePatch` (and `StylePatch?`) to a single pointer word so deep view
/// lowering stays well inside the 512 KB cooperative-thread stack budget in Debug builds.
internal final class StylePatchStorage {
  internal var assigned: StylePatchFields = []
  internal var layout = defaultCompactStyle
  internal var visual = NodeVisual.empty
  internal var gridColumns: [GridTrack] = []
  internal var gridRows: [GridTrack] = []
  internal var motionSpec: MotionAnimationSpec?
  internal var transition: Transition?
  internal var loopSpecs: [LoopSpec] = []
  internal var textContentTransition: TextContentTransitionMode = .none
  internal var scrollEnabled = false
  internal var scrollAxisLock: ScrollAxisLock = .none
  internal var id: String?
  internal var role: SemanticRole?
  internal var label: String?
  internal var value: String?
  internal var accessibilityDescription: String?
  internal var checked: Bool?
  internal var disabled = false
  internal var focusable: Bool?
  internal var modal = false
  internal var collapsed = false
  internal var accessibilityHidden = false
  internal var accessibilityTraits: AccessibilityTraits = []
  internal var accessibilityIdentifier: String?
  internal var liveRegion: LiveRegionPoliteness = .off
  internal var setIndex: Int?
  internal var setSize: Int?
  internal var textSelection: Range<Int>?
  internal var textColor: Color?
  internal var fontSize: Float?
  internal var fontWeight: FontWeight?
  internal var backgroundStyle: AnyShapeStyle?
  internal var defaultPaddingEdges: Edge.Set = []
  internal var expandWidth = false
  internal var expandHeight = false
  internal var frameAlignment: Alignment?
  internal var foregroundStyle: AnyShapeStyle?
  internal var secondaryForegroundStyle: AnyShapeStyle?
  internal var tertiaryForegroundStyle: AnyShapeStyle?
  internal var textFont: TextStyle?
  internal var semanticFont: Font?
  internal var fontDesign: FontDesign?
  internal var fontWidth: FontWidth?
  internal var fontFamily: String?
  internal var isBold: Bool?
  internal var isItalic: Bool?
  internal var isUnderlined: Bool?
  internal var isStrikethrough: Bool?
  internal var multilineTextAlignment: TextAlignment?
  internal var lineLimit: Int?
  internal var truncationMode: TruncationMode?
  internal var minimumScaleFactor: Float?
  internal var baselineOffset: Float?
  internal var onPress: (@AppActor () -> Void)?
  internal var onHover: (@AppActor (Bool) -> Void)?
  internal var onTextChange: (@AppActor (String) -> Void)?
  internal var onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)?
  internal var onKeyDown: (@AppActor (KeyEvent) -> Bool)?
  internal var onIncrement: (@AppActor () -> Void)?
  internal var onDecrement: (@AppActor () -> Void)?
  internal var multiTap: MultiTapHandler?
  internal var gestures: [GestureAttachment] = []
  internal var keyboardShortcut: KeyboardShortcut?
  internal var draggable: DraggableSpec?
  internal var dropDestination: DropDestinationSpec?
  internal var layoutPriority: Float?
  internal var isWindowDragRegion = false
  internal var cursorStyle: CursorStyle?
  internal var focusEffectDisabled = false

  /// Creates an independent shallow clone of all fields for Copy-on-Write mutation.
  internal func copy() -> StylePatchStorage {
    let clone = StylePatchStorage()
    clone.assigned = assigned
    clone.layout = layout
    clone.visual = visual
    clone.gridColumns = gridColumns
    clone.gridRows = gridRows
    clone.motionSpec = motionSpec
    clone.transition = transition
    clone.loopSpecs = loopSpecs
    clone.textContentTransition = textContentTransition
    clone.scrollEnabled = scrollEnabled
    clone.scrollAxisLock = scrollAxisLock
    clone.id = id
    clone.role = role
    clone.label = label
    clone.value = value
    clone.accessibilityDescription = accessibilityDescription
    clone.checked = checked
    clone.disabled = disabled
    clone.focusable = focusable
    clone.modal = modal
    clone.collapsed = collapsed
    clone.accessibilityHidden = accessibilityHidden
    clone.accessibilityTraits = accessibilityTraits
    clone.accessibilityIdentifier = accessibilityIdentifier
    clone.liveRegion = liveRegion
    clone.setIndex = setIndex
    clone.setSize = setSize
    clone.textSelection = textSelection
    clone.textColor = textColor
    clone.fontSize = fontSize
    clone.fontWeight = fontWeight
    clone.backgroundStyle = backgroundStyle
    clone.defaultPaddingEdges = defaultPaddingEdges
    clone.expandWidth = expandWidth
    clone.expandHeight = expandHeight
    clone.frameAlignment = frameAlignment
    clone.foregroundStyle = foregroundStyle
    clone.secondaryForegroundStyle = secondaryForegroundStyle
    clone.tertiaryForegroundStyle = tertiaryForegroundStyle
    clone.textFont = textFont
    clone.semanticFont = semanticFont
    clone.fontDesign = fontDesign
    clone.fontWidth = fontWidth
    clone.fontFamily = fontFamily
    clone.isBold = isBold
    clone.isItalic = isItalic
    clone.isUnderlined = isUnderlined
    clone.isStrikethrough = isStrikethrough
    clone.multilineTextAlignment = multilineTextAlignment
    clone.lineLimit = lineLimit
    clone.truncationMode = truncationMode
    clone.minimumScaleFactor = minimumScaleFactor
    clone.baselineOffset = baselineOffset
    clone.onPress = onPress
    clone.onHover = onHover
    clone.onTextChange = onTextChange
    clone.onPointer = onPointer
    clone.onKeyDown = onKeyDown
    clone.onIncrement = onIncrement
    clone.onDecrement = onDecrement
    clone.multiTap = multiTap
    clone.gestures = gestures
    clone.keyboardShortcut = keyboardShortcut
    clone.draggable = draggable
    clone.dropDestination = dropDestination
    clone.layoutPriority = layoutPriority
    clone.isWindowDragRegion = isWindowDragRegion
    clone.cursorStyle = cursorStyle
    clone.focusEffectDisabled = focusEffectDisabled
    return clone
  }

  /// Applies every explicitly assigned field from `overlay` onto `self`.
  internal func merge(from overlay: StylePatchStorage) {
    guard self !== overlay else { return }
    mergeLayout(from: overlay)
    mergeVisual(from: overlay)
    mergeSemanticsAndActions(from: overlay)
    assigned.formUnion(overlay.assigned)
  }

  private func mergeLayout(from o: StylePatchStorage) {
    let f = o.assigned
    if f.contains(.display) { layout.display = o.layout.display }
    if f.contains(.direction) { layout.direction = o.layout.direction }
    if f.contains(.wrap) { layout.wrap = o.layout.wrap }
    if f.contains(.alignItems) { layout.alignItems = o.layout.alignItems }
    if f.contains(.alignSelf) { layout.alignSelf = o.layout.alignSelf }
    if f.contains(.justifyContent) { layout.justifyContent = o.layout.justifyContent }
    if f.contains(.position) { layout.position = o.layout.position }
    if f.contains(.padding) { layout.padding = o.layout.padding }
    if f.contains(.defaultPadding) { defaultPaddingEdges = o.defaultPaddingEdges }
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
    if f.contains(.expandWidth) { expandWidth = o.expandWidth }
    if f.contains(.expandHeight) { expandHeight = o.expandHeight }
    if f.contains(.frameAlignment) { frameAlignment = o.frameAlignment }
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
    if f.contains(.layoutPriority) {
      layoutPriority = o.layoutPriority
      layout.layoutPriority = o.layout.layoutPriority
    }
  }

  private func mergeVisual(from o: StylePatchStorage) {
    let f = o.assigned
    if f.contains(.background) { visual.background = o.visual.background }
    if f.contains(.backgroundStyle) { backgroundStyle = o.backgroundStyle }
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
    if f.contains(.liveScale) { visual.liveScale = o.visual.liveScale }
    if f.contains(.liveRotation) { visual.liveRotation = o.visual.liveRotation }
    if f.contains(.liveCornerRadii) { visual.liveCornerRadii = o.visual.liveCornerRadii }
    if f.contains(.liveBlur) { visual.liveBlur = o.visual.liveBlur }
    if f.contains(.effectSpec) { visual.effectSpec = o.visual.effectSpec }
    if f.contains(.zIndex) { visual.zIndex = o.visual.zIndex }
    if f.contains(.stickyPin) { visual.stickyPin = o.visual.stickyPin }
    if f.contains(.canvasPrimitives) { visual.canvasPrimitives = o.visual.canvasPrimitives }
    if f.contains(.offset) { visual.offset = o.visual.offset }
    if f.contains(.allowsHitTesting) { visual.allowsHitTesting = o.visual.allowsHitTesting }
    if f.contains(.isVisuallyHidden) { visual.isVisuallyHidden = o.visual.isVisuallyHidden }
    if f.contains(.contentShapeRect) { visual.contentShapeRect = o.visual.contentShapeRect }
    if f.contains(.scaleEffect) {
      visual.scale = o.visual.scale
      visual.scaleAnchor = o.visual.scaleAnchor
    }
    if f.contains(.rotationEffect) {
      visual.rotationRadians = o.visual.rotationRadians
      visual.rotationAnchor = o.visual.rotationAnchor
    }
    if f.contains(.clipShapePrimitives) {
      visual.clipShapePrimitives = o.visual.clipShapePrimitives
    }
  }

  private func mergeSemanticsAndActions(from o: StylePatchStorage) {
    let f = o.assigned
    if f.contains(.motion) { motionSpec = o.motionSpec }
    if f.contains(.transition) { transition = o.transition }
    if f.contains(.loopSpecs) { loopSpecs.append(contentsOf: o.loopSpecs) }
    if f.contains(.textContentTransition) { textContentTransition = o.textContentTransition }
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
    if f.contains(.collapsed) { collapsed = o.collapsed }
    if f.contains(.accessibilityHidden) { accessibilityHidden = o.accessibilityHidden }
    if f.contains(.accessibilityTraits) {
      accessibilityTraits.formUnion(o.accessibilityTraits)
    }
    if f.contains(.accessibilityIdentifier) {
      accessibilityIdentifier = o.accessibilityIdentifier
    }
    if f.contains(.liveRegion) { liveRegion = o.liveRegion }
    if f.contains(.setIndex) { setIndex = o.setIndex }
    if f.contains(.setSize) { setSize = o.setSize }
    if f.contains(.textSelection) { textSelection = o.textSelection }
    if f.contains(.textColor) { textColor = o.textColor }
    if f.contains(.fontSize) { fontSize = o.fontSize }
    if f.contains(.fontWeight) { fontWeight = o.fontWeight }
    if f.contains(.foregroundStyle) { foregroundStyle = o.foregroundStyle }
    if f.contains(.secondaryForegroundStyle) {
      secondaryForegroundStyle = o.secondaryForegroundStyle
    }
    if f.contains(.tertiaryForegroundStyle) {
      tertiaryForegroundStyle = o.tertiaryForegroundStyle
    }
    if f.contains(.textFont) { textFont = o.textFont }
    if f.contains(.semanticFont) { semanticFont = o.semanticFont }
    if f.contains(.fontDesign) { fontDesign = o.fontDesign }
    if f.contains(.fontWidth) { fontWidth = o.fontWidth }
    if f.contains(.fontFamily) { fontFamily = o.fontFamily }
    if f.contains(.isBold) { isBold = o.isBold }
    if f.contains(.isItalic) { isItalic = o.isItalic }
    if f.contains(.isUnderlined) { isUnderlined = o.isUnderlined }
    if f.contains(.isStrikethrough) { isStrikethrough = o.isStrikethrough }
    if f.contains(.multilineTextAlignment) { multilineTextAlignment = o.multilineTextAlignment }
    if f.contains(.lineLimit) { lineLimit = o.lineLimit }
    if f.contains(.truncationMode) { truncationMode = o.truncationMode }
    if f.contains(.minimumScaleFactor) { minimumScaleFactor = o.minimumScaleFactor }
    if f.contains(.baselineOffset) { baselineOffset = o.baselineOffset }
    if f.contains(.onPress) { onPress = o.onPress }
    if f.contains(.onHover) { onHover = o.onHover }
    if f.contains(.onTextChange) { onTextChange = o.onTextChange }
    if f.contains(.onPointer) { onPointer = o.onPointer }
    if f.contains(.onKeyDown) { onKeyDown = o.onKeyDown }
    if f.contains(.onIncrement) { onIncrement = o.onIncrement }
    if f.contains(.onDecrement) { onDecrement = o.onDecrement }
    if f.contains(.multiTap) { multiTap = o.multiTap }
    if f.contains(.gestures) { gestures.append(contentsOf: o.gestures) }
    if f.contains(.keyboardShortcut) { keyboardShortcut = o.keyboardShortcut }
    if f.contains(.draggable) { draggable = o.draggable }
    if f.contains(.dropDestination) { dropDestination = o.dropDestination }
    if f.contains(.isWindowDragRegion) { isWindowDragRegion = o.isWindowDragRegion }
    if f.contains(.cursorStyle) { cursorStyle = o.cursorStyle }
    if f.contains(.focusEffectDisabled) { focusEffectDisabled = o.focusEffectDisabled }
  }
}

extension StylePatchStorage {
  internal func inferAssignedFields() -> StylePatchFields {
    var fields: StylePatchFields = []
    inferLayoutFields(into: &fields)
    inferVisualFields(into: &fields)
    inferSemanticFields(into: &fields)
    return fields
  }

  private func inferLayoutFields(into f: inout StylePatchFields) {
    let d = defaultCompactStyle
    if layout.display != d.display { f.insert(.display) }
    if layout.direction != d.direction { f.insert(.direction) }
    if layout.wrap != d.wrap { f.insert(.wrap) }
    if layout.alignItems != d.alignItems { f.insert(.alignItems) }
    if layout.alignSelf != d.alignSelf { f.insert(.alignSelf) }
    if layout.justifyContent != d.justifyContent { f.insert(.justifyContent) }
    if layout.position != d.position { f.insert(.position) }
    if layout.padding != d.padding { f.insert(.padding) }
    if !defaultPaddingEdges.isEmpty { f.insert(.defaultPadding) }
    if layout.margin != d.margin { f.insert(.margin) }
    if layout.border != d.border { f.insert(.borderLayout) }
    if layout.insets != d.insets { f.insert(.insets) }
    if layout.rowGap != d.rowGap { f.insert(.rowGap) }
    if layout.columnGap != d.columnGap { f.insert(.columnGap) }
    if layout.width != d.width { f.insert(.width) }
    if layout.height != d.height { f.insert(.height) }
    if layout.minWidth != d.minWidth { f.insert(.minWidth) }
    if layout.minHeight != d.minHeight { f.insert(.minHeight) }
    if layout.maxWidth != d.maxWidth { f.insert(.maxWidth) }
    if layout.maxHeight != d.maxHeight { f.insert(.maxHeight) }
    if expandWidth { f.insert(.expandWidth) }
    if expandHeight { f.insert(.expandHeight) }
    if frameAlignment != nil { f.insert(.frameAlignment) }
    if layout.flexGrow != d.flexGrow { f.insert(.flexGrow) }
    if layout.flexShrink != d.flexShrink { f.insert(.flexShrink) }
    if layout.aspectRatio != d.aspectRatio { f.insert(.aspectRatio) }
    if layout.gridColumnSpan != d.gridColumnSpan || layout.gridRowSpan != d.gridRowSpan {
      f.insert(.gridSpan)
    }
    if !gridColumns.isEmpty || !gridRows.isEmpty { f.insert(.gridTemplate) }
    if layoutPriority != nil || layout.layoutPriority != d.layoutPriority {
      f.insert(.layoutPriority)
    }
  }

  private func inferVisualFields(into f: inout StylePatchFields) {
    let d = NodeVisual.empty
    if visual.background != d.background { f.insert(.background) }
    if backgroundStyle != nil { f.insert(.backgroundStyle) }
    if visual.gradient != d.gradient { f.insert(.gradient) }
    if visual.borderColor != d.borderColor || visual.borderWidth != d.borderWidth {
      f.insert(.border)
    }
    if visual.cornerRadii != d.cornerRadii { f.insert(.cornerRadii) }
    if visual.shadowColor != d.shadowColor || visual.shadowSigma != d.shadowSigma
      || visual.shadowOffset != d.shadowOffset
    {
      f.insert(.shadow)
    }
    if visual.opacity != d.opacity { f.insert(.opacity) }
    if visual.backdropBlurSigma != d.backdropBlurSigma { f.insert(.backdropBlur) }
    if visual.layerBlurSigma != d.layerBlurSigma { f.insert(.layerBlur) }
    if visual.clipToBounds != d.clipToBounds { f.insert(.clipToBounds) }
    if visual.clipFade != d.clipFade { f.insert(.clipFade) }
    if visual.layerIsolation != d.layerIsolation { f.insert(.layerIsolation) }
    if visual.liveBackground != nil { f.insert(.liveBackground) }
    if visual.liveOpacity != nil { f.insert(.liveOpacity) }
    if visual.liveOffset != nil { f.insert(.liveOffset) }
    if visual.liveScale != nil { f.insert(.liveScale) }
    if visual.liveRotation != nil { f.insert(.liveRotation) }
    if visual.liveCornerRadii != nil { f.insert(.liveCornerRadii) }
    if visual.liveBlur != nil { f.insert(.liveBlur) }
    if visual.effectSpec != nil { f.insert(.effectSpec) }
    if visual.zIndex != d.zIndex { f.insert(.zIndex) }
    if visual.stickyPin != d.stickyPin { f.insert(.stickyPin) }
    if visual.canvasPrimitives != d.canvasPrimitives { f.insert(.canvasPrimitives) }
    if visual.offset != d.offset { f.insert(.offset) }
    if visual.allowsHitTesting != d.allowsHitTesting { f.insert(.allowsHitTesting) }
    if visual.isVisuallyHidden != d.isVisuallyHidden { f.insert(.isVisuallyHidden) }
    if visual.contentShapeRect != d.contentShapeRect { f.insert(.contentShapeRect) }
    if visual.scale != d.scale || visual.scaleAnchor != d.scaleAnchor { f.insert(.scaleEffect) }
    if visual.rotationRadians != d.rotationRadians || visual.rotationAnchor != d.rotationAnchor {
      f.insert(.rotationEffect)
    }
    if visual.clipShapePrimitives != d.clipShapePrimitives { f.insert(.clipShapePrimitives) }
  }

  private func inferSemanticFields(into f: inout StylePatchFields) {
    if motionSpec != nil { f.insert(.motion) }
    if transition != nil { f.insert(.transition) }
    if !loopSpecs.isEmpty { f.insert(.loopSpecs) }
    if textContentTransition != .none { f.insert(.textContentTransition) }
    if scrollEnabled || scrollAxisLock != .none { f.insert(.scroll) }
    if id != nil { f.insert(.id) }
    if role != nil { f.insert(.role) }
    if label != nil { f.insert(.label) }
    if value != nil { f.insert(.value) }
    if accessibilityDescription != nil { f.insert(.description) }
    if checked != nil { f.insert(.checked) }
    if disabled { f.insert(.disabled) }
    if focusable != nil { f.insert(.focusable) }
    if modal { f.insert(.modal) }
    if collapsed { f.insert(.collapsed) }
    if accessibilityHidden { f.insert(.accessibilityHidden) }
    if !accessibilityTraits.isEmpty { f.insert(.accessibilityTraits) }
    if accessibilityIdentifier != nil { f.insert(.accessibilityIdentifier) }
    if liveRegion != .off { f.insert(.liveRegion) }
    if setIndex != nil { f.insert(.setIndex) }
    if setSize != nil { f.insert(.setSize) }
    if textSelection != nil { f.insert(.textSelection) }
    if textColor != nil { f.insert(.textColor) }
    if fontSize != nil { f.insert(.fontSize) }
    if fontWeight != nil { f.insert(.fontWeight) }
    if foregroundStyle != nil { f.insert(.foregroundStyle) }
    if secondaryForegroundStyle != nil { f.insert(.secondaryForegroundStyle) }
    if tertiaryForegroundStyle != nil { f.insert(.tertiaryForegroundStyle) }
    if textFont != nil { f.insert(.textFont) }
    if semanticFont != nil { f.insert(.semanticFont) }
    if fontDesign != nil { f.insert(.fontDesign) }
    if fontWidth != nil { f.insert(.fontWidth) }
    if fontFamily != nil { f.insert(.fontFamily) }
    if isBold != nil { f.insert(.isBold) }
    if isItalic != nil { f.insert(.isItalic) }
    if isUnderlined != nil { f.insert(.isUnderlined) }
    if isStrikethrough != nil { f.insert(.isStrikethrough) }
    if multilineTextAlignment != nil { f.insert(.multilineTextAlignment) }
    if lineLimit != nil { f.insert(.lineLimit) }
    if truncationMode != nil { f.insert(.truncationMode) }
    if minimumScaleFactor != nil { f.insert(.minimumScaleFactor) }
    if baselineOffset != nil { f.insert(.baselineOffset) }
    if onPress != nil { f.insert(.onPress) }
    if onHover != nil { f.insert(.onHover) }
    if onTextChange != nil { f.insert(.onTextChange) }
    if onPointer != nil { f.insert(.onPointer) }
    if onKeyDown != nil { f.insert(.onKeyDown) }
    if onIncrement != nil { f.insert(.onIncrement) }
    if onDecrement != nil { f.insert(.onDecrement) }
    if multiTap != nil { f.insert(.multiTap) }
    if !gestures.isEmpty { f.insert(.gestures) }
    if keyboardShortcut != nil { f.insert(.keyboardShortcut) }
    if draggable != nil { f.insert(.draggable) }
    if dropDestination != nil { f.insert(.dropDestination) }
    if isWindowDragRegion { f.insert(.isWindowDragRegion) }
    if cursorStyle != nil { f.insert(.cursorStyle) }
    if focusEffectDisabled { f.insert(.focusEffectDisabled) }
  }
}
