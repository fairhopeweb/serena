public import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
public import SerenaMotion
internal import SerenaRuntime
public import SerenaText

/// Semantic accessibility traits attached via `.accessibilityAddTraits(_:)`.
@frozen
public struct AccessibilityTraits: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable {
  public let rawValue: UInt32

  @inlinable
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let isButton = Self(rawValue: 1 << 0)
  public static let isHeader = Self(rawValue: 1 << 1)
  public static let isImage = Self(rawValue: 1 << 2)
  public static let isLink = Self(rawValue: 1 << 3)
  public static let isSelected = Self(rawValue: 1 << 4)
  public static let isStaticText = Self(rawValue: 1 << 5)
  public static let isSearchField = Self(rawValue: 1 << 6)
  public static let isModal = Self(rawValue: 1 << 7)
  public static let isToggle = Self(rawValue: 1 << 8)
  public static let updatesFrequently = Self(rawValue: 1 << 9)

  internal var semanticRole: SemanticRole? {
    if contains(.isButton) { return .button }
    if contains(.isHeader) { return .heading }
    if contains(.isImage) { return .image }
    if contains(.isLink) { return .link }
    if contains(.isToggle) { return .switchControl }
    if contains(.isSearchField) { return .textField }
    if contains(.isStaticText) { return .text }
    return nil
  }
}

extension View {
  // MARK: - Inherited Typography & Foreground Styling

  private func updatingInheritedTextStyle(
    conflicts: StylePatchFields,
    _ mutate: (inout StylePatch) -> Void
  ) -> StyledView {
    if let existing = self as? StyledView,
      !existing.stylePatch.assigned.isDisjoint(with: conflicts)
    {
      return existing
    }
    return updatingStyle(mutate)
  }

  /// Sets the foreground `ShapeStyle` inherited by descendant `Text` and template `Image` views,
  /// clearing any inherited multi-style secondary/tertiary overrides in inner scope.
  public func foregroundStyle<S: ShapeStyle>(_ style: S) -> StyledView {
    let wrapped = AnyShapeStyle(style)
    return updatingInheritedTextStyle(conflicts: .foregroundStyle) { patch in
      patch.foregroundStyle = wrapped
      patch.secondaryForegroundStyle = nil
      patch.tertiaryForegroundStyle = nil
      patch.assigned.formUnion([
        .foregroundStyle, .secondaryForegroundStyle, .tertiaryForegroundStyle,
      ])
    }
  }

  /// Sets the base `TextStyle` inherited by descendant `Text` views.
  public func font(_ style: TextStyle) -> StyledView {
    updatingInheritedTextStyle(conflicts: [.textFont, .semanticFont]) { patch in
      patch.textFont = style
      patch.semanticFont = nil
      patch.assigned.insert(.textFont)
    }
  }

  /// Sets the declarative SwiftUI-aligned `Font` inherited by descendant `Text` views.
  public func font(_ font: Font?) -> StyledView {
    updatingInheritedTextStyle(conflicts: [.semanticFont, .textFont]) { patch in
      patch.semanticFont = font
      patch.textFont = nil
      patch.assigned.insert(.semanticFont)
    }
  }

  private func hasExplicitInnerFaceOnStyledView() -> StyledView? {
    guard let existing = self as? StyledView else { return nil }
    let assigned = existing.stylePatch.assigned
    if assigned.contains(.textFont) { return existing }
    if assigned.contains(.semanticFont),
      let font = existing.stylePatch.semanticFont,
      font.hasExplicitCustomFamily || font.hasExplicitDesign
    {
      return existing
    }
    return nil
  }

  /// Sets the typeface design (`.serif`, `.rounded`, `.monospaced`, `.default`) inherited by
  /// descendant `Text` views.
  public func fontDesign(_ design: Font.Design?) -> StyledView {
    if let existing = hasExplicitInnerFaceOnStyledView() { return existing }
    return updatingInheritedTextStyle(conflicts: [.fontDesign, .fontFamily]) { patch in
      patch.fontDesign = design
      patch.fontFamily = nil
      patch.assigned.insert(.fontDesign)
    }
  }

