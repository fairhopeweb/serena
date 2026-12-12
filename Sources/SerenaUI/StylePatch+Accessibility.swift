public import SerenaA11y
public import SerenaCore
public import SerenaHostSPI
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
    _ fields: StylePatchFields,
    conflicts: StylePatchFields? = nil,
    _ mutate: (inout EnvironmentValues) -> Void
  ) -> StyledView {
    if let existing = self as? StyledView,
      !existing.stylePatch.assigned.isDisjoint(with: conflicts ?? fields)
    {
      return existing
    }
    return updatingStyle { patch in
      mutate(&patch.textEnvironment)
      patch.assigned.formUnion(fields)
    }
  }

  internal func updatingInheritedForegroundStyle(
    _ primary: AnyShapeStyle,
    _ secondary: AnyShapeStyle? = nil,
    _ tertiary: AnyShapeStyle? = nil
  ) -> StyledView {
    updatingInheritedTextStyle(
      [.foregroundStyle, .secondaryForegroundStyle, .tertiaryForegroundStyle],
      conflicts: .foregroundStyle
    ) { values in
      values.foregroundStyle = primary
      values.secondaryForegroundStyle = secondary
      values.tertiaryForegroundStyle = tertiary
    }
  }

  /// Sets the foreground `ShapeStyle` inherited by descendant `Text` and template `Image` views,
  /// clearing any inherited multi-style secondary/tertiary overrides in inner scope.
  public func foregroundStyle<S: ShapeStyle>(_ style: S) -> StyledView {
    updatingInheritedForegroundStyle(AnyShapeStyle(style))
  }

  /// Sets the base `TextStyle` inherited by descendant `Text` views.
  public func font(_ style: TextStyle) -> StyledView {
    updatingInheritedTextStyle(.textFont, conflicts: [.textFont, .semanticFont]) {
      $0.font = style
      $0.semanticFont = nil
    }
  }

  /// Sets the declarative SwiftUI-aligned `Font` inherited by descendant `Text` views.
  public func font(_ font: Font?) -> StyledView {
    updatingInheritedTextStyle(.semanticFont, conflicts: [.semanticFont, .textFont]) {
      $0.semanticFont = font
      $0.font = nil
    }
  }

  private func hasExplicitInnerFaceOnStyledView() -> StyledView? {
    guard let existing = self as? StyledView else { return nil }
    let assigned = existing.stylePatch.assigned
    if assigned.contains(.textFont) { return existing }
    if assigned.contains(.semanticFont),
      let font = existing.stylePatch.textEnvironment.rawSemanticFont,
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
    return updatingInheritedTextStyle(.fontDesign, conflicts: [.fontDesign, .fontFamily]) {
      $0.fontDesign = design
      $0.fontFamily = nil
    }
  }

  /// Sets the OpenType `wdth` width (`.compressed`, `.condensed`, `.standard`, `.expanded`)
  /// inherited by descendant `Text` views.
  public func fontWidth(_ width: Font.Width?) -> StyledView {
    updatingInheritedTextStyle(.fontWidth) { $0.fontWidth = width }
  }

  /// Sets the explicit font family name inherited by descendant `Text` views.
  public func fontFamily(_ family: String) -> StyledView {
    if let existing = hasExplicitInnerFaceOnStyledView() { return existing }
    return updatingInheritedTextStyle(.fontFamily, conflicts: [.fontFamily, .fontDesign]) {
      $0.fontFamily = family
      $0.fontDesign = nil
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
    updatingInheritedTextStyle(.fontWeight, conflicts: [.fontWeight, .isBold]) {
      $0.fontWeight = weight
    }
  }

  /// Toggles bold weight for descendant `Text` views.
  public func bold(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(.isBold, conflicts: [.isBold, .fontWeight]) { $0.isBold = isActive }
  }

  /// Toggles italic slant for descendant `Text` views.
  public func italic(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(.isItalic) { $0.isItalic = isActive }
  }

  /// Toggles underline decoration for descendant `Text` views.
  public func underline(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(.isUnderlined) { $0.isUnderlined = isActive }
  }

  /// Toggles strikethrough decoration for descendant `Text` views.
  public func strikethrough(_ isActive: Bool = true) -> StyledView {
    updatingInheritedTextStyle(.isStrikethrough) { $0.isStrikethrough = isActive }
  }

  /// Sets paragraph alignment inherited by descendant `Text` views.
  public func multilineTextAlignment(_ alignment: TextAlignment) -> StyledView {
    updatingInheritedTextStyle(.multilineTextAlignment) { $0.multilineTextAlignment = alignment }
  }

  /// Sets the maximum line count inherited by descendant `Text` views (`nil` removes any limit).
  public func lineLimit(_ number: Int?) -> StyledView {
    let safe = number.map { max($0, 1) }
    return updatingInheritedTextStyle(.lineLimit) { $0.lineLimit = safe }
  }

  /// Sets the truncation mode (`.head`, `.middle`, `.tail`) inherited by descendant `Text` views.
  public func truncationMode(_ mode: TruncationMode) -> StyledView {
    updatingInheritedTextStyle(.truncationMode) { $0.truncationMode = mode }
  }

  /// Sets the minimum font scale factor (`0.05...1.0`) inherited by descendant `Text` views.
  public func minimumScaleFactor(_ factor: Float) -> StyledView {
    let safe = TextStyle.sanitizeMinimumScaleFactor(factor)
    return updatingInheritedTextStyle(.minimumScaleFactor) { $0.minimumScaleFactor = safe }
  }

  /// Sets the vertical baseline offset in logical points inherited by descendant `Text` views.
  public func baselineOffset(_ offset: Float) -> StyledView {
    let safe = offset.isFinite ? offset : 0.0
    return updatingInheritedTextStyle(.baselineOffset) { $0.baselineOffset = safe }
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

  /// Sets the role exposed to assistive technologies for this view.
  public func accessibilityRole(_ role: SemanticRole) -> StyledView {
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
