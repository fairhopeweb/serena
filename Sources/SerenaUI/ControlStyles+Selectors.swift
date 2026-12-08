// MARK: - PickerStyle

/// Configuration passed to custom `PickerStyle.makeBody(configuration:)`.
public struct PickerStyleConfiguration {
  public struct Option {
    public let label: AnyView
    public let textLabel: String
    public let isSelected: Bool
    public let isDisabled: Bool
    public let select: @UIActor () -> Void

    public init(
      label: AnyView,
      textLabel: String,
      isSelected: Bool,
      isDisabled: Bool,
      select: @escaping @UIActor () -> Void
    ) {
      self.label = label
      self.textLabel = textLabel
      self.isSelected = isSelected
      self.isDisabled = isDisabled
      self.select = select
    }
  }

  public let title: String?
  public let label: AnyView
  public let options: [Option]

  public init(title: String?, label: AnyView, options: [Option]) {
    self.title = title
    self.label = label
    self.options = options
  }
}

/// Protocol customizing `Picker` presentation via `.pickerStyle(_:)`.
public protocol PickerStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: PickerStyleConfiguration) -> Body
}

internal enum BuiltInPickerStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case segmented = 1
  case menu = 2
  case inline = 3
  case radioGroup = 4
  case tabs = 5
}

/// Type-erased `PickerStyle` stored in `EnvironmentValues.pickerStyle` (1 pointer word).
public struct AnyPickerStyle: PickerStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any PickerStyle
    let builtInKind: BuiltInPickerStyleKind?
    let makeBodyClosure: @UIActor (PickerStyleConfiguration) -> AnyView

    init<S: PickerStyle>(_ style: S, builtInKind: BuiltInPickerStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyPickerStyle(
    AutomaticPickerStyle(),
    builtInKind: .automatic
  )
  internal static let segmentedSingleton = AnyPickerStyle(
    SegmentedPickerStyle(),
    builtInKind: .segmented
  )
  internal static let menuSingleton = AnyPickerStyle(MenuPickerStyle(), builtInKind: .menu)
  internal static let inlineSingleton = AnyPickerStyle(InlinePickerStyle(), builtInKind: .inline)
  internal static let radioGroupSingleton = AnyPickerStyle(
    RadioGroupPickerStyle(),
    builtInKind: .radioGroup
  )
  internal static let tabsSingleton = AnyPickerStyle(TabsPickerStyle(), builtInKind: .tabs)

  private let storage: Storage

  private init<S: PickerStyle>(_ style: S, builtInKind: BuiltInPickerStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: PickerStyle>(_ style: S) {
    if let existing = style as? AnyPickerStyle {
      self = existing
      return
    }
    if style is AutomaticPickerStyle {
      self = Self.automaticSingleton
    } else if style is SegmentedPickerStyle {
      self = Self.segmentedSingleton
    } else if style is MenuPickerStyle {
      self = Self.menuSingleton
    } else if style is InlinePickerStyle {
      self = Self.inlineSingleton
    } else if style is RadioGroupPickerStyle {
      self = Self.radioGroupSingleton
    } else if style is TabsPickerStyle {
      self = Self.tabsSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInPickerStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: PickerStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}

// MARK: - LabelStyle

/// Configuration passed to `LabelStyle.makeBody(configuration:)`.
public struct LabelStyleConfiguration {
  public let title: AnyView
  public let icon: AnyView

  public init(title: AnyView, icon: AnyView) {
    self.title = title
    self.icon = icon
  }
}

/// Protocol customizing the layout of `Label` views via `.labelStyle(_:)`.
public protocol LabelStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: LabelStyleConfiguration) -> Body
}

internal enum BuiltInLabelStyleKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case automatic = 0
  case iconOnly = 1
  case titleOnly = 2
  case titleAndIcon = 3
}

