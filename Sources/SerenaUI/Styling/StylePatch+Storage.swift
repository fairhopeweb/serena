import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime

internal let defaultCompactStyle = CompactStyle()

internal protocol StyleBoxDefault {
  static var empty: Self { get }
  static var fields: StylePatchFields { get }
  mutating func merge(from overlay: Self, fields: StylePatchFields)
}

/// Lazy single-word Copy-on-Write box for `StylePatchStorage` sub-structs.
internal struct StyleLazyBox<Value: StyleBoxDefault> {
  private final class Ref {
    var value: Value
    init(_ value: Value) { self.value = value }
  }

  private var ref: Ref?

  internal init() {}

  internal var valueIfAllocated: Value? { ref?.value }

  internal mutating func merge(from overlay: Self, fields: StylePatchFields) {
    // An unallocated overlay can still explicitly reset fields to their defaults.
    guard ref != nil || overlay.ref != nil, !Value.fields.isDisjoint(with: fields) else { return }
    current.merge(from: overlay.current, fields: fields)
  }

  internal var current: Value {
    _read {
      if let ref {
        yield ref.value
      } else {
        yield Value.empty
      }
    }
    _modify {
      let box: Ref
      if isKnownUniquelyReferenced(&ref), let existing = ref {
        box = existing
      } else {
        box = Ref(ref?.value ?? Value.empty)
        ref = box
      }
      yield &box.value
    }
  }
}

// MARK: - Cohesive Sub-Structs

internal struct StyleLayoutBox: StyleBoxDefault {
  internal static let empty = StyleLayoutBox()
  internal static let fields: StylePatchFields = [
    .display, .direction, .wrap, .alignItems, .alignSelf, .justifyContent, .position, .padding,
    .defaultPadding, .margin, .borderLayout, .insets, .rowGap, .columnGap, .width, .height,
    .minWidth, .minHeight, .maxWidth, .maxHeight, .expandWidth, .expandHeight, .frameAlignment,
    .flexGrow, .flexShrink, .aspectRatio, .gridSpan, .gridTemplate, .layoutPriority,
  ]

  internal var compact = defaultCompactStyle
  internal var gridColumns: [GridTrack] = []
  internal var gridRows: [GridTrack] = []
  internal var defaultPaddingEdges: Edge.Set = []
  internal var expandWidth = false
  internal var expandHeight = false
  internal var frameAlignment: Alignment?
  internal var layoutPriority: Float?

  internal mutating func merge(from o: StyleLayoutBox, fields f: StylePatchFields) {
    if f.contains(.display) { compact.display = o.compact.display }
    if f.contains(.direction) { compact.direction = o.compact.direction }
    if f.contains(.wrap) { compact.wrap = o.compact.wrap }
    if f.contains(.alignItems) { compact.alignItems = o.compact.alignItems }
    if f.contains(.alignSelf) { compact.alignSelf = o.compact.alignSelf }
    if f.contains(.justifyContent) { compact.justifyContent = o.compact.justifyContent }
    if f.contains(.position) { compact.position = o.compact.position }
    if f.contains(.padding) { compact.padding = o.compact.padding }
    if f.contains(.defaultPadding) { defaultPaddingEdges = o.defaultPaddingEdges }
    if f.contains(.margin) { compact.margin = o.compact.margin }
    if f.contains(.borderLayout) { compact.border = o.compact.border }
    if f.contains(.insets) { compact.insets = o.compact.insets }
    if f.contains(.rowGap) { compact.rowGap = o.compact.rowGap }
    if f.contains(.columnGap) { compact.columnGap = o.compact.columnGap }
    if f.contains(.width) { compact.width = o.compact.width }
    if f.contains(.height) { compact.height = o.compact.height }
    if f.contains(.minWidth) { compact.minWidth = o.compact.minWidth }
    if f.contains(.minHeight) { compact.minHeight = o.compact.minHeight }
    if f.contains(.maxWidth) { compact.maxWidth = o.compact.maxWidth }
    if f.contains(.maxHeight) { compact.maxHeight = o.compact.maxHeight }
    if f.contains(.expandWidth) { expandWidth = o.expandWidth }
    if f.contains(.expandHeight) { expandHeight = o.expandHeight }
    if f.contains(.frameAlignment) { frameAlignment = o.frameAlignment }
    if f.contains(.flexGrow) { compact.flexGrow = o.compact.flexGrow }
    if f.contains(.flexShrink) { compact.flexShrink = o.compact.flexShrink }
    if f.contains(.aspectRatio) { compact.aspectRatio = o.compact.aspectRatio }
    if f.contains(.gridSpan) {
      compact.gridColumnSpan = o.compact.gridColumnSpan
      compact.gridRowSpan = o.compact.gridRowSpan
    }
    if f.contains(.gridTemplate) {
      gridColumns = o.gridColumns
      gridRows = o.gridRows
    }
    if f.contains(.layoutPriority) {
      layoutPriority = o.layoutPriority
      compact.layoutPriority = o.compact.layoutPriority
    }
  }

