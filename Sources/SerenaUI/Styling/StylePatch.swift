package import SerenaA11y
package import SerenaCore
package import SerenaHostSPI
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
/// value backed by lazy sub-boxes rather than nesting generic wrapper trees.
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
    if layout != defaultCompactStyle || layoutPriority != nil {
      storage.layoutBox.current.compact = layout
      storage.layoutBox.current.layoutPriority = layoutPriority
    }
    if visual != NodeVisual.empty {
      storage.visualBox.current.node = visual
    }
    if id != nil || role != nil || label != nil || value != nil || checked != nil || disabled
      || focusable != nil || liveRegion != .off
    {
      storage.semanticsBox.current = StyleSemanticsBox(
        id: id, role: role, label: label, value: value, checked: checked, disabled: disabled,
        focusable: focusable, liveRegion: liveRegion
      )
    }
    if scrollEnabled || scrollAxisLock != .none || onPointer != nil || onKeyDown != nil
      || onIncrement != nil || onDecrement != nil
    {
      storage.interactionBox.current = StyleInteractionBox(
        scrollEnabled: scrollEnabled, scrollAxisLock: scrollAxisLock, onPointer: onPointer,
        onKeyDown: onKeyDown, onIncrement: onIncrement, onDecrement: onDecrement
      )
    }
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

// MARK: - Layout & Visual Properties

extension StylePatch {
  package var assigned: StylePatchFields {
    get { storage.assigned }
    set { ensureUnique().assigned = newValue }
  }

  package var layout: CompactStyle {
    _read { yield storage.layoutBox.current.compact }
    _modify { yield &ensureUnique().layoutBox.current.compact }
  }

  package var visual: NodeVisual {
    _read { yield storage.visualBox.current.node }
    _modify { yield &ensureUnique().visualBox.current.node }
  }

  package var gridColumns: [GridTrack] {
    get { storage.layoutBox.current.gridColumns }
    _modify { yield &ensureUnique().layoutBox.current.gridColumns }
  }

  package var gridRows: [GridTrack] {
    get { storage.layoutBox.current.gridRows }
    _modify { yield &ensureUnique().layoutBox.current.gridRows }
  }

  package var defaultPaddingEdges: Edge.Set {
    get { storage.layoutBox.current.defaultPaddingEdges }
    set { ensureUnique().layoutBox.current.defaultPaddingEdges = newValue }
  }

  package var expandWidth: Bool {
    get { storage.layoutBox.current.expandWidth }
    set { ensureUnique().layoutBox.current.expandWidth = newValue }
  }

  package var expandHeight: Bool {
    get { storage.layoutBox.current.expandHeight }
    set { ensureUnique().layoutBox.current.expandHeight = newValue }
  }

  package var frameAlignment: Alignment? {
    get { storage.layoutBox.current.frameAlignment }
    set { ensureUnique().layoutBox.current.frameAlignment = newValue }
  }

  package var layoutPriority: Float? {
    get { storage.layoutBox.current.layoutPriority }
    set {
      let unique = ensureUnique()
      unique.layoutBox.current.layoutPriority = newValue
      unique.layoutBox.current.compact.layoutPriority =
        (newValue?.isFinite == true) ? (newValue ?? 0) : 0
      unique.assigned.insert(.layoutPriority)
    }
  }

  package var backgroundStyle: AnyShapeStyle? {
    get { storage.visualBox.current.backgroundStyle }
    set { ensureUnique().visualBox.current.backgroundStyle = newValue }
  }

  package var motionSpec: MotionAnimationSpec? {
    get { storage.visualBox.current.motionSpec }
    set { ensureUnique().visualBox.current.motionSpec = newValue }
  }

  package var motion: MotionCurve? {
    get { storage.visualBox.current.motionSpec?.curve }
    set {
      ensureUnique().visualBox.current.motionSpec = newValue.map { MotionAnimationSpec(curve: $0) }
    }
  }

  package var transition: Transition? {
    get { storage.visualBox.current.transition }
    set { ensureUnique().visualBox.current.transition = newValue }
  }