  /// Sets the OpenType `wdth` width (`.compressed`, `.condensed`, `.standard`, `.expanded`)
  /// inherited by descendant `Text` views.
  public func fontWidth(_ width: Font.Width?) -> StyledView {
    updatingInheritedTextStyle(conflicts: .fontWidth) { patch in
      patch.fontWidth = width
      patch.assigned.insert(.fontWidth)
    }
  }

  /// Sets the explicit font family name inherited by descendant `Text` views.
  public func fontFamily(_ family: String) -> StyledView {
    if let existing = hasExplicitInnerFaceOnStyledView() { return existing }
    return updatingInheritedTextStyle(conflicts: [.fontFamily, .fontDesign]) { patch in
      patch.fontFamily = family
      patch.fontDesign = nil
      patch.assigned.insert(.fontFamily)
    }
  }

  /// Overrides font point size for direct text content.
  public func fontSize(_ size: Float) -> StyledView {
    updatingStyle { patch in
      patch.fontSize = size
      patch.assigned.insert(.fontSize)
    }
  }

  /// Sets the font weight inherited by descendant `Text` views.
  public func fontWeight(_ weight: FontWeight) -> StyledView {
    updatingInheritedTextStyle(conflicts: [.fontWeight, .isBold]) { patch in
      patch.fontWeight = weight
      patch.assigned.insert(.fontWeight)
    }
  }

  /// Toggles bold weight for descendant `Text` views.
  public func bold(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(conflicts: [.isBold, .fontWeight]) { patch in
      patch.isBold = isActive
      patch.assigned.insert(.isBold)
    }
  }

  /// Toggles italic slant for descendant `Text` views.
  public func italic(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(conflicts: .isItalic) { patch in
      patch.isItalic = isActive
      patch.assigned.insert(.isItalic)
    }
  }

  /// Toggles underline decoration for descendant `Text` views.
  public func underline(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(conflicts: .isUnderlined) { patch in
      patch.isUnderlined = isActive
      patch.assigned.insert(.isUnderlined)
    }
  }

  /// Toggles strikethrough decoration for descendant `Text` views.
  public func strikethrough(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(conflicts: .isStrikethrough) { patch in
      patch.isStrikethrough = isActive
      patch.assigned.insert(.isStrikethrough)
    }
  }

  /// Sets paragraph alignment inherited by descendant `Text` views.
  public func multilineTextAlignment(_ alignment: TextAlignment) -> StyledView {
    updatingInheritedTextStyle(conflicts: .multilineTextAlignment) { patch in
      patch.multilineTextAlignment = alignment
      patch.assigned.insert(.multilineTextAlignment)
    }
  }

  /// Sets the maximum line count inherited by descendant `Text` views (`nil` removes any limit).
  public func lineLimit(_ number: Int?) -> StyledView {
    let safe = number.map { max($0, 1) }
    return updatingInheritedTextStyle(conflicts: .lineLimit) { patch in
      patch.lineLimit = safe
      patch.assigned.insert(.lineLimit)
    }
  }

  /// Sets the truncation mode (`.head`, `.middle`, `.tail`) inherited by descendant `Text` views.
  public func truncationMode(_ mode: TruncationMode) -> StyledView {
    updatingInheritedTextStyle(conflicts: .truncationMode) { patch in
      patch.truncationMode = mode
      patch.assigned.insert(.truncationMode)
    }
  }

  /// Sets the minimum font scale factor (`0.05...1.0`) inherited by descendant `Text` views.
  public func minimumScaleFactor(_ factor: Float) -> StyledView {
    let safe = TextStyle.sanitizeMinimumScaleFactor(factor)
    return updatingInheritedTextStyle(conflicts: .minimumScaleFactor) { patch in
      patch.minimumScaleFactor = safe
      patch.assigned.insert(.minimumScaleFactor)
    }
  }

