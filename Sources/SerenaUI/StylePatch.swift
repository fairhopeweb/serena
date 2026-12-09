package import SerenaA11y
package import SerenaCore
package import SerenaHost
package import SerenaLayout
package import SerenaMotion
package import SerenaRuntime
package import SerenaText

/// Multi-tap gesture specification attached to a node's `StylePatch` and `ActionRecord`.
package final class MultiTapHandler {
  package let count: Int
  package let action: @AppActor () -> Void

  package init(count: Int, action: @escaping @AppActor () -> Void) {
    self.count = max(count, 2)
    self.action = action
  }
}

/// Flat, non-generic style, visual, motion, semantic, scroll, and interaction patch.
///
/// Chaining commutative modifiers mutates fields directly on one flat Copy-on-Write `StylePatch`
/// value rather than nesting generic wrapper trees.
package struct StylePatch {
  private var storage: StylePatchStorage

  /// Fast zero-argument initializer avoiding default-argument materialization on lowering stacks.
  package init() {
    self.storage = StylePatchStorage()
  }

  package init(
    assigned: StylePatchFields? = nil,
    layout: CompactStyle = CompactStyle(),
    visual: NodeVisual = NodeVisual(),
    scrollEnabled: Bool = false,
    scrollAxisLock: ScrollAxisLock = .none,
    id: String? = nil,
    role: SemanticRole? = nil,
    label: String? = nil,
    value: String? = nil,
    checked: Bool? = nil,
    disabled: Bool = false,
    focusable: Bool? = nil,
    liveRegion: LiveRegionPoliteness = .off,
    onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)? = nil,
    onKeyDown: (@AppActor (KeyEvent) -> Bool)? = nil,
    onIncrement: (@AppActor () -> Void)? = nil,
    onDecrement: (@AppActor () -> Void)? = nil,
    layoutPriority: Float? = nil
  ) {
    let storage = StylePatchStorage()
    storage.layout = layout
    storage.visual = visual
    storage.scrollEnabled = scrollEnabled
    storage.scrollAxisLock = scrollAxisLock
    storage.id = id
    storage.role = role
    storage.label = label
    storage.value = value
    storage.checked = checked
    storage.disabled = disabled
    storage.focusable = focusable
    storage.liveRegion = liveRegion
    storage.onPointer = onPointer
    storage.onKeyDown = onKeyDown
    storage.onIncrement = onIncrement
    storage.onDecrement = onDecrement
    storage.layoutPriority = layoutPriority
    storage.assigned = assigned ?? storage.inferAssignedFields()
    self.storage = storage
  }

  private mutating func ensureUnique() -> StylePatchStorage {
    if !isKnownUniquelyReferenced(&storage) {
      storage = storage.copy()
    }
    return storage
  }

  /// Identity of the underlying CoW storage instance.
  package var storageIdentity: ObjectIdentifier { ObjectIdentifier(storage) }

  /// Applies every explicitly assigned field of `overlay` onto `self`, mutating backing storage
  /// in place when uniquely referenced.
  package mutating func formMerge(with overlay: StylePatch) {
    guard !overlay.storage.assigned.isEmpty else { return }
    ensureUnique().merge(from: overlay.storage)
  }

  /// Returns `self` with every explicitly assigned field of `overlay` applied on top, reusing
  /// backing storage in place when uniquely referenced.
  package consuming func merged(with overlay: StylePatch) -> StylePatch {
    self.formMerge(with: overlay)
    return self
  }
}

extension StylePatch {
  package var assigned: StylePatchFields {
    get { storage.assigned }
    set { ensureUnique().assigned = newValue }
  }

  package var layout: CompactStyle {
    _read { yield storage.layout }
    _modify { yield &ensureUnique().layout }
  }

  package var visual: NodeVisual {
    _read { yield storage.visual }
    _modify { yield &ensureUnique().visual }
  }

  package var gridColumns: [GridTrack] {
    get { storage.gridColumns }
    _modify { yield &ensureUnique().gridColumns }
  }

  package var gridRows: [GridTrack] {
    get { storage.gridRows }
    _modify { yield &ensureUnique().gridRows }
  }

  package var motionSpec: MotionAnimationSpec? {
    get { storage.motionSpec }
    set { ensureUnique().motionSpec = newValue }
  }

  package var motion: MotionCurve? {
    get { storage.motionSpec?.curve }
    set { ensureUnique().motionSpec = newValue.map { MotionAnimationSpec(curve: $0) } }
  }

  package var transition: Transition? {
    get { storage.transition }
    set { ensureUnique().transition = newValue }
  }