  package var loopSpecs: [LoopSpec] {
    get { storage.visualBox.current.loopSpecs }
    _modify { yield &ensureUnique().visualBox.current.loopSpecs }
  }

  package var textContentTransition: TextContentTransitionMode {
    get { storage.visualBox.current.textContentTransition }
    set { ensureUnique().visualBox.current.textContentTransition = newValue }
  }
}

// MARK: - Typography & Foreground Properties

extension StylePatch {
  package var textColor: Color? {
    get { storage.visualBox.current.textColor }
    set { ensureUnique().visualBox.current.textColor = newValue }
  }

  package var fontSize: Float? {
    get { storage.visualBox.current.fontSize }
    set { ensureUnique().visualBox.current.fontSize = newValue }
  }

  /// Only values selected by `assigned` participate in a merge, including explicit nil resets.
  internal var textEnvironment: EnvironmentValues {
    _read { yield storage.textEnvironment }
    _modify { yield &ensureUnique().textEnvironment }
  }

  package var fontWeight: FontWeight? {
    get { storage.textEnvironment.rawFontWeight }
    set { textEnvironment.fontWeight = newValue }
  }

  package var foregroundStyle: AnyShapeStyle? {
    get { storage.textEnvironment.rawForegroundStyle }
    set { textEnvironment.foregroundStyle = newValue }
  }
}

// MARK: - Semantics

extension StylePatch {
  package var id: String? {
    get { storage.semanticsBox.current.id }
    set { ensureUnique().semanticsBox.current.id = newValue }
  }

  package var role: SemanticRole? {
    get { storage.semanticsBox.current.role }
    set { ensureUnique().semanticsBox.current.role = newValue }
  }

  package var label: String? {
    get { storage.semanticsBox.current.label }
    set { ensureUnique().semanticsBox.current.label = newValue }
  }

  package var value: String? {
    get { storage.semanticsBox.current.value }
    set { ensureUnique().semanticsBox.current.value = newValue }
  }

  package var accessibilityDescription: String? {
    get { storage.semanticsBox.current.accessibilityDescription }
    set { ensureUnique().semanticsBox.current.accessibilityDescription = newValue }
  }

  package var checked: Bool? {
    get { storage.semanticsBox.current.checked }
    set { ensureUnique().semanticsBox.current.checked = newValue }
  }

  package var disabled: Bool {
    get { storage.semanticsBox.current.disabled }
    set { ensureUnique().semanticsBox.current.disabled = newValue }
  }

  package var focusable: Bool? {
    get { storage.semanticsBox.current.focusable }
    set { ensureUnique().semanticsBox.current.focusable = newValue }
  }

  package var modal: Bool {
    get { storage.semanticsBox.current.modal }
    set { ensureUnique().semanticsBox.current.modal = newValue }
  }

  package var collapsed: Bool {
    get { storage.semanticsBox.current.collapsed }
    set { ensureUnique().semanticsBox.current.collapsed = newValue }
  }

  package var accessibilityHidden: Bool {
    get { storage.semanticsBox.current.accessibilityHidden }
    set { ensureUnique().semanticsBox.current.accessibilityHidden = newValue }
  }

  package var accessibilityTraits: AccessibilityTraits {
    get { storage.semanticsBox.current.accessibilityTraits }
    set { ensureUnique().semanticsBox.current.accessibilityTraits = newValue }
  }

  package var accessibilityIdentifier: String? {
    get { storage.semanticsBox.current.accessibilityIdentifier }
    set { ensureUnique().semanticsBox.current.accessibilityIdentifier = newValue }
  }

  package var liveRegion: LiveRegionPoliteness {
    get { storage.semanticsBox.current.liveRegion }
    set { ensureUnique().semanticsBox.current.liveRegion = newValue }
  }

  package var setIndex: Int? {
    get { storage.semanticsBox.current.setIndex }
    set { ensureUnique().semanticsBox.current.setIndex = newValue }
  }