  internal func inferAssignedFields(into f: inout StylePatchFields) {
    let d = defaultCompactStyle
    if compact.display != d.display { f.insert(.display) }
    if compact.direction != d.direction { f.insert(.direction) }
    if compact.wrap != d.wrap { f.insert(.wrap) }
    if compact.alignItems != d.alignItems { f.insert(.alignItems) }
    if compact.alignSelf != d.alignSelf { f.insert(.alignSelf) }
    if compact.justifyContent != d.justifyContent { f.insert(.justifyContent) }
    if compact.position != d.position { f.insert(.position) }
    if compact.padding != d.padding { f.insert(.padding) }
    if !defaultPaddingEdges.isEmpty { f.insert(.defaultPadding) }
    if compact.margin != d.margin { f.insert(.margin) }
    if compact.border != d.border { f.insert(.borderLayout) }
    if compact.insets != d.insets { f.insert(.insets) }
    if compact.rowGap != d.rowGap { f.insert(.rowGap) }
    if compact.columnGap != d.columnGap { f.insert(.columnGap) }
    if compact.width != d.width { f.insert(.width) }
    if compact.height != d.height { f.insert(.height) }
    if compact.minWidth != d.minWidth { f.insert(.minWidth) }
    if compact.minHeight != d.minHeight { f.insert(.minHeight) }
    if compact.maxWidth != d.maxWidth { f.insert(.maxWidth) }
    if compact.maxHeight != d.maxHeight { f.insert(.maxHeight) }
    if expandWidth { f.insert(.expandWidth) }
    if expandHeight { f.insert(.expandHeight) }
    if frameAlignment != nil { f.insert(.frameAlignment) }
    if compact.flexGrow != d.flexGrow { f.insert(.flexGrow) }
    if compact.flexShrink != d.flexShrink { f.insert(.flexShrink) }
    if compact.aspectRatio != d.aspectRatio { f.insert(.aspectRatio) }
    if compact.gridColumnSpan != d.gridColumnSpan || compact.gridRowSpan != d.gridRowSpan {
      f.insert(.gridSpan)
    }
    if !gridColumns.isEmpty || !gridRows.isEmpty { f.insert(.gridTemplate) }
    if layoutPriority != nil || compact.layoutPriority != d.layoutPriority {
      f.insert(.layoutPriority)
    }
  }
}

internal struct StyleVisualBox: StyleBoxDefault {
  internal static let empty = StyleVisualBox()
  internal static let fields: StylePatchFields = [
    .background, .backgroundStyle, .gradient, .border, .cornerRadii, .shadow, .opacity,
    .brightness, .blendMode, .backdropBlur, .layerBlur, .clipToBounds, .clipFade, .layerIsolation,
    .liveBackground,
    .liveOpacity, .liveOffset, .liveScale, .liveRotation, .liveCornerRadii, .liveBlur,
    .effectSpec, .zIndex, .stickyPin, .canvasPrimitives, .offset, .allowsHitTesting,
    .isVisuallyHidden, .contentShapeRect, .scaleEffect, .rotationEffect, .clipShapePrimitives,
    .motion, .transition, .loopSpecs, .textContentTransition, .textColor, .fontSize,
  ]

