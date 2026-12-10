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
    case .textSelectionEnabled: .textSelectionEnabled
    case .tintColor: .tintColor
    case .foregroundStyle: .foregroundStyle
    case .secondaryForegroundStyle: .secondaryForegroundStyle
    case .tertiaryForegroundStyle: .tertiaryForegroundStyle
    case .imageScale: .imageScale
    case .symbolRenderingMode: .symbolRenderingMode
    case .symbolVariant: .symbolVariant
    case .symbolCatalog: .symbolCatalog
    case .font: .font
    case .semanticFont: .semanticFont
    case .fontDesign: .fontDesign
    case .fontWidth: .fontWidth
    case .fontFamily: .fontFamily
    case .fontWeight: .fontWeight
    case .isBold: .isBold
    case .isItalic: .isItalic
    case .isUnderlined: .isUnderlined
    case .isStrikethrough: .isStrikethrough
    case .multilineTextAlignment: .multilineTextAlignment
    case .lineLimit: .lineLimit
    case .truncationMode: .truncationMode
    case .minimumScaleFactor: .minimumScaleFactor
    case .baselineOffset: .baselineOffset
    case .openURL: .openURL
    case .dismiss: .dismiss
    case .submitLabel: .submitLabel
    case .submitAction: .submitAction
    case .buttonSizing: .buttonSizing
    case .buttonStyle: .buttonStyle
    case .toggleStyle: .toggleStyle
    case .textFieldStyle: .textFieldStyle
    case .pickerStyle: .pickerStyle
    case .labelStyle: .labelStyle
    case .progressViewStyle: .progressViewStyle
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
    case .textSelectionEnabled(let expected): env.rawTextSelectionEnabled == expected
    case .tintColor(let expected): env.rawTintColor == expected
    case .foregroundStyle(let expected): env.rawForegroundStyle == expected.value
    case .secondaryForegroundStyle(let expected):
      env.rawSecondaryForegroundStyle == expected.value
    case .tertiaryForegroundStyle(let expected):
      env.rawTertiaryForegroundStyle == expected.value
    case .imageScale(let expected): env.rawImageScale == expected
    case .symbolRenderingMode(let expected): env.rawSymbolRenderingMode == expected
    case .symbolVariant(let expected): env.rawSymbolVariant == expected
    case .symbolCatalog(let expected): env.rawSymbolCatalog == expected
    case .font(let expected): env.rawFont == expected.value
    case .semanticFont(let expected): env.rawSemanticFont == expected.value
    case .fontDesign(let expected): env.rawFontDesign == expected
    case .fontWidth(let expected): env.rawFontWidth == expected
    case .fontFamily(let expected): env.rawFontFamily == expected.value
    case .fontWeight(let expected): env.rawFontWeight == expected
    case .isBold(let expected): env.rawIsBold == expected
    case .isItalic(let expected): env.rawIsItalic == expected
    case .isUnderlined(let expected): env.rawIsUnderlined == expected
    case .isStrikethrough(let expected): env.rawIsStrikethrough == expected
    case .multilineTextAlignment(let expected): env.rawMultilineTextAlignment == expected
    case .lineLimit(let expected): env.rawLineLimit == expected
    case .truncationMode(let expected): env.rawTruncationMode == expected
    case .minimumScaleFactor(let expected): env.rawMinimumScaleFactor == expected
    case .baselineOffset(let expected): env.rawBaselineOffset == expected
    case .openURL(let expected): env.rawOpenURL == expected
    case .dismiss(let expected): env.rawDismiss == expected
    case .submitLabel(let expected): env.rawSubmitLabel == expected
    case .submitAction(let expected): env.rawSubmitAction == expected
    case .buttonSizing(let expected): env.rawButtonSizing == expected
    case .buttonStyle(let expected): env.rawButtonStyle == expected
    case .toggleStyle(let expected): env.rawToggleStyle == expected
    case .textFieldStyle(let expected): env.rawTextFieldStyle == expected
    case .pickerStyle(let expected): env.rawPickerStyle == expected
    case .labelStyle(let expected): env.rawLabelStyle == expected
    case .progressViewStyle(let expected): env.rawProgressViewStyle == expected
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

// MARK: - Control Action & Style Environment Properties

