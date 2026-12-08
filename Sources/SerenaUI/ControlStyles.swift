#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - OpenURLAction, SubmitLabel, ButtonRole, & ButtonSizing

/// Environment action opening a destination `URL`, injected via `@Environment(\.openURL)`.
public struct OpenURLAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let handler: @UIActor (URL) -> Void

    init(_ handler: @escaping @UIActor (URL) -> Void) {
      self.handler = handler
    }
  }

  /// Default no-op `OpenURLAction` singleton so headless and test hosts never spawn OS handlers.
  public static let `default` = OpenURLAction { _ in }

  private let storage: Storage

  public init(handler: @escaping @UIActor (URL) -> Void) {
    self.storage = Storage(handler)
  }

  @UIActor
  public func callAsFunction(_ url: URL) {
    storage.handler(url)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

/// Semantic Return-key label for text input controls propagated via `@Environment(\.submitLabel)`.
@frozen
public enum SubmitLabel: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case done = 0
  case go = 1
  case send = 2
  case join = 3
  case route = 4
  case search = 5
  case `return` = 6
  case next = 7
  case `continue` = 8
}

/// Environment action triggered when submitting a single-line text input via Return/Enter.
public struct SubmitAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let action: @UIActor () -> Void

    init(_ action: @escaping @UIActor () -> Void) {
      self.action = action
    }
  }

  private let storage: Storage

  public init(_ action: @escaping @UIActor () -> Void) {
    self.storage = Storage(action)
  }

  @UIActor
  public func callAsFunction() {
    storage.action()
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

/// Semantic role describing a button's intent (such as destructive deletion or cancellation).
@frozen
public enum ButtonRole: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case destructive = 0
  case cancel = 1
}

/// Sizing behavior for `Button` propagated via `@Environment(\.buttonSizing)`.
@frozen
public enum ButtonSizing: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case automatic = 0
  case flexible = 1
  case fitted = 2
}

// MARK: - Style Equality Helper

internal enum StyleBoxEquality {
  static func valuesEqual<T>(_ lhs: T, _ rhs: Any) -> Bool {
    guard let lhsEq = lhs as? any Equatable else { return false }
    return openEqual(lhsEq, rhs)
  }

  private static func openEqual<T: Equatable>(_ lhs: T, _ rhs: Any) -> Bool {
    guard let rhsTyped = rhs as? T else { return false }
    return lhs == rhsTyped
  }
}

// MARK: - ButtonStyle

/// Configuration passed to `ButtonStyle.makeBody(configuration:)`.
public struct ButtonStyleConfiguration {
  public let label: AnyView
  public let role: ButtonRole?
  public let isPressed: Bool

  public init(label: AnyView, role: ButtonRole? = nil, isPressed: Bool = false) {
    self.label = label
    self.role = role
    self.isPressed = isPressed
  }
}

/// Protocol customizing the appearance and layout of `Button` views via `.buttonStyle(_:)`.
public protocol ButtonStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: ButtonStyleConfiguration) -> Body
}

internal enum BuiltInButtonStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case plain = 1
  case bordered = 2
  case borderedProminent = 3
  case borderless = 4
}

/// Type-erased `ButtonStyle` stored in `EnvironmentValues.buttonStyle` (1 pointer word).
public struct AnyButtonStyle: ButtonStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any ButtonStyle
    let builtInKind: BuiltInButtonStyleKind?
    let makeBodyClosure: @UIActor (ButtonStyleConfiguration) -> AnyView

    init<S: ButtonStyle>(_ style: S, builtInKind: BuiltInButtonStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyButtonStyle(
    AutomaticButtonStyle(),
    builtInKind: .automatic
  )
  internal static let plainSingleton = AnyButtonStyle(PlainButtonStyle(), builtInKind: .plain)
  internal static let borderedSingleton = AnyButtonStyle(
    BorderedButtonStyle(),
    builtInKind: .bordered
  )
  internal static let borderedProminentSingleton = AnyButtonStyle(
    BorderedProminentButtonStyle(),
    builtInKind: .borderedProminent
  )
  internal static let borderlessSingleton = AnyButtonStyle(
    BorderlessButtonStyle(),
    builtInKind: .borderless
  )

  private let storage: Storage

  private init<S: ButtonStyle>(_ style: S, builtInKind: BuiltInButtonStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: ButtonStyle>(_ style: S) {
    if let existing = style as? AnyButtonStyle {
      self = existing
      return
    }
    if style is AutomaticButtonStyle {
      self = Self.automaticSingleton
    } else if style is PlainButtonStyle {
      self = Self.plainSingleton
    } else if style is BorderedButtonStyle {
      self = Self.borderedSingleton
    } else if style is BorderedProminentButtonStyle {
      self = Self.borderedProminentSingleton
    } else if style is BorderlessButtonStyle {
      self = Self.borderlessSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInButtonStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: ButtonStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}

// MARK: - ToggleStyle

/// Configuration passed to `ToggleStyle.makeBody(configuration:)`.
public struct ToggleStyleConfiguration {
  public let label: AnyView
  public let isOn: Binding<Bool>

  public init(label: AnyView, isOn: Binding<Bool>) {
    self.label = label
    self.isOn = isOn
  }
}

/// Protocol customizing the appearance and behavior of `Toggle` views via `.toggleStyle(_:)`.
public protocol ToggleStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: ToggleStyleConfiguration) -> Body
}

internal enum BuiltInToggleStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case `switch` = 1
  case checkbox = 2
  case button = 3
}

