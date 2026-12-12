internal import SerenaRuntime

// MARK: - EnvironmentDependency Matching

extension EnvironmentDependency {
  internal var keyID: EnvironmentKeyID {
    switch self {
    case .theme: .theme
    case .colorScheme: .colorScheme
    case .isEnabled: .isEnabled
    case .reducedMotion: .reducedMotion
    case .controlSize: .controlSize
    case .viewportSize: .viewportSize
    case .safeAreaInsets: .safeAreaInsets
    case .scenePhase: .scenePhase
    case .deviceClass: .deviceClass
    case .layoutDirection: .layoutDirection
    case .tintColor: .tintColor
    case .foregroundStyle: .foregroundStyle
    case .font: .font
    case .semanticFont: .semanticFont
    case .fontWeight: .fontWeight
    case .openURL: .openURL
    case .dismiss: .dismiss
    case .object(let typeID, _): .object(typeID)
    case .custom(let box): .custom(box.keyID)
    }
  }

  internal func matches(_ env: EnvironmentValues) -> Bool {
    switch self {
    case .theme(let expected): env.rawThemeBox.matches(expected)
    case .colorScheme(let expected): env.rawColorScheme == expected
    case .isEnabled(let expected): env.rawIsEnabled == expected
    case .reducedMotion(let expected): env.rawReducedMotion == expected
    case .controlSize(let expected): env.rawControlSize == expected
    case .viewportSize(let expected): env.rawViewportSize == expected
    case .safeAreaInsets(let expected): env.rawSafeAreaInsets == expected
    case .scenePhase(let expected): env.rawScenePhase == expected
    case .deviceClass(let expected): env.rawDeviceClass == expected
    case .layoutDirection(let expected): env.rawLayoutDirection == expected
    case .tintColor(let expected): env.rawTintColor == expected
    case .foregroundStyle(let expected): env.rawForegroundStyle == expected.value
    case .font(let expected): env.rawFont == expected.value
    case .semanticFont(let expected): env.rawSemanticFont == expected.value
    case .fontWeight(let expected): env.rawFontWeight == expected
    case .openURL(let expected): env.rawOpenURL == expected
    case .dismiss(let expected): env.rawDismiss == expected
    case .object(let typeID, let expectedInstance):
      env.rawObjectInstanceID(for: typeID) == expectedInstance
    case .custom(let box):
      if let entry = env.rawCustomEntry(for: box.keyID) {
        entry.revision == box.revision || box.matchesEntry(entry)
      } else {
        box.revision == 0 || box.matchesEntry(nil)
      }
    }
  }
}

// MARK: - Control Action & Style Environment Keys

private struct SubmitLabelKey: EnvironmentKey {
  static let defaultValue: SubmitLabel = .return
}

private struct SubmitActionKey: EnvironmentKey {
  static let defaultValue: SubmitAction? = nil
}

private struct ButtonSizingKey: EnvironmentKey {
  static let defaultValue: ButtonSizing = .automatic
}

private struct ButtonStyleKey: EnvironmentKey {
  static let defaultValue: AnyButtonStyle = .automaticSingleton
}

private struct ToggleStyleKey: EnvironmentKey {
  static let defaultValue: AnyToggleStyle = .automaticSingleton
}

private struct TextFieldStyleKey: EnvironmentKey {
  static let defaultValue: AnyTextFieldStyle = .automaticSingleton
}

private struct PickerStyleKey: EnvironmentKey {
  static let defaultValue: AnyPickerStyle = .automaticSingleton
}

private struct LabelStyleKey: EnvironmentKey {
  static let defaultValue: AnyLabelStyle = .automaticSingleton
}

private struct ProgressViewStyleKey: EnvironmentKey {
  static let defaultValue: AnyProgressViewStyle = .automaticSingleton
}

// MARK: - Control Action & Style Environment Properties

extension EnvironmentValues {
  internal static var buttonStyleKeyID: EnvironmentKeyID {
    .custom(ObjectIdentifier(ButtonStyleKey.self))
  }

  internal static var textFieldStyleKeyID: EnvironmentKeyID {
    .custom(ObjectIdentifier(TextFieldStyleKey.self))
  }

  /// Action used by `Link` and custom controls to open external URLs.
  /// Delegates to `@Environment(\.desktopServices).openURL` when no custom handler is set.
  public var openURL: OpenURLAction {
    get {
      Self.activeRecorder?.record(.openURL) { .openURL(storage.openURL) }
      if storage.openURL != .default {
        return storage.openURL
      }
      return desktopServicesEntry.defaultOpenURL
    }
    set {
      Self.activeWriteTracker?.record(.openURL)
      guard storage.openURL != newValue else { return }
      ensureUnique().openURL = newValue
    }
  }

  /// Semantic Return-key label for text input controls.
  public var submitLabel: SubmitLabel {
    get { self[SubmitLabelKey.self] }
    set { self[SubmitLabelKey.self] = newValue }
  }

  /// Submission callback invoked when Return/Enter is pressed in a horizontal text input.
  public var submitAction: SubmitAction? {
    get { self[SubmitActionKey.self] }
    set { self[SubmitActionKey.self] = newValue }
  }

  /// Sizing policy applied to descendant `Button` controls.
  public var buttonSizing: ButtonSizing {
    get { self[ButtonSizingKey.self] }
    set { self[ButtonSizingKey.self] = newValue }
  }

  /// Style applied to descendant `Button` views.
  public var buttonStyle: AnyButtonStyle {
    get { self[ButtonStyleKey.self] }
    set { self[ButtonStyleKey.self] = newValue }
  }