  /// Sets the vertical baseline offset in logical points inherited by descendant `Text` views.
  public func baselineOffset(_ offset: Float) -> StyledView {
    let safe = offset.isFinite ? offset : 0.0
    return updatingInheritedTextStyle(conflicts: .baselineOffset) { patch in
      patch.baselineOffset = safe
      patch.assigned.insert(.baselineOffset)
    }
  }

  // MARK: - Identity & Accessibility
}

extension View {

  /// Assigns a stable structural identity key from any `Hashable` identifier.
  public func id<ID: Hashable>(_ id: ID) -> StyledView {
    let key: String
    if let stringID = id as? String {
      key = stringID
    } else {
      key = "\(String(reflecting: type(of: id))):\(String(describing: id))"
    }
    return updatingStyle { patch in
      patch.id = key
      patch.assigned.insert(.id)
    }
  }

  /// Sets the spoken accessibility label for this view.
  public func accessibilityLabel(_ label: String) -> StyledView {
    updatingStyle { patch in
      patch.label = label
      patch.assigned.insert(.label)
    }
  }

  /// Sets the current accessibility value description for this view.
  public func accessibilityValue(_ value: String) -> StyledView {
    updatingStyle { patch in
      patch.value = value
      patch.assigned.insert(.value)
    }
  }

  /// Sets the accessibility hint describing the result of interacting with this view.
  public func accessibilityHint(_ hint: String) -> StyledView {
    updatingStyle { patch in
      patch.accessibilityDescription = hint
      patch.assigned.insert(.description)
    }
  }

  /// Adds semantic `AccessibilityTraits` to this view.
  public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> StyledView {
    updatingStyle { patch in
      patch.accessibilityTraits.formUnion(traits)
      patch.assigned.insert(.accessibilityTraits)
    }
  }

  /// Hides or exposes this view in the accessibility tree without affecting visual painting.
  public func accessibilityHidden(_ hidden: Bool) -> StyledView {
    updatingStyle { patch in
      patch.accessibilityHidden = hidden
      patch.assigned.insert(.accessibilityHidden)
    }
  }

  /// Assigns a stable identifier for accessibility and automated UI queries.
  public func accessibilityIdentifier(_ identifier: String) -> StyledView {
    updatingStyle { patch in
      patch.accessibilityIdentifier = identifier
      patch.assigned.insert(.accessibilityIdentifier)
    }
  }

  package func role(_ role: SemanticRole) -> StyledView {
    updatingStyle { patch in
      patch.role = role
      patch.assigned.insert(.role)
    }
  }

  public func checked(_ isChecked: Bool) -> StyledView {
    updatingStyle { patch in
      patch.checked = isChecked
      patch.assigned.insert(.checked)
    }
  }