  package var loopSpecs: [LoopSpec] {
    get { storage.loopSpecs }
    _modify { yield &ensureUnique().loopSpecs }
  }

  package var textContentTransition: TextContentTransitionMode {
    get { storage.textContentTransition }
    set { ensureUnique().textContentTransition = newValue }
  }

  package var scrollEnabled: Bool {
    get { storage.scrollEnabled }
    set { ensureUnique().scrollEnabled = newValue }
  }

  package var scrollAxisLock: ScrollAxisLock {
    get { storage.scrollAxisLock }
    set { ensureUnique().scrollAxisLock = newValue }
  }

  package var id: String? {
    get { storage.id }
    set { ensureUnique().id = newValue }
  }

  package var role: SemanticRole? {
    get { storage.role }
    set { ensureUnique().role = newValue }
  }

  package var label: String? {
    get { storage.label }
    set { ensureUnique().label = newValue }
  }

  package var value: String? {
    get { storage.value }
    set { ensureUnique().value = newValue }
  }

  package var accessibilityDescription: String? {
    get { storage.accessibilityDescription }
    set { ensureUnique().accessibilityDescription = newValue }
  }

  package var checked: Bool? {
    get { storage.checked }
    set { ensureUnique().checked = newValue }
  }

  package var disabled: Bool {
    get { storage.disabled }
    set { ensureUnique().disabled = newValue }
  }

  package var focusable: Bool? {
    get { storage.focusable }
    set { ensureUnique().focusable = newValue }
  }

  package var modal: Bool {
    get { storage.modal }
    set { ensureUnique().modal = newValue }
  }

  package var collapsed: Bool {
    get { storage.collapsed }
    set { ensureUnique().collapsed = newValue }
  }

  package var accessibilityHidden: Bool {
    get { storage.accessibilityHidden }
    set { ensureUnique().accessibilityHidden = newValue }
  }

  package var accessibilityTraits: AccessibilityTraits {
    get { storage.accessibilityTraits }
    set { ensureUnique().accessibilityTraits = newValue }
  }

  package var accessibilityIdentifier: String? {
    get { storage.accessibilityIdentifier }
    set { ensureUnique().accessibilityIdentifier = newValue }
  }

  package var liveRegion: LiveRegionPoliteness {
    get { storage.liveRegion }
    set { ensureUnique().liveRegion = newValue }
  }

  package var setIndex: Int? {
    get { storage.setIndex }
    set { ensureUnique().setIndex = newValue }
  }

  package var setSize: Int? {
    get { storage.setSize }
    set { ensureUnique().setSize = newValue }
  }

  package var textSelection: Range<Int>? {
    get { storage.textSelection }
    set { ensureUnique().textSelection = newValue }
  }

  package var textColor: Color? {
    get { storage.textColor }
    set { ensureUnique().textColor = newValue }
  }

  package var fontSize: Float? {
    get { storage.fontSize }
    set { ensureUnique().fontSize = newValue }
  }

  package var fontWeight: FontWeight? {
    get { storage.fontWeight }
    set { ensureUnique().fontWeight = newValue }
  }

  package var backgroundStyle: AnyShapeStyle? {
    get { storage.backgroundStyle }
    set { ensureUnique().backgroundStyle = newValue }
  }

  package var defaultPaddingEdges: Edge.Set {
    get { storage.defaultPaddingEdges }
    set { ensureUnique().defaultPaddingEdges = newValue }
  }

  package var expandWidth: Bool {
    get { storage.expandWidth }
    set { ensureUnique().expandWidth = newValue }
  }

  package var expandHeight: Bool {
    get { storage.expandHeight }
    set { ensureUnique().expandHeight = newValue }
  }

  package var frameAlignment: Alignment? {
    get { storage.frameAlignment }
    set { ensureUnique().frameAlignment = newValue }
  }

  package var foregroundStyle: AnyShapeStyle? {
    get { storage.foregroundStyle }
    set { ensureUnique().foregroundStyle = newValue }
  }

  package var secondaryForegroundStyle: AnyShapeStyle? {
    get { storage.secondaryForegroundStyle }
    set { ensureUnique().secondaryForegroundStyle = newValue }
  }

  package var tertiaryForegroundStyle: AnyShapeStyle? {
    get { storage.tertiaryForegroundStyle }
    set { ensureUnique().tertiaryForegroundStyle = newValue }
  }

  package var textFont: TextStyle? {
    get { storage.textFont }
    set { ensureUnique().textFont = newValue }
  }

  package var semanticFont: Font? {
    get { storage.semanticFont }
    set { ensureUnique().semanticFont = newValue }
  }

