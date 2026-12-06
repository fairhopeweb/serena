public import SerenaA11y
public import SerenaCore
public import SerenaHost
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
  public static let zIndex = Self(rawValue: 1 << 61)
  public static let stickyPin = Self(rawValue: 1 << 62)
  public static let canvasPrimitives = Self(rawValue: 1 << 63)
}

/// Flat, non-generic style, visual, motion, semantic, scroll, and interaction patch.
///
/// Chaining modifiers mutates fields directly on one flat Copy-on-Write `StylePatch` value rather
/// than wrapping views in deeply nested generic `ModifiedContent<...>` trees.
public struct StylePatch {
  private var storage: StylePatchStorage

  /// Fast zero-argument initializer avoiding default-argument materialization on lowering stacks.
  public init() {
    self.storage = StylePatchStorage()
  }

  private init(storage: StylePatchStorage) {
    self.storage = storage
  }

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
  public func merged(with overlay: StylePatch) -> StylePatch {
    guard !overlay.storage.assigned.isEmpty || overlay.storage.hasExtraFields else {
      return self
    }
    let mergedStorage = storage.copy()
    mergedStorage.merge(from: overlay.storage)
    return StylePatch(storage: mergedStorage)
  }
}

extension StylePatch {
  public var assigned: StylePatchFields {
    get { storage.assigned }
    set { ensureUnique().assigned = newValue }
  }

  public var layout: CompactStyle {
    _read { yield storage.layout }
    _modify { yield &ensureUnique().layout }
  }

  public var visual: NodeVisual {
    _read { yield storage.visual }
    _modify { yield &ensureUnique().visual }
  }

  public var gridColumns: [GridTrack] {
    get { storage.gridColumns }
    _modify { yield &ensureUnique().gridColumns }
  }

  public var gridRows: [GridTrack] {
    get { storage.gridRows }
    _modify { yield &ensureUnique().gridRows }
  }

  public var motion: MotionCurve? {
    get { storage.motion }
    set { ensureUnique().motion = newValue }
  }

  public var transition: Transition? {
    get { storage.transition }
    set { ensureUnique().transition = newValue }
  }

  public var scrollEnabled: Bool {
    get { storage.scrollEnabled }
    set { ensureUnique().scrollEnabled = newValue }
  }

  public var scrollAxisLock: ScrollAxisLock {
    get { storage.scrollAxisLock }
    set { ensureUnique().scrollAxisLock = newValue }
  }

  public var id: String? {
    get { storage.id }
    set { ensureUnique().id = newValue }
  }

  public var role: SemanticRole? {
    get { storage.role }
    set { ensureUnique().role = newValue }
  }

  public var label: String? {
    get { storage.label }
    set { ensureUnique().label = newValue }
  }

  public var value: String? {
    get { storage.value }
    set { ensureUnique().value = newValue }
  }

  public var accessibilityDescription: String? {
    get { storage.accessibilityDescription }
    set { ensureUnique().accessibilityDescription = newValue }
  }

  public var checked: Bool? {
    get { storage.checked }
    set { ensureUnique().checked = newValue }
  }

  public var disabled: Bool {
    get { storage.disabled }
    set { ensureUnique().disabled = newValue }
  }

  public var focusable: Bool? {
    get { storage.focusable }
    set { ensureUnique().focusable = newValue }
  }

  public var modal: Bool {
    get { storage.modal }
    set { ensureUnique().modal = newValue }
  }

  public var hidden: Bool {
    get { storage.hidden }
    set { ensureUnique().hidden = newValue }
  }

  public var liveRegion: LiveRegionPoliteness {
    get { storage.liveRegion }
    set { ensureUnique().liveRegion = newValue }
  }

  public var setIndex: Int? {
    get { storage.setIndex }
    set { ensureUnique().setIndex = newValue }
  }

  public var setSize: Int? {
    get { storage.setSize }
    set { ensureUnique().setSize = newValue }
  }

  public var textSelection: Range<Int>? {
    get { storage.textSelection }
    set { ensureUnique().textSelection = newValue }
  }

  public var textColor: Color? {
    get { storage.textColor }
    set { ensureUnique().textColor = newValue }
  }

  public var fontSize: Float? {
    get { storage.fontSize }
    set { ensureUnique().fontSize = newValue }
  }

  public var fontWeight: FontWeight? {
    get { storage.fontWeight }
    set { ensureUnique().fontWeight = newValue }
  }

  public var onPress: (@AppActor () -> Void)? {
    get { storage.onPress }
    set { ensureUnique().onPress = newValue }
  }

  public var onHover: (@AppActor (Bool) -> Void)? {
    get { storage.onHover }
    set { ensureUnique().onHover = newValue }
  }

  public var onTextChange: (@AppActor (String) -> Void)? {
    get { storage.onTextChange }
    set { ensureUnique().onTextChange = newValue }
  }

  public var onPointer: (@AppActor (PointerEvent, LayoutRect) -> Void)? {
    get { storage.onPointer }
    set { ensureUnique().onPointer = newValue }
  }

  public var onKeyDown: (@AppActor (KeyEvent) -> Bool)? {
    get { storage.onKeyDown }
    set { ensureUnique().onKeyDown = newValue }
  }

  public var onIncrement: (@AppActor () -> Void)? {
    get { storage.onIncrement }
    set { ensureUnique().onIncrement = newValue }
  }

  public var onDecrement: (@AppActor () -> Void)? {
    get { storage.onDecrement }
    set { ensureUnique().onDecrement = newValue }
  }

  public var layoutPriority: Float? {
    get { storage.layoutPriority }
    set { ensureUnique().layoutPriority = newValue }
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