  internal var textColor: Color?
  internal var fontSize: Float?
  internal var node = NodeVisual.empty
  internal var backgroundStyle: AnyShapeStyle?
  internal var motionSpec: MotionAnimationSpec?
  internal var transition: Transition?
  internal var loopSpecs: [LoopSpec] = []
  internal var textContentTransition: TextContentTransitionMode = .none

  internal mutating func merge(from o: StyleVisualBox, fields f: StylePatchFields) {
    if f.contains(.textColor) { textColor = o.textColor }
    if f.contains(.fontSize) { fontSize = o.fontSize }
    if f.contains(.background) { node.background = o.node.background }
    if f.contains(.backgroundStyle) { backgroundStyle = o.backgroundStyle }
    if f.contains(.gradient) { node.gradient = o.node.gradient }
    if f.contains(.border) {
      node.borderColor = o.node.borderColor
      node.borderWidth = o.node.borderWidth
    }
    if f.contains(.cornerRadii) { node.cornerRadii = o.node.cornerRadii }
    if f.contains(.shadow) {
      node.shadowColor = o.node.shadowColor
      node.shadowSigma = o.node.shadowSigma
      node.shadowOffset = o.node.shadowOffset
    }
    if f.contains(.opacity) { node.opacity = o.node.opacity }
    if f.contains(.backdropBlur) { node.backdropBlurSigma = o.node.backdropBlurSigma }
    if f.contains(.layerBlur) { node.layerBlurSigma = o.node.layerBlurSigma }
    if f.contains(.clipToBounds) { node.clipToBounds = o.node.clipToBounds }
    if f.contains(.clipFade) { node.clipFade = o.node.clipFade }
    if f.contains(.blendMode) { node.blendMode = o.node.blendMode }
    if f.contains(.brightness) { node.brightness = o.node.brightness }
    if f.contains(.layerIsolation) { node.layerIsolation = o.node.layerIsolation }
    if f.contains(.liveBackground) { node.liveBackground = o.node.liveBackground }
    if f.contains(.liveOpacity) { node.liveOpacity = o.node.liveOpacity }
    if f.contains(.liveOffset) { node.liveOffset = o.node.liveOffset }
    if f.contains(.liveScale) { node.liveScale = o.node.liveScale }
    if f.contains(.liveRotation) { node.liveRotation = o.node.liveRotation }
    if f.contains(.liveCornerRadii) { node.liveCornerRadii = o.node.liveCornerRadii }
    if f.contains(.liveBlur) { node.liveBlur = o.node.liveBlur }
    if f.contains(.effectSpec) { node.effectSpec = o.node.effectSpec }
    if f.contains(.zIndex) { node.zIndex = o.node.zIndex }
    if f.contains(.stickyPin) { node.stickyPin = o.node.stickyPin }
    if f.contains(.canvasPrimitives) { node.canvasPrimitives = o.node.canvasPrimitives }
    if f.contains(.offset) { node.offset = o.node.offset }
    if f.contains(.allowsHitTesting) { node.allowsHitTesting = o.node.allowsHitTesting }
    if f.contains(.isVisuallyHidden) { node.isVisuallyHidden = o.node.isVisuallyHidden }
    if f.contains(.contentShapeRect) { node.contentShapeRect = o.node.contentShapeRect }
    if f.contains(.scaleEffect) {
      node.scale = o.node.scale
      node.scaleAnchor = o.node.scaleAnchor
    }
    if f.contains(.rotationEffect) {
      node.rotationRadians = o.node.rotationRadians
      node.rotationAnchor = o.node.rotationAnchor
    }
    if f.contains(.clipShapePrimitives) { node.clipShapePrimitives = o.node.clipShapePrimitives }
    if f.contains(.motion) { motionSpec = o.motionSpec }
    if f.contains(.transition) { transition = o.transition }
    if f.contains(.loopSpecs) { loopSpecs.append(contentsOf: o.loopSpecs) }
    if f.contains(.textContentTransition) { textContentTransition = o.textContentTransition }
  }