  /// Style applied to descendant `Toggle` views.
  public var toggleStyle: AnyToggleStyle {
    get { self[ToggleStyleKey.self] }
    set { self[ToggleStyleKey.self] = newValue }
  }

  /// Style applied to descendant `TextField` and `SecureField` views.
  public var textFieldStyle: AnyTextFieldStyle {
    get { self[TextFieldStyleKey.self] }
    set { self[TextFieldStyleKey.self] = newValue }
  }

  /// Style applied to descendant `Picker` views.
  public var pickerStyle: AnyPickerStyle {
    get { self[PickerStyleKey.self] }
    set { self[PickerStyleKey.self] = newValue }
  }

  /// Style applied to descendant `Label` views.
  public var labelStyle: AnyLabelStyle {
    get { self[LabelStyleKey.self] }
    set { self[LabelStyleKey.self] = newValue }
  }

  /// Style applied to descendant `ProgressView` controls.
  public var progressViewStyle: AnyProgressViewStyle {
    get { self[ProgressViewStyleKey.self] }
    set { self[ProgressViewStyleKey.self] = newValue }
  }

  internal var rawOpenURL: OpenURLAction { storage.openURL }
}

// MARK: - Control Style & Submit View Modifiers

extension View {
  /// Sets the semantic submit label for descendant text inputs.
  public func submitLabel(
    _ submitLabel: SubmitLabel,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.submitLabel, submitLabel, fileID: fileID, line: line, column: column)
  }

  /// Attaches an action invoked when a descendant horizontal text input is submitted via Return.
  public func onSubmit(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    _ action: @escaping @AppActor () -> Void
  ) -> some View {
    environment(\.submitAction, SubmitAction(action), fileID: fileID, line: line, column: column)
  }

  /// Sets the sizing policy for descendant `Button` views.
  public func buttonSizing(
    _ sizing: ButtonSizing,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.buttonSizing, sizing, fileID: fileID, line: line, column: column)
  }

  /// Sets the style for descendant `Button` views.
  public func buttonStyle<S: ButtonStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.buttonStyle, AnyButtonStyle(style), fileID: fileID, line: line, column: column)
  }

  /// Sets the style for descendant `Toggle` views.
  public func toggleStyle<S: ToggleStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.toggleStyle, AnyToggleStyle(style), fileID: fileID, line: line, column: column)
  }

  /// Sets the style for descendant `TextField` and `SecureField` views.
  public func textFieldStyle<S: TextFieldStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(
      \.textFieldStyle,
      AnyTextFieldStyle(style),
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Sets the style for descendant `Picker` views.
  public func pickerStyle<S: PickerStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.pickerStyle, AnyPickerStyle(style), fileID: fileID, line: line, column: column)
  }

  /// Sets the style for descendant `Label` views.
  public func labelStyle<S: LabelStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.labelStyle, AnyLabelStyle(style), fileID: fileID, line: line, column: column)
  }

  /// Sets the style for descendant `ProgressView` controls.
  public func progressViewStyle<S: ProgressViewStyle>(
    _ style: S,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(
      \.progressViewStyle,
      AnyProgressViewStyle(style),
      fileID: fileID,
      line: line,
      column: column
    )
  }
}

// MARK: - OpenWindowAction Environment Key

/// Request emitted by `OpenWindowAction` to spawn or focus a declared desktop window scene.
public struct OpenWindowRequest: Sendable {
  public let id: String?
  public let valueTypeID: ObjectIdentifier?
  public let value: (any Sendable)?

  public init(
    id: String? = nil,
    valueTypeID: ObjectIdentifier? = nil,
    value: (any Sendable)? = nil
  ) {
    self.id = id
    self.valueTypeID = valueTypeID
    self.value = value
  }
}

/// Environment action dynamically opening declared `Window` and `WindowGroup` scenes at runtime,
/// read via `@Environment(\.openWindow)`.
public struct OpenWindowAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let handler: @AppActor (OpenWindowRequest) -> Void

    init(_ handler: @escaping @AppActor (OpenWindowRequest) -> Void) {
      self.handler = handler
    }
  }

  /// Default no-op `OpenWindowAction` singleton for headless and standalone hosts.
  public static let `default` = OpenWindowAction { _ in }

  private let storage: Storage

  public init(handler: @escaping @AppActor (OpenWindowRequest) -> Void) {
    self.storage = Storage(handler)
  }

  /// Opens a declared `Window` (or focuses it if already open) or spawns a new `WindowGroup`
  /// instance matching `id`.
  @AppActor
  public func callAsFunction(id: String) {
    storage.handler(OpenWindowRequest(id: id))
  }

  /// Spawns a parameterized `WindowGroup(id:for:)` instance matching `id` and `D` with `value`.
  @AppActor
  public func callAsFunction<D: Hashable & Sendable>(id: String, value: D) {
    storage.handler(
      OpenWindowRequest(id: id, valueTypeID: ObjectIdentifier(D.self), value: value)
    )
  }

  /// Spawns a parameterized `WindowGroup(for:)` instance matching `D` with `value`.
  @AppActor
  public func callAsFunction<D: Hashable & Sendable>(value: D) {
    storage.handler(
      OpenWindowRequest(id: nil, valueTypeID: ObjectIdentifier(D.self), value: value)
    )
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

private struct OpenWindowActionKey: EnvironmentKey {
  static let defaultValue = OpenWindowAction.default
}

extension EnvironmentValues {
  /// Action dynamically opening declared `Window` / `WindowGroup` scenes on OS Thread 0.
  public var openWindow: OpenWindowAction {
    get { self[OpenWindowActionKey.self] }
    set { self[OpenWindowActionKey.self] = newValue }
  }
}