extension EnvironmentValues {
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
    get {
      Self.activeRecorder?.record(.submitLabel) { .submitLabel(storage.submitLabel) }
      return storage.submitLabel
    }
    set {
      Self.activeWriteTracker?.record(.submitLabel)
      guard storage.submitLabel != newValue else { return }
      ensureUnique().submitLabel = newValue
    }
  }

  /// Submission callback invoked when Return/Enter is pressed in a horizontal text input.
  public var submitAction: SubmitAction? {
    get {
      Self.activeRecorder?.record(.submitAction) { .submitAction(storage.submitAction) }
      return storage.submitAction
    }
    set {
      Self.activeWriteTracker?.record(.submitAction)
      guard storage.submitAction != newValue else { return }
      ensureUnique().submitAction = newValue
    }
  }

  /// Sizing policy applied to descendant `Button` controls.
  public var buttonSizing: ButtonSizing {
    get {
      Self.activeRecorder?.record(.buttonSizing) { .buttonSizing(storage.buttonSizing) }
      return storage.buttonSizing
    }
    set {
      Self.activeWriteTracker?.record(.buttonSizing)
      guard storage.buttonSizing != newValue else { return }
      ensureUnique().buttonSizing = newValue
    }
  }

  /// Style applied to descendant `Button` views.
  public var buttonStyle: AnyButtonStyle {
    get {
      Self.activeRecorder?.record(.buttonStyle) { .buttonStyle(storage.buttonStyle) }
      return storage.buttonStyle
    }
    set {
      Self.activeWriteTracker?.record(.buttonStyle)
      guard storage.buttonStyle != newValue else { return }
      ensureUnique().buttonStyle = newValue
    }
  }

  /// Style applied to descendant `Toggle` views.
  public var toggleStyle: AnyToggleStyle {
    get {
      Self.activeRecorder?.record(.toggleStyle) { .toggleStyle(storage.toggleStyle) }
      return storage.toggleStyle
    }
    set {
      Self.activeWriteTracker?.record(.toggleStyle)
      guard storage.toggleStyle != newValue else { return }
      ensureUnique().toggleStyle = newValue
    }
  }

  /// Style applied to descendant `TextField` and `SecureField` views.
  public var textFieldStyle: AnyTextFieldStyle {
    get {
      Self.activeRecorder?.record(.textFieldStyle) { .textFieldStyle(storage.textFieldStyle) }
      return storage.textFieldStyle
    }
    set {
      Self.activeWriteTracker?.record(.textFieldStyle)
      guard storage.textFieldStyle != newValue else { return }
      ensureUnique().textFieldStyle = newValue
    }
  }

  /// Style applied to descendant `Picker` views.
  public var pickerStyle: AnyPickerStyle {
    get {
      Self.activeRecorder?.record(.pickerStyle) { .pickerStyle(storage.pickerStyle) }
      return storage.pickerStyle
    }
    set {
      Self.activeWriteTracker?.record(.pickerStyle)
      guard storage.pickerStyle != newValue else { return }
      ensureUnique().pickerStyle = newValue
    }
  }

  /// Style applied to descendant `Label` views.
  public var labelStyle: AnyLabelStyle {
    get {
      Self.activeRecorder?.record(.labelStyle) { .labelStyle(storage.labelStyle) }
      return storage.labelStyle
    }
    set {
      Self.activeWriteTracker?.record(.labelStyle)
      guard storage.labelStyle != newValue else { return }
      ensureUnique().labelStyle = newValue
    }
  }

  /// Style applied to descendant `ProgressView` controls.
  public var progressViewStyle: AnyProgressViewStyle {
    get {
      Self.activeRecorder?.record(.progressViewStyle) {
        .progressViewStyle(storage.progressViewStyle)
      }
      return storage.progressViewStyle
    }
    set {
      Self.activeWriteTracker?.record(.progressViewStyle)
      guard storage.progressViewStyle != newValue else { return }
      ensureUnique().progressViewStyle = newValue
    }
  }

  internal var rawOpenURL: OpenURLAction { storage.openURL }
  internal var rawSubmitLabel: SubmitLabel { storage.submitLabel }
  internal var rawSubmitAction: SubmitAction? { storage.submitAction }
  internal var rawButtonSizing: ButtonSizing { storage.buttonSizing }
  internal var rawButtonStyle: AnyButtonStyle { storage.buttonStyle }
  internal var rawToggleStyle: AnyToggleStyle { storage.toggleStyle }
  internal var rawTextFieldStyle: AnyTextFieldStyle { storage.textFieldStyle }
  internal var rawPickerStyle: AnyPickerStyle { storage.pickerStyle }
  internal var rawLabelStyle: AnyLabelStyle { storage.labelStyle }
  internal var rawProgressViewStyle: AnyProgressViewStyle { storage.progressViewStyle }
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