  public func disabled(_ isDisabled: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.disabled = isDisabled
      patch.assigned.insert(.disabled)
    }
  }

  public func focusable(_ isFocusable: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.focusable = isFocusable
      patch.assigned.insert(.focusable)
    }
  }

  public func modal(_ isModal: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.modal = isModal
      patch.assigned.insert(.modal)
    }
  }

  public func liveRegion(_ politeness: LiveRegionPoliteness) -> StyledView {
    updatingStyle { patch in
      patch.liveRegion = politeness
      patch.assigned.insert(.liveRegion)
    }
  }

  public func scrollEnabled(
    _ enabled: Bool = true,
    axisLock: ScrollAxisLock = .none
  ) -> StyledView {
    updatingStyle { patch in
      patch.scrollEnabled = enabled
      patch.scrollAxisLock = axisLock
      patch.assigned.insert(.scroll)
    }
  }

  // MARK: - Gestures & Interaction

  /// Registers a primary tap gesture requiring `count` consecutive taps within 400 ms.
  public func onTapGesture(
    count: Int = 1,
    perform action: @escaping @AppActor () -> Void
  ) -> StyledView {
    let requiredTaps = max(count, 1)
    if requiredTaps == 1 {
      return onPress(action)
    }
    return updatingStyle { patch in
      patch.multiTap = MultiTapHandler(count: requiredTaps, action: action)
      patch.assigned.insert(.multiTap)
    }
  }

  public func onPress(_ action: @escaping @AppActor () -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onPress = action
      patch.assigned.insert(.onPress)
    }
  }

  public func onHover(_ action: @escaping @AppActor (Bool) -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onHover = action
      patch.assigned.insert(.onHover)
    }
  }

  public func onTextChange(_ action: @escaping @AppActor (String) -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onTextChange = action
      patch.assigned.insert(.onTextChange)
    }
  }

  /// Captures pointer drag sequences from `.down` until `.up`/`.cancelled` with the node's rect.
  public func onPointerEvent(
    _ handler: @escaping @AppActor (PointerEvent, LayoutRect) -> Void
  ) -> StyledView {
    updatingStyle { patch in
      patch.onPointer = handler
      patch.assigned.insert(.onPointer)
    }
  }

  /// Registers a key-down handler invoked when this view or a focused descendant receives a key
  /// event; return `true` to consume the event.
  public func onKeyDown(_ handler: @escaping @AppActor (KeyEvent) -> Bool) -> StyledView {
    updatingStyle { patch in
      patch.onKeyDown = handler
      patch.assigned.insert(.onKeyDown)
    }
  }

  /// Registers semantic `.increment` and/or `.decrement` adjustment callbacks for controls such as
  /// `Slider` and `Stepper`.
  public func onSemanticAdjust(
    onIncrement: (@AppActor () -> Void)? = nil,
    onDecrement: (@AppActor () -> Void)? = nil
  ) -> StyledView {
    updatingStyle { patch in
      if let onIncrement {
        patch.onIncrement = onIncrement
        patch.assigned.insert(.onIncrement)
      }
      if let onDecrement {
        patch.onDecrement = onDecrement
        patch.assigned.insert(.onDecrement)
      }
    }
  }

  // MARK: - Motion & Live 120 Hz Bindings

  public func motion(_ curve: MotionCurve) -> StyledView {
    updatingStyle { patch in
      patch.motion = curve
      patch.assigned.insert(.motion)
    }
  }

  public func motion(_ spring: Spring) -> StyledView {
    motion(.spring(spring))
  }

  public func transition(_ transition: Transition) -> StyledView {
    updatingStyle { patch in
      patch.transition = transition
      patch.assigned.insert(.transition)
    }
  }

  public func liveOffset(_ live: Live<SIMD2<Float>>) -> StyledView {
    updatingStyle(barrierConflictsWith: .offsetGroup) { patch in
      patch.visual.liveOffset = live
      patch.assigned.insert(.liveOffset)
    }
  }

  public func liveColor(_ live: Live<Color>) -> StyledView {
    updatingStyle { patch in
      patch.visual.liveBackground = live
      patch.assigned.insert(.liveBackground)
    }
  }

  public func liveOpacity(_ live: Live<Float>) -> StyledView {
    updatingStyle { patch in
      patch.visual.liveOpacity = live
      patch.assigned.insert(.liveOpacity)
    }
  }

  public func liveScale(_ live: Live<SIMD2<Float>>) -> StyledView {
    updatingStyle(barrierConflictsWith: .transformGroup) { patch in
      patch.visual.liveScale = live
      patch.assigned.insert(.liveScale)
    }
  }

  public func liveRotation(_ live: Live<Float>) -> StyledView {
    updatingStyle(barrierConflictsWith: .transformGroup) { patch in
      patch.visual.liveRotation = live
      patch.assigned.insert(.liveRotation)
    }
  }

  public func liveCornerRadii(_ live: Live<SIMD4<Float>>) -> StyledView {
    updatingStyle(barrierConflictsWith: .shapeClipGroup) { patch in
      patch.visual.liveCornerRadii = live
      patch.assigned.insert(.liveCornerRadii)
    }
  }

  public func liveBlur(_ live: Live<Float>) -> StyledView {
    updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.liveBlur = live
      patch.assigned.insert(.liveBlur)
    }
  }
}
