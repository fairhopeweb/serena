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
  package static let collapsed = Self(low: 1 << 49)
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
  package static let offset = Self(low: 0, high: 1 << 5)
  package static let allowsHitTesting = Self(low: 0, high: 1 << 6)
  package static let isVisuallyHidden = Self(low: 0, high: 1 << 7)
  package static let contentShapeRect = Self(low: 0, high: 1 << 8)
  package static let backgroundStyle = Self(low: 0, high: 1 << 9)
  package static let defaultPadding = Self(low: 0, high: 1 << 10)
  package static let expandWidth = Self(low: 0, high: 1 << 11)
  package static let expandHeight = Self(low: 0, high: 1 << 12)
  package static let frameAlignment = Self(low: 0, high: 1 << 13)
  package static let foregroundStyle = Self(low: 0, high: 1 << 14)
  package static let textFont = Self(low: 0, high: 1 << 15)
  package static let isBold = Self(low: 0, high: 1 << 16)
  package static let isItalic = Self(low: 0, high: 1 << 17)
  package static let isUnderlined = Self(low: 0, high: 1 << 18)
  package static let isStrikethrough = Self(low: 0, high: 1 << 19)
  package static let multilineTextAlignment = Self(low: 0, high: 1 << 20)
  package static let lineLimit = Self(low: 0, high: 1 << 21)
  package static let accessibilityHidden = Self(low: 0, high: 1 << 22)
  package static let accessibilityTraits = Self(low: 0, high: 1 << 23)
  package static let accessibilityIdentifier = Self(low: 0, high: 1 << 24)
  package static let multiTap = Self(low: 0, high: 1 << 25)
  package static let scaleEffect = Self(low: 0, high: 1 << 26)
  package static let rotationEffect = Self(low: 0, high: 1 << 27)
  package static let clipShapePrimitives = Self(low: 0, high: 1 << 28)
  package static let gestures = Self(low: 0, high: 1 << 29)
  package static let keyboardShortcut = Self(low: 0, high: 1 << 30)
  package static let draggable = Self(low: 0, high: 1 << 31)
  package static let dropDestination = Self(low: 0, high: 1 << 32)
  package static let semanticFont = Self(low: 0, high: 1 << 33)
  package static let fontDesign = Self(low: 0, high: 1 << 34)
  package static let fontWidth = Self(low: 0, high: 1 << 35)
  package static let fontFamily = Self(low: 0, high: 1 << 36)
  package static let secondaryForegroundStyle = Self(low: 0, high: 1 << 37)
  package static let tertiaryForegroundStyle = Self(low: 0, high: 1 << 38)
  package static let truncationMode = Self(low: 0, high: 1 << 39)
  package static let minimumScaleFactor = Self(low: 0, high: 1 << 40)
  package static let baselineOffset = Self(low: 0, high: 1 << 41)
  package static let isWindowDragRegion = Self(low: 0, high: 1 << 42)
  package static let cursorStyle = Self(low: 0, high: 1 << 43)
  package static let focusEffectDisabled = Self(low: 0, high: 1 << 44)
  package static let loopSpecs = Self(low: 0, high: 1 << 45)
  package static let textContentTransition = Self(low: 0, high: 1 << 46)
  package static let liveScale = Self(low: 0, high: 1 << 47)
  package static let liveRotation = Self(low: 0, high: 1 << 48)
  package static let liveCornerRadii = Self(low: 0, high: 1 << 49)
  package static let liveBlur = Self(low: 0, high: 1 << 50)
  package static let effectSpec = Self(low: 0, high: 1 << 51)

  package static let blendMode = Self(low: 0, high: 1 << 52)
  package static let brightness = Self(low: 0, high: 1 << 53)

  // MARK: - Barrier Conflict Groups

  internal static let paddingGroup: Self = [.padding, .defaultPadding]
  internal static let frameGroup: Self = [
    .width, .height, .minWidth, .minHeight, .maxWidth, .maxHeight,
    .expandWidth, .expandHeight, .frameAlignment,
  ]
  internal static let paintGroup: Self = [
    .background, .backgroundStyle, .gradient, .liveBackground,
  ]
  internal static let borderGroup: Self = [.border, .borderLayout]
  internal static let shapeClipGroup: Self = [
    .cornerRadii, .liveCornerRadii, .clipToBounds, .clipFade, .clipShapePrimitives,
  ]
  internal static let opacityGroup: Self = [.opacity, .liveOpacity]
  internal static let effectGroup: Self = [
    .blendMode, .brightness, .shadow, .backdropBlur, .layerBlur, .liveBlur, .opacity, .liveOpacity,
    .effectSpec,
  ]
  internal static let offsetGroup: Self = [.offset, .liveOffset]
  internal static let transformGroup: Self = [
    .scaleEffect, .rotationEffect, .liveScale, .liveRotation,
  ]
  internal static let visualBoxGroup: Self =
    paintGroup
    .union(borderGroup)
    .union(shapeClipGroup)
    .union(effectGroup)
    .union(transformGroup)
  internal static let textEnvironmentGroup: Self = [
    .foregroundStyle, .secondaryForegroundStyle, .tertiaryForegroundStyle,
    .textFont, .semanticFont, .fontDesign, .fontWidth, .fontFamily,
    .fontWeight, .isBold, .isItalic, .isUnderlined, .isStrikethrough,
    .multilineTextAlignment, .lineLimit, .truncationMode,
    .minimumScaleFactor, .baselineOffset,
  ]
}
