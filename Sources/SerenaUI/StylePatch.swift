package import SerenaA11y
public import SerenaCore
package import SerenaHost
package import SerenaLayout
package import SerenaMotion
package import SerenaRuntime
package import SerenaText

/// Compact 64-bit bitmask recording which fields of a `StylePatch` were explicitly set.
package struct StylePatchFields: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  package let rawValue: UInt64

  package init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  package static let display = Self(rawValue: 1 << 0)
  package static let direction = Self(rawValue: 1 << 1)
  package static let wrap = Self(rawValue: 1 << 2)
  package static let alignItems = Self(rawValue: 1 << 3)
  package static let alignSelf = Self(rawValue: 1 << 4)
  package static let justifyContent = Self(rawValue: 1 << 5)
  package static let position = Self(rawValue: 1 << 6)
  package static let padding = Self(rawValue: 1 << 7)
  package static let margin = Self(rawValue: 1 << 8)
  package static let borderLayout = Self(rawValue: 1 << 9)
  package static let insets = Self(rawValue: 1 << 10)
  package static let rowGap = Self(rawValue: 1 << 11)
  package static let columnGap = Self(rawValue: 1 << 12)
  package static let width = Self(rawValue: 1 << 13)
  package static let height = Self(rawValue: 1 << 14)
  package static let minWidth = Self(rawValue: 1 << 15)
  package static let minHeight = Self(rawValue: 1 << 16)
  package static let maxWidth = Self(rawValue: 1 << 17)
  package static let maxHeight = Self(rawValue: 1 << 18)
  package static let flexGrow = Self(rawValue: 1 << 19)
  package static let flexShrink = Self(rawValue: 1 << 20)
  package static let aspectRatio = Self(rawValue: 1 << 21)
  package static let gridSpan = Self(rawValue: 1 << 22)
  package static let gridTemplate = Self(rawValue: 1 << 23)
  package static let background = Self(rawValue: 1 << 24)
  package static let gradient = Self(rawValue: 1 << 25)
  package static let border = Self(rawValue: 1 << 26)
  package static let cornerRadii = Self(rawValue: 1 << 27)
  package static let shadow = Self(rawValue: 1 << 28)
  package static let opacity = Self(rawValue: 1 << 29)
  package static let backdropBlur = Self(rawValue: 1 << 30)
  package static let layerBlur = Self(rawValue: 1 << 31)
  package static let clipToBounds = Self(rawValue: 1 << 32)
  package static let layerIsolation = Self(rawValue: 1 << 33)
  package static let liveBackground = Self(rawValue: 1 << 34)
  package static let liveOpacity = Self(rawValue: 1 << 35)
  package static let liveOffset = Self(rawValue: 1 << 36)
  package static let motion = Self(rawValue: 1 << 37)
  package static let transition = Self(rawValue: 1 << 38)
  package static let scroll = Self(rawValue: 1 << 39)
  package static let id = Self(rawValue: 1 << 40)
  package static let role = Self(rawValue: 1 << 41)
  package static let label = Self(rawValue: 1 << 42)
  package static let value = Self(rawValue: 1 << 43)
  package static let description = Self(rawValue: 1 << 44)
  package static let checked = Self(rawValue: 1 << 45)
  package static let disabled = Self(rawValue: 1 << 46)
  package static let focusable = Self(rawValue: 1 << 47)
  package static let modal = Self(rawValue: 1 << 48)
  package static let hidden = Self(rawValue: 1 << 49)
  package static let liveRegion = Self(rawValue: 1 << 50)
  package static let setIndex = Self(rawValue: 1 << 51)
  package static let setSize = Self(rawValue: 1 << 52)
  package static let textSelection = Self(rawValue: 1 << 53)
  package static let textColor = Self(rawValue: 1 << 54)
  package static let fontSize = Self(rawValue: 1 << 55)
  package static let fontWeight = Self(rawValue: 1 << 56)
  package static let onPress = Self(rawValue: 1 << 57)
  package static let onHover = Self(rawValue: 1 << 58)
  package static let onTextChange = Self(rawValue: 1 << 59)
  package static let clipFade = Self(rawValue: 1 << 60)
  package static let zIndex = Self(rawValue: 1 << 61)
  package static let stickyPin = Self(rawValue: 1 << 62)
  package static let canvasPrimitives = Self(rawValue: 1 << 63)
}