  package var fontDesign: FontDesign? {
    get { storage.fontDesign }
    set { ensureUnique().fontDesign = newValue }
  }

  package var fontWidth: FontWidth? {
    get { storage.fontWidth }
    set { ensureUnique().fontWidth = newValue }
  }

  package var fontFamily: String? {
    get { storage.fontFamily }
    set { ensureUnique().fontFamily = newValue }
  }

  package var isBold: Bool? {
    get { storage.isBold }
    set { ensureUnique().isBold = newValue }
  }

  package var isItalic: Bool? {
    get { storage.isItalic }
    set { ensureUnique().isItalic = newValue }
  }

  package var isUnderlined: Bool? {
    get { storage.isUnderlined }
    set { ensureUnique().isUnderlined = newValue }
  }

  package var isStrikethrough: Bool? {
    get { storage.isStrikethrough }
    set { ensureUnique().isStrikethrough = newValue }
  }

  package var multilineTextAlignment: TextAlignment? {
    get { storage.multilineTextAlignment }
    set { ensureUnique().multilineTextAlignment = newValue }
  }

  package var lineLimit: Int? {
    get { storage.lineLimit }
    set { ensureUnique().lineLimit = newValue }
  }

  package var truncationMode: TruncationMode? {
    get { storage.truncationMode }
    set { ensureUnique().truncationMode = newValue }
  }

  package var minimumScaleFactor: Float? {
    get { storage.minimumScaleFactor }
    set { ensureUnique().minimumScaleFactor = newValue }
  }

  package var baselineOffset: Float? {
    get { storage.baselineOffset }
    set { ensureUnique().baselineOffset = newValue }
  }
}

extension StylePatch {
  package var onPress: (@AppActor () -> Void)? {
    get { storage.onPress }
    set { ensureUnique().onPress = newValue }
  }

  package var onHover: (@AppActor (Bool) -> Void)? {
    get { storage.onHover }
    set { ensureUnique().onHover = newValue }
  }

  package var onTextChange: (@AppActor (String) -> Void)? {
    get { storage.onTextChange }
    set { ensureUnique().onTextChange = newValue }
  }

  package var onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)? {
    get { storage.onPointer }
    set {
      let unique = ensureUnique()
      unique.onPointer = newValue
      unique.assigned.insert(.onPointer)
    }
  }

  package var onKeyDown: (@AppActor (KeyEvent) -> Bool)? {
    get { storage.onKeyDown }
    set {
      let unique = ensureUnique()
      unique.onKeyDown = newValue
      unique.assigned.insert(.onKeyDown)
    }
  }

  package var onIncrement: (@AppActor () -> Void)? {
    get { storage.onIncrement }
    set {
      let unique = ensureUnique()
      unique.onIncrement = newValue
      unique.assigned.insert(.onIncrement)
    }
  }

  package var onDecrement: (@AppActor () -> Void)? {
    get { storage.onDecrement }
    set {
      let unique = ensureUnique()
      unique.onDecrement = newValue
      unique.assigned.insert(.onDecrement)
    }
  }

  package var multiTap: MultiTapHandler? {
    get { storage.multiTap }
    set {
      let unique = ensureUnique()
      unique.multiTap = newValue
      unique.assigned.insert(.multiTap)
    }
  }

  package var gestures: [GestureAttachment] {
    get { storage.gestures }
    _modify { yield &ensureUnique().gestures }
  }

  package var keyboardShortcut: KeyboardShortcut? {
    get { storage.keyboardShortcut }
    set { ensureUnique().keyboardShortcut = newValue }
  }

  package var draggable: DraggableSpec? {
    get { storage.draggable }
    set { ensureUnique().draggable = newValue }
  }

  package var dropDestination: DropDestinationSpec? {
    get { storage.dropDestination }
    set { ensureUnique().dropDestination = newValue }
  }

  package var layoutPriority: Float? {
    get { storage.layoutPriority }
    set {
      let unique = ensureUnique()
      unique.layoutPriority = newValue
      unique.layout.layoutPriority = (newValue?.isFinite == true) ? (newValue ?? 0) : 0
      unique.assigned.insert(.layoutPriority)
    }
  }

  package var isWindowDragRegion: Bool {
    get { storage.isWindowDragRegion }
    set { ensureUnique().isWindowDragRegion = newValue }
  }

  package var cursorStyle: CursorStyle? {
    get { storage.cursorStyle }
    set { ensureUnique().cursorStyle = newValue }
  }

  package var focusEffectDisabled: Bool {
    get { storage.focusEffectDisabled }
    set { ensureUnique().focusEffectDisabled = newValue }
  }
}
