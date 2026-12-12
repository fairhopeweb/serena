internal import SerenaRuntime

// MARK: - Built-In Button Styles

@frozen
public struct AutomaticButtonStyle: ButtonStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct PlainButtonStyle: ButtonStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct BorderedButtonStyle: ButtonStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct BorderedProminentButtonStyle: ButtonStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct BorderlessButtonStyle: ButtonStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
  }
}

extension ButtonStyle where Self == AutomaticButtonStyle {
  public static var automatic: AutomaticButtonStyle { AutomaticButtonStyle() }
}

extension ButtonStyle where Self == PlainButtonStyle {
  public static var plain: PlainButtonStyle { PlainButtonStyle() }
}

extension ButtonStyle where Self == BorderedButtonStyle {
  public static var bordered: BorderedButtonStyle { BorderedButtonStyle() }
}

extension ButtonStyle where Self == BorderedProminentButtonStyle {
  public static var borderedProminent: BorderedProminentButtonStyle {
    BorderedProminentButtonStyle()
  }
}

extension ButtonStyle where Self == BorderlessButtonStyle {
  public static var borderless: BorderlessButtonStyle { BorderlessButtonStyle() }
}

// MARK: - Built-In Toggle Styles

@frozen
public struct AutomaticToggleStyle: ToggleStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct SwitchToggleStyle: ToggleStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct CheckboxToggleStyle: ToggleStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct ButtonToggleStyle: ToggleStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    configuration.label
  }
}

extension ToggleStyle where Self == AutomaticToggleStyle {
  public static var automatic: AutomaticToggleStyle { AutomaticToggleStyle() }
}

extension ToggleStyle where Self == SwitchToggleStyle {
  public static var `switch`: SwitchToggleStyle { SwitchToggleStyle() }
}

extension ToggleStyle where Self == CheckboxToggleStyle {
  public static var checkbox: CheckboxToggleStyle { CheckboxToggleStyle() }
}

extension ToggleStyle where Self == ButtonToggleStyle {
  public static var button: ButtonToggleStyle { ButtonToggleStyle() }
}

// MARK: - Built-In TextField Styles

@frozen
public struct AutomaticTextFieldStyle: TextFieldStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    configuration.field
  }
}

@frozen
public struct PlainTextFieldStyle: TextFieldStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    configuration.field
  }
}

@frozen
public struct RoundedBorderTextFieldStyle: TextFieldStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    configuration.field
  }
}

extension TextFieldStyle where Self == AutomaticTextFieldStyle {
  public static var automatic: AutomaticTextFieldStyle { AutomaticTextFieldStyle() }
}

extension TextFieldStyle where Self == PlainTextFieldStyle {
  public static var plain: PlainTextFieldStyle { PlainTextFieldStyle() }
}

extension TextFieldStyle where Self == RoundedBorderTextFieldStyle {
  public static var roundedBorder: RoundedBorderTextFieldStyle { RoundedBorderTextFieldStyle() }
}

// MARK: - Built-In Picker Styles

@frozen
public struct AutomaticPickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct SegmentedPickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct MenuPickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct InlinePickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct RadioGroupPickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

@frozen
public struct TabsPickerStyle: PickerStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: PickerStyleConfiguration) -> some View {
    configuration.label
  }
}

extension PickerStyle where Self == AutomaticPickerStyle {
  public static var automatic: AutomaticPickerStyle { AutomaticPickerStyle() }
}

extension PickerStyle where Self == SegmentedPickerStyle {
  public static var segmented: SegmentedPickerStyle { SegmentedPickerStyle() }
}

extension PickerStyle where Self == MenuPickerStyle {
  public static var menu: MenuPickerStyle { MenuPickerStyle() }
}

extension PickerStyle where Self == InlinePickerStyle {
  public static var inline: InlinePickerStyle { InlinePickerStyle() }
}

extension PickerStyle where Self == RadioGroupPickerStyle {
  public static var radioGroup: RadioGroupPickerStyle { RadioGroupPickerStyle() }
}

extension PickerStyle where Self == TabsPickerStyle {
  public static var tabs: TabsPickerStyle { TabsPickerStyle() }
}

// MARK: - Built-In Label Styles

@frozen
public struct AutomaticLabelStyle: LabelStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(alignment: .center, spacing: 6) {
      configuration.icon
      configuration.title
    }
  }
}

@frozen
public struct IconOnlyLabelStyle: LabelStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: LabelStyleConfiguration) -> some View {
    configuration.icon
  }
}

@frozen
public struct TitleOnlyLabelStyle: LabelStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: LabelStyleConfiguration) -> some View {
    configuration.title
  }
}

@frozen
public struct TitleAndIconLabelStyle: LabelStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(alignment: .center, spacing: 6) {
      configuration.icon
      configuration.title
    }
  }
}

extension LabelStyle where Self == AutomaticLabelStyle {
  public static var automatic: AutomaticLabelStyle { AutomaticLabelStyle() }
}

extension LabelStyle where Self == IconOnlyLabelStyle {
  public static var iconOnly: IconOnlyLabelStyle { IconOnlyLabelStyle() }
}

extension LabelStyle where Self == TitleOnlyLabelStyle {
  public static var titleOnly: TitleOnlyLabelStyle { TitleOnlyLabelStyle() }
}

extension LabelStyle where Self == TitleAndIconLabelStyle {
  public static var titleAndIcon: TitleAndIconLabelStyle { TitleAndIconLabelStyle() }
}

// MARK: - Built-In ProgressView Styles

@frozen
public struct AutomaticProgressViewStyle: ProgressViewStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    EmptyView()
  }
}

@frozen
public struct LinearProgressViewStyle: ProgressViewStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    EmptyView()
  }
}

@frozen
public struct CircularProgressViewStyle: ProgressViewStyle, Sendable, Equatable, Hashable {
  public init() {}

  @AppActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    EmptyView()
  }
}

extension ProgressViewStyle where Self == AutomaticProgressViewStyle {
  public static var automatic: AutomaticProgressViewStyle { AutomaticProgressViewStyle() }
}

extension ProgressViewStyle where Self == LinearProgressViewStyle {
  public static var linear: LinearProgressViewStyle { LinearProgressViewStyle() }
}

extension ProgressViewStyle where Self == CircularProgressViewStyle {
  public static var circular: CircularProgressViewStyle { CircularProgressViewStyle() }
}