/// Type-erased `ToggleStyle` stored in `EnvironmentValues.toggleStyle` (1 pointer word).
public struct AnyToggleStyle: ToggleStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any ToggleStyle
    let builtInKind: BuiltInToggleStyleKind?
    let makeBodyClosure: @UIActor (ToggleStyleConfiguration) -> AnyView

    init<S: ToggleStyle>(_ style: S, builtInKind: BuiltInToggleStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyToggleStyle(
    AutomaticToggleStyle(),
    builtInKind: .automatic
  )
  internal static let switchSingleton = AnyToggleStyle(SwitchToggleStyle(), builtInKind: .switch)
  internal static let checkboxSingleton = AnyToggleStyle(
    CheckboxToggleStyle(),
    builtInKind: .checkbox
  )
  internal static let buttonSingleton = AnyToggleStyle(ButtonToggleStyle(), builtInKind: .button)

  private let storage: Storage

  private init<S: ToggleStyle>(_ style: S, builtInKind: BuiltInToggleStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: ToggleStyle>(_ style: S) {
    if let existing = style as? AnyToggleStyle {
      self = existing
      return
    }
    if style is AutomaticToggleStyle {
      self = Self.automaticSingleton
    } else if style is SwitchToggleStyle {
      self = Self.switchSingleton
    } else if style is CheckboxToggleStyle {
      self = Self.checkboxSingleton
    } else if style is ButtonToggleStyle {
      self = Self.buttonSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInToggleStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}

// MARK: - TextFieldStyle

/// Configuration passed to custom `TextFieldStyle.makeBody(configuration:)`.
public struct TextFieldStyleConfiguration {
  public let field: AnyView
  public let isFocused: Bool
  public let isDisabled: Bool
  public let submitLabel: SubmitLabel

  public init(
    field: AnyView,
    isFocused: Bool = false,
    isDisabled: Bool = false,
    submitLabel: SubmitLabel = .return
  ) {
    self.field = field
    self.isFocused = isFocused
    self.isDisabled = isDisabled
    self.submitLabel = submitLabel
  }
}

/// Protocol customizing the chrome of `TextField` and `SecureField` via `.textFieldStyle(_:)`.
public protocol TextFieldStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: TextFieldStyleConfiguration) -> Body
}

internal enum BuiltInTextFieldStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case plain = 1
  case roundedBorder = 2
}

/// Type-erased `TextFieldStyle` stored in `EnvironmentValues.textFieldStyle` (1 pointer word).
public struct AnyTextFieldStyle: TextFieldStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any TextFieldStyle
    let builtInKind: BuiltInTextFieldStyleKind?
    let makeBodyClosure: @UIActor (TextFieldStyleConfiguration) -> AnyView

    init<S: TextFieldStyle>(_ style: S, builtInKind: BuiltInTextFieldStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyTextFieldStyle(
    AutomaticTextFieldStyle(),
    builtInKind: .automatic
  )
  internal static let plainSingleton = AnyTextFieldStyle(
    PlainTextFieldStyle(),
    builtInKind: .plain
  )
  internal static let roundedBorderSingleton = AnyTextFieldStyle(
    RoundedBorderTextFieldStyle(),
    builtInKind: .roundedBorder
  )

  private let storage: Storage

  private init<S: TextFieldStyle>(_ style: S, builtInKind: BuiltInTextFieldStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: TextFieldStyle>(_ style: S) {
    if let existing = style as? AnyTextFieldStyle {
      self = existing
      return
    }
    if style is AutomaticTextFieldStyle {
      self = Self.automaticSingleton
    } else if style is PlainTextFieldStyle {
      self = Self.plainSingleton
    } else if style is RoundedBorderTextFieldStyle {
      self = Self.roundedBorderSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInTextFieldStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: TextFieldStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}