/// Type-erased `LabelStyle` stored in `EnvironmentValues.labelStyle` (1 pointer word).
public struct AnyLabelStyle: LabelStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any LabelStyle
    let builtInKind: BuiltInLabelStyleKind?
    let makeBodyClosure: @UIActor (LabelStyleConfiguration) -> AnyView

    init<S: LabelStyle>(_ style: S, builtInKind: BuiltInLabelStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyLabelStyle(
    AutomaticLabelStyle(),
    builtInKind: .automatic
  )
  internal static let iconOnlySingleton = AnyLabelStyle(
    IconOnlyLabelStyle(),
    builtInKind: .iconOnly
  )
  internal static let titleOnlySingleton = AnyLabelStyle(
    TitleOnlyLabelStyle(),
    builtInKind: .titleOnly
  )
  internal static let titleAndIconSingleton = AnyLabelStyle(
    TitleAndIconLabelStyle(),
    builtInKind: .titleAndIcon
  )

  private let storage: Storage

  private init<S: LabelStyle>(_ style: S, builtInKind: BuiltInLabelStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: LabelStyle>(_ style: S) {
    if let existing = style as? AnyLabelStyle {
      self = existing
      return
    }
    if style is AutomaticLabelStyle {
      self = Self.automaticSingleton
    } else if style is IconOnlyLabelStyle {
      self = Self.iconOnlySingleton
    } else if style is TitleOnlyLabelStyle {
      self = Self.titleOnlySingleton
    } else if style is TitleAndIconLabelStyle {
      self = Self.titleAndIconSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInLabelStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: LabelStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}

// MARK: - ProgressViewStyle

/// Configuration passed to `ProgressViewStyle.makeBody(configuration:)`.
public struct ProgressViewStyleConfiguration {
  public let fractionCompleted: Double?
  public let label: AnyView?

  public init(fractionCompleted: Double?, label: AnyView?) {
    self.fractionCompleted = fractionCompleted
    self.label = label
  }
}

/// Protocol customizing the visual presentation of `ProgressView` via `.progressViewStyle(_:)`.
public protocol ProgressViewStyle: Sendable {
  associatedtype Body: View

  @ViewBuilder
  @UIActor
  func makeBody(configuration: ProgressViewStyleConfiguration) -> Body
}

internal enum BuiltInProgressViewStyleKind:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable
{
  case automatic = 0
  case linear = 1
  case circular = 2
}

/// Type-erased `ProgressViewStyle` stored in `EnvironmentValues.progressViewStyle` (1 word).
public struct AnyProgressViewStyle: ProgressViewStyle, Sendable, Equatable {
  private final class Storage: Sendable {
    let typeID: ObjectIdentifier
    let boxed: any ProgressViewStyle
    let builtInKind: BuiltInProgressViewStyleKind?
    let makeBodyClosure: @UIActor (ProgressViewStyleConfiguration) -> AnyView

    init<S: ProgressViewStyle>(_ style: S, builtInKind: BuiltInProgressViewStyleKind?) {
      self.typeID = ObjectIdentifier(S.self)
      self.boxed = style
      self.builtInKind = builtInKind
      self.makeBodyClosure = { config in AnyView(style.makeBody(configuration: config)) }
    }
  }

  internal static let automaticSingleton = AnyProgressViewStyle(
    AutomaticProgressViewStyle(),
    builtInKind: .automatic
  )
  internal static let linearSingleton = AnyProgressViewStyle(
    LinearProgressViewStyle(),
    builtInKind: .linear
  )
  internal static let circularSingleton = AnyProgressViewStyle(
    CircularProgressViewStyle(),
    builtInKind: .circular
  )

  private let storage: Storage

  private init<S: ProgressViewStyle>(_ style: S, builtInKind: BuiltInProgressViewStyleKind?) {
    self.storage = Storage(style, builtInKind: builtInKind)
  }

  public init<S: ProgressViewStyle>(_ style: S) {
    if let existing = style as? AnyProgressViewStyle {
      self = existing
      return
    }
    if style is AutomaticProgressViewStyle {
      self = Self.automaticSingleton
    } else if style is LinearProgressViewStyle {
      self = Self.linearSingleton
    } else if style is CircularProgressViewStyle {
      self = Self.circularSingleton
    } else {
      self.storage = Storage(style, builtInKind: nil)
    }
  }

  internal var builtInKind: BuiltInProgressViewStyleKind? { storage.builtInKind }

  @UIActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> AnyView {
    storage.makeBodyClosure(configuration)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    guard lhs.storage.typeID == rhs.storage.typeID else { return false }
    return StyleBoxEquality.valuesEqual(lhs.storage.boxed, rhs.storage.boxed)
  }
}