  internal func inferAssignedFields(into f: inout StylePatchFields) {
    if textColor != nil { f.insert(.textColor) }
    if fontSize != nil { f.insert(.fontSize) }
    let d = NodeVisual.empty
    if node.background != d.background { f.insert(.background) }
    if backgroundStyle != nil { f.insert(.backgroundStyle) }
    if node.gradient != d.gradient { f.insert(.gradient) }
    if node.borderColor != d.borderColor || node.borderWidth != d.borderWidth {
      f.insert(.border)
    }
    if node.cornerRadii != d.cornerRadii { f.insert(.cornerRadii) }
    if node.shadowColor != d.shadowColor || node.shadowSigma != d.shadowSigma
      || node.shadowOffset != d.shadowOffset
    {
      f.insert(.shadow)
    }
    if node.opacity != d.opacity { f.insert(.opacity) }
    if node.backdropBlurSigma != d.backdropBlurSigma { f.insert(.backdropBlur) }
    if node.layerBlurSigma != d.layerBlurSigma { f.insert(.layerBlur) }
    if node.clipToBounds != d.clipToBounds { f.insert(.clipToBounds) }
    if node.clipFade != d.clipFade { f.insert(.clipFade) }
    if node.blendMode != d.blendMode { f.insert(.blendMode) }
    if node.brightness != d.brightness { f.insert(.brightness) }
    if node.layerIsolation != d.layerIsolation { f.insert(.layerIsolation) }
    if node.liveBackground != nil { f.insert(.liveBackground) }
    if node.liveOpacity != nil { f.insert(.liveOpacity) }
    if node.liveOffset != nil { f.insert(.liveOffset) }
    if node.liveScale != nil { f.insert(.liveScale) }
    if node.liveRotation != nil { f.insert(.liveRotation) }
    if node.liveCornerRadii != nil { f.insert(.liveCornerRadii) }
    if node.liveBlur != nil { f.insert(.liveBlur) }
    if node.effectSpec != nil { f.insert(.effectSpec) }
    if node.zIndex != d.zIndex { f.insert(.zIndex) }
    if node.stickyPin != d.stickyPin { f.insert(.stickyPin) }
    if node.canvasPrimitives != d.canvasPrimitives { f.insert(.canvasPrimitives) }
    if node.offset != d.offset { f.insert(.offset) }
    if node.allowsHitTesting != d.allowsHitTesting { f.insert(.allowsHitTesting) }
    if node.isVisuallyHidden != d.isVisuallyHidden { f.insert(.isVisuallyHidden) }
    if node.contentShapeRect != d.contentShapeRect { f.insert(.contentShapeRect) }
    if node.scale != d.scale || node.scaleAnchor != d.scaleAnchor { f.insert(.scaleEffect) }
    if node.rotationRadians != d.rotationRadians || node.rotationAnchor != d.rotationAnchor {
      f.insert(.rotationEffect)
    }
    if node.clipShapePrimitives != d.clipShapePrimitives { f.insert(.clipShapePrimitives) }
    if motionSpec != nil { f.insert(.motion) }
    if transition != nil { f.insert(.transition) }
    if !loopSpecs.isEmpty { f.insert(.loopSpecs) }
    if textContentTransition != .none { f.insert(.textContentTransition) }
  }
}

internal struct StyleSemanticsBox: StyleBoxDefault {
  internal static let empty = StyleSemanticsBox()
  internal static let fields: StylePatchFields = [
    .id, .role, .label, .value, .description, .checked, .disabled, .focusable, .modal, .collapsed,
    .accessibilityHidden, .accessibilityTraits, .accessibilityIdentifier, .liveRegion,
    .setIndex, .setSize, .textSelection,
  ]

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