/// Flat, non-generic style, visual, motion, semantic, scroll, and interaction patch.
///
/// Chaining modifiers mutates fields directly on one flat Copy-on-Write `StylePatch` value rather
/// than wrapping views in deeply nested generic `ModifiedContent<...>` trees.
package struct StylePatch {
  private var storage: StylePatchStorage

  /// Fast zero-argument initializer avoiding default-argument materialization on lowering stacks.
  package init() {
    self.storage = StylePatchStorage()
  }

  private init(storage: StylePatchStorage) {
    self.storage = storage
  }

  package init(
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
    onTextChange: (@AppActor (String) -> Void)? = nil,
    onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)? = nil,
    onKeyDown: (@AppActor (KeyEvent) -> Bool)? = nil,
    onIncrement: (@AppActor () -> Void)? = nil,
    onDecrement: (@AppActor () -> Void)? = nil,
    layoutPriority: Float? = nil
  ) {
    let storage = StylePatchStorage()
    storage.layout = layout
    storage.visual = visual
    storage.gridColumns = gridColumns
    storage.gridRows = gridRows
    storage.motion = motion
    storage.transition = transition
    storage.scrollEnabled = scrollEnabled
    storage.scrollAxisLock = scrollAxisLock
    storage.id = id
    storage.role = role
    storage.label = label
    storage.value = value
    storage.accessibilityDescription = accessibilityDescription
    storage.checked = checked
    storage.disabled = disabled
    storage.focusable = focusable
    storage.modal = modal
    storage.hidden = hidden
    storage.liveRegion = liveRegion
    storage.setIndex = setIndex
    storage.setSize = setSize
    storage.textSelection = textSelection
    storage.textColor = textColor
    storage.fontSize = fontSize
    storage.fontWeight = fontWeight
    storage.onPress = onPress
    storage.onHover = onHover
    storage.onTextChange = onTextChange
    storage.onPointer = onPointer
    storage.onKeyDown = onKeyDown
    storage.onIncrement = onIncrement
    storage.onDecrement = onDecrement
    storage.layoutPriority = layoutPriority
    if let assigned {
      storage.assigned = assigned
    } else {
      storage.assigned = storage.inferAssignedFields()
    }
    self.storage = storage
  }

  private mutating func ensureUnique() -> StylePatchStorage {
    if !isKnownUniquelyReferenced(&storage) {
      storage = storage.copy()
    }
    return storage
  }

  /// Returns a copy of `self` with every explicitly assigned field of `overlay` applied on top.
  package func merged(with overlay: StylePatch) -> StylePatch {
    guard !overlay.storage.assigned.isEmpty || overlay.storage.hasExtraFields else {
      return self
    }
    let mergedStorage = storage.copy()
    mergedStorage.merge(from: overlay.storage)
    return StylePatch(storage: mergedStorage)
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

  package var motion: MotionCurve? {
    get { storage.motion }
    set { ensureUnique().motion = newValue }
  }

  package var transition: Transition? {
    get { storage.transition }
    set { ensureUnique().transition = newValue }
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

  package var hidden: Bool {
    get { storage.hidden }
    set { ensureUnique().hidden = newValue }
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
    set { ensureUnique().onPointer = newValue }
  }

  package var onKeyDown: (@AppActor (KeyEvent) -> Bool)? {
    get { storage.onKeyDown }
    set { ensureUnique().onKeyDown = newValue }
  }

  package var onIncrement: (@AppActor () -> Void)? {
    get { storage.onIncrement }
    set { ensureUnique().onIncrement = newValue }
  }

  package var onDecrement: (@AppActor () -> Void)? {
    get { storage.onDecrement }
    set { ensureUnique().onDecrement = newValue }
  }

  package var layoutPriority: Float? {
    get { storage.layoutPriority }
    set { ensureUnique().layoutPriority = newValue }
  }
}

/// Concrete, non-generic styled view holding a single flat `StylePatch`.
///
/// Chaining arbitrarily many modifiers keeps the static type permanently `StyledView` with zero
/// generic wrapper nesting.
public struct StyledView: PrimitiveView, ViewLowerable {
  package var stylePatch: StylePatch
  public let provenance: SourceProvenance
  internal let wrapped: any View

  package init<Content: View>(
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
    if effective.assigned.contains(.disabled) && effective.disabled && session.environment.isEnabled
    {
      let previousEnv = session.environment
      var scopedEnv = previousEnv
      scopedEnv.values.isEnabled = false
      session.environment = scopedEnv
      defer { session.environment = previousEnv }
      return scopedEnv.withActive {
        session.lowerView(wrapped, path: path, overlayPatch: effective)
      }
    }
    return session.lowerView(wrapped, path: path, overlayPatch: effective)
  }
}