  package var setSize: Int? {
    get { storage.semanticsBox.current.setSize }
    set { ensureUnique().semanticsBox.current.setSize = newValue }
  }

  package var textSelection: Range<Int>? {
    get { storage.semanticsBox.current.textSelection }
    set { ensureUnique().semanticsBox.current.textSelection = newValue }
  }
}

// MARK: - Scroll & Interaction

extension StylePatch {
  package var scrollEnabled: Bool {
    get { storage.interactionBox.current.scrollEnabled }
    set { ensureUnique().interactionBox.current.scrollEnabled = newValue }
  }

  package var scrollAxisLock: ScrollAxisLock {
    get { storage.interactionBox.current.scrollAxisLock }
    set { ensureUnique().interactionBox.current.scrollAxisLock = newValue }
  }

  package var onPress: (@AppActor () -> Void)? {
    get { storage.interactionBox.current.onPress }
    set { ensureUnique().interactionBox.current.onPress = newValue }
  }

  package var onHover: (@AppActor (Bool) -> Void)? {
    get { storage.interactionBox.current.onHover }
    set { ensureUnique().interactionBox.current.onHover = newValue }
  }

  package var onTextChange: (@AppActor (String) -> Void)? {
    get { storage.interactionBox.current.onTextChange }
    set { ensureUnique().interactionBox.current.onTextChange = newValue }
  }

  package var onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)? {
    get { storage.interactionBox.current.onPointer }
    set {
      let unique = ensureUnique()
      unique.interactionBox.current.onPointer = newValue
      unique.assigned.insert(.onPointer)
    }
  }

  package var onKeyDown: (@AppActor (KeyEvent) -> Bool)? {
    get { storage.interactionBox.current.onKeyDown }
    set {
      let unique = ensureUnique()
      unique.interactionBox.current.onKeyDown = newValue
      unique.assigned.insert(.onKeyDown)
    }
  }

  package var onIncrement: (@AppActor () -> Void)? {
    get { storage.interactionBox.current.onIncrement }
    set {
      let unique = ensureUnique()
      unique.interactionBox.current.onIncrement = newValue
      unique.assigned.insert(.onIncrement)
    }
  }

  package var onDecrement: (@AppActor () -> Void)? {
    get { storage.interactionBox.current.onDecrement }
    set {
      let unique = ensureUnique()
      unique.interactionBox.current.onDecrement = newValue
      unique.assigned.insert(.onDecrement)
    }
  }

  package var multiTap: MultiTapHandler? {
    get { storage.interactionBox.current.multiTap }
    set {
      let unique = ensureUnique()
      unique.interactionBox.current.multiTap = newValue
      unique.assigned.insert(.multiTap)
    }
  }

  package var gestures: [GestureAttachment] {
    get { storage.interactionBox.current.gestures }
    _modify { yield &ensureUnique().interactionBox.current.gestures }
  }

  package var keyboardShortcut: KeyboardShortcut? {
    get { storage.interactionBox.current.keyboardShortcut }
    set { ensureUnique().interactionBox.current.keyboardShortcut = newValue }
  }

  package var draggable: DraggableSpec? {
    get { storage.interactionBox.current.draggable }
    set { ensureUnique().interactionBox.current.draggable = newValue }
  }

  package var dropDestination: DropDestinationSpec? {
    get { storage.interactionBox.current.dropDestination }
    set { ensureUnique().interactionBox.current.dropDestination = newValue }
  }

  package var isWindowDragRegion: Bool {
    get { storage.interactionBox.current.isWindowDragRegion }
    set { ensureUnique().interactionBox.current.isWindowDragRegion = newValue }
  }

  package var cursorStyle: CursorStyle? {
    get { storage.interactionBox.current.cursorStyle }
    set { ensureUnique().interactionBox.current.cursorStyle = newValue }
  }

  package var focusEffectDisabled: Bool {
    get { storage.interactionBox.current.focusEffectDisabled }
    set { ensureUnique().interactionBox.current.focusEffectDisabled = newValue }
  }
}