  internal mutating func merge(from o: StyleSemanticsBox, fields f: StylePatchFields) {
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
    if f.contains(.accessibilityTraits) { accessibilityTraits.formUnion(o.accessibilityTraits) }
    if f.contains(.accessibilityIdentifier) { accessibilityIdentifier = o.accessibilityIdentifier }
    if f.contains(.liveRegion) { liveRegion = o.liveRegion }
    if f.contains(.setIndex) { setIndex = o.setIndex }
    if f.contains(.setSize) { setSize = o.setSize }
    if f.contains(.textSelection) { textSelection = o.textSelection }
  }

  internal func inferAssignedFields(into f: inout StylePatchFields) {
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
  }
}

internal struct StyleInteractionBox: StyleBoxDefault {
  internal static var empty: StyleInteractionBox { StyleInteractionBox() }
  internal static let fields: StylePatchFields = [
    .scroll, .onPress, .onHover, .onTextChange, .onPointer, .onKeyDown, .onIncrement, .onDecrement,
    .multiTap, .gestures, .keyboardShortcut, .draggable, .dropDestination, .isWindowDragRegion,
    .cursorStyle, .focusEffectDisabled,
  ]

  internal var scrollEnabled = false
  internal var scrollAxisLock: ScrollAxisLock = .none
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
  internal var isWindowDragRegion = false
  internal var cursorStyle: CursorStyle?
  internal var focusEffectDisabled = false

  internal mutating func merge(from o: StyleInteractionBox, fields f: StylePatchFields) {
    if f.contains(.scroll) {
      scrollEnabled = o.scrollEnabled
      scrollAxisLock = o.scrollAxisLock
    }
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

  internal func inferAssignedFields(into f: inout StylePatchFields) {
    if scrollEnabled || scrollAxisLock != .none { f.insert(.scroll) }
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

// MARK: - StylePatchStorage

/// Copy-on-Write backing for `StylePatch` with lazy boxes and a sparse text environment.
internal final class StylePatchStorage {
  internal var assigned: StylePatchFields = []
  internal var layoutBox = StyleLazyBox<StyleLayoutBox>()
  internal var visualBox = StyleLazyBox<StyleVisualBox>()
  internal var textEnvironment = EnvironmentValues()
  internal var semanticsBox = StyleLazyBox<StyleSemanticsBox>()
  internal var interactionBox = StyleLazyBox<StyleInteractionBox>()

  internal func copy() -> StylePatchStorage {
    let clone = StylePatchStorage()
    clone.assigned = assigned
    clone.layoutBox = layoutBox
    clone.visualBox = visualBox
    clone.textEnvironment = textEnvironment
    clone.semanticsBox = semanticsBox
    clone.interactionBox = interactionBox
    return clone
  }

  internal func merge(from overlay: StylePatchStorage) {
    guard self !== overlay else { return }
    let f = overlay.assigned
    layoutBox.merge(from: overlay.layoutBox, fields: f)
    visualBox.merge(from: overlay.visualBox, fields: f)
    if !f.isDisjoint(with: .textEnvironmentGroup) {
      textEnvironment.mergeText(from: overlay.textEnvironment, fields: f)
    }
    semanticsBox.merge(from: overlay.semanticsBox, fields: f)
    interactionBox.merge(from: overlay.interactionBox, fields: f)
    assigned.formUnion(f)
  }

  internal func inferAssignedFields() -> StylePatchFields {
    var fields: StylePatchFields = []
    layoutBox.valueIfAllocated?.inferAssignedFields(into: &fields)
    visualBox.valueIfAllocated?.inferAssignedFields(into: &fields)
    semanticsBox.valueIfAllocated?.inferAssignedFields(into: &fields)
    interactionBox.valueIfAllocated?.inferAssignedFields(into: &fields)
    return fields
  }
}
