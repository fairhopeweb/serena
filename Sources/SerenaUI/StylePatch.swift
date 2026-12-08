package import SerenaA11y
public import SerenaCore
package import SerenaHost
package import SerenaLayout
package import SerenaMotion
package import SerenaRuntime
package import SerenaText

/// Compact 128-bit bitmask recording which fields of a `StylePatch` were explicitly set.
@frozen
package struct StylePatchFields: SetAlgebra, BitwiseCopyable, Sendable, Equatable, Hashable {
  package var low: UInt64
  package var high: UInt64

  package init() {
    self.low = 0
    self.high = 0
  }

  package init(low: UInt64, high: UInt64 = 0) {
    self.low = low
    self.high = high
  }

  package var isEmpty: Bool { low == 0 && high == 0 }

  package func contains(_ member: Self) -> Bool {
    (low & member.low) == member.low && (high & member.high) == member.high
  }

  package func union(_ other: Self) -> Self {
    Self(low: low | other.low, high: high | other.high)
  }

  package func intersection(_ other: Self) -> Self {
    Self(low: low & other.low, high: high & other.high)
  }

  package func symmetricDifference(_ other: Self) -> Self {
    Self(low: low ^ other.low, high: high ^ other.high)
  }

  @discardableResult
  package mutating func insert(_ newMember: Self) -> (inserted: Bool, memberAfterInsert: Self) {
    let oldLow = low
    let oldHigh = high
    low |= newMember.low
    high |= newMember.high
    return ((oldLow != low) || (oldHigh != high), newMember)
  }

  @discardableResult
  package mutating func remove(_ member: Self) -> Self? {
    let intersected = intersection(member)
    guard !intersected.isEmpty else { return nil }
    low &= ~member.low
    high &= ~member.high
    return intersected
  }

  @discardableResult
  package mutating func update(with newMember: Self) -> Self? {
    let existing = intersection(newMember)
    low |= newMember.low
    high |= newMember.high
    return existing.isEmpty ? nil : existing
  }

  package mutating func formUnion(_ other: Self) {
    low |= other.low
    high |= other.high
  }

  package mutating func formIntersection(_ other: Self) {
    low &= other.low
    high &= other.high
  }

  package mutating func formSymmetricDifference(_ other: Self) {
    low ^= other.low
    high ^= other.high
  }

  package func subtracting(_ other: Self) -> Self {
    Self(low: low & ~other.low, high: high & ~other.high)
  }

  package mutating func subtract(_ other: Self) {
    low &= ~other.low
    high &= ~other.high
  }

  package func isDisjoint(with other: Self) -> Bool {
    (low & other.low) == 0 && (high & other.high) == 0
  }

  package func isSubset(of other: Self) -> Bool {
    (low & ~other.low) == 0 && (high & ~other.high) == 0
  }

  package func isSuperset(of other: Self) -> Bool {
    other.isSubset(of: self)
  }

  package static let display = Self(low: 1 << 0)
  package static let direction = Self(low: 1 << 1)
  package static let wrap = Self(low: 1 << 2)
  package static let alignItems = Self(low: 1 << 3)
  package static let alignSelf = Self(low: 1 << 4)
  package static let justifyContent = Self(low: 1 << 5)
  package static let position = Self(low: 1 << 6)
  package static let padding = Self(low: 1 << 7)
  package static let margin = Self(low: 1 << 8)
  package static let borderLayout = Self(low: 1 << 9)
  package static let insets = Self(low: 1 << 10)
  package static let rowGap = Self(low: 1 << 11)
  package static let columnGap = Self(low: 1 << 12)
  package static let width = Self(low: 1 << 13)
  package static let height = Self(low: 1 << 14)
  package static let minWidth = Self(low: 1 << 15)
  package static let minHeight = Self(low: 1 << 16)
  package static let maxWidth = Self(low: 1 << 17)
  package static let maxHeight = Self(low: 1 << 18)
  package static let flexGrow = Self(low: 1 << 19)
  package static let flexShrink = Self(low: 1 << 20)
  package static let aspectRatio = Self(low: 1 << 21)
  package static let gridSpan = Self(low: 1 << 22)
  package static let gridTemplate = Self(low: 1 << 23)
  package static let background = Self(low: 1 << 24)
  package static let gradient = Self(low: 1 << 25)
  package static let border = Self(low: 1 << 26)
  package static let cornerRadii = Self(low: 1 << 27)
  package static let shadow = Self(low: 1 << 28)
  package static let opacity = Self(low: 1 << 29)
  package static let backdropBlur = Self(low: 1 << 30)
  package static let layerBlur = Self(low: 1 << 31)
  package static let clipToBounds = Self(low: 1 << 32)
  package static let layerIsolation = Self(low: 1 << 33)
  package static let liveBackground = Self(low: 1 << 34)
  package static let liveOpacity = Self(low: 1 << 35)
  package static let liveOffset = Self(low: 1 << 36)
  package static let motion = Self(low: 1 << 37)
  package static let transition = Self(low: 1 << 38)
  package static let scroll = Self(low: 1 << 39)
  package static let id = Self(low: 1 << 40)
  package static let role = Self(low: 1 << 41)
  package static let label = Self(low: 1 << 42)
  package static let value = Self(low: 1 << 43)
  package static let description = Self(low: 1 << 44)
  package static let checked = Self(low: 1 << 45)
  package static let disabled = Self(low: 1 << 46)
  package static let focusable = Self(low: 1 << 47)
  package static let modal = Self(low: 1 << 48)
  package static let hidden = Self(low: 1 << 49)
  package static let liveRegion = Self(low: 1 << 50)
  package static let setIndex = Self(low: 1 << 51)
  package static let setSize = Self(low: 1 << 52)
  package static let textSelection = Self(low: 1 << 53)
  package static let textColor = Self(low: 1 << 54)
  package static let fontSize = Self(low: 1 << 55)
  package static let fontWeight = Self(low: 1 << 56)
  package static let onPress = Self(low: 1 << 57)
  package static let onHover = Self(low: 1 << 58)
  package static let onTextChange = Self(low: 1 << 59)
  package static let clipFade = Self(low: 1 << 60)
  package static let zIndex = Self(low: 1 << 61)
  package static let stickyPin = Self(low: 1 << 62)
  package static let canvasPrimitives = Self(low: 1 << 63)
  package static let layoutPriority = Self(low: 0, high: 1 << 0)
  package static let onPointer = Self(low: 0, high: 1 << 1)
  package static let onKeyDown = Self(low: 0, high: 1 << 2)
  package static let onIncrement = Self(low: 0, high: 1 << 3)
  package static let onDecrement = Self(low: 0, high: 1 << 4)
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

  package var layoutPriority: Float? {
    get { storage.layoutPriority }
    set {
      let unique = ensureUnique()
      unique.layoutPriority = newValue
      unique.assigned.insert(.layoutPriority)
    }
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
    if var existing = content as? StyledView {
      existing.stylePatch.formMerge(with: patch)
      self.stylePatch = existing.stylePatch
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
    let scopedPatch = session.wrapStylePatchCallbacks(stylePatch, with: session.environmentLayer)
    let effective = overlayPatch.map { scopedPatch.merged(with: $0) } ?? scopedPatch
    if effective.assigned.contains(.disabled) && effective.disabled {
      return lowerDisabled(in: &session, path: path, effective: effective)
    }
    return session.lowerView(wrapped, path: path, overlayPatch: effective)
  }

  @AppActor
  private func lowerDisabled(
    in session: inout LoweringSession,
    path: StructuralPath,
    effective: StylePatch
  ) -> [LoweredNode] {
    var scopedEnv = session.environment
    if scopedEnv.rawIsEnabled {
      scopedEnv.isEnabled = false
    }
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.isEnabled],
      apply: { $0.isEnabled = false },
      body: { session in
        session.lowerView(wrapped, path: path, overlayPatch: effective)
      }
    )
  }
}
