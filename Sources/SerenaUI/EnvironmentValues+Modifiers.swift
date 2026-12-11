public import Observation
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
public import SerenaText

// MARK: - Tint & Typography Environment Values

extension EnvironmentValues {
  /// Optional accent tint color overriding `theme.palette.accent` for `.tint` / `.accentColor`.
  public var tintColor: Color? {
    get {
      Self.activeRecorder?.record(.tintColor) { .tintColor(storage.tintColor) }
      return storage.tintColor
    }
    set {
      Self.activeWriteTracker?.record(.tintColor)
      guard storage.tintColor != newValue else { return }
      ensureUnique().tintColor = newValue
    }
  }

  /// Inherited foreground `ShapeStyle` applied to descendant `Text` and template `Image` views.
  public var foregroundStyle: AnyShapeStyle? {
    get {
      Self.activeRecorder?.record(.foregroundStyle) {
        .foregroundStyle(SendableBox(storage.foregroundStyle))
      }
      return storage.foregroundStyle
    }
    set {
      Self.activeWriteTracker?.record(.foregroundStyle)
      guard storage.foregroundStyle != newValue else { return }
      ensureUnique().foregroundStyle = newValue
    }
  }

  /// Inherited base font style applied to descendant `Text` views.
  public var font: TextStyle? {
    get {
      Self.activeRecorder?.record(.font) { .font(SendableBox(storage.font)) }
      return storage.font
    }
    set {
      Self.activeWriteTracker?.record(.font)
      guard storage.font != newValue else { return }
      ensureUnique().font = newValue
    }
  }

  /// Inherited declarative `Font` applied to descendant `Text` views.
  public var semanticFont: Font? {
    get {
      Self.activeRecorder?.record(.semanticFont) {
        .semanticFont(SendableBox(storage.semanticFont))
      }
      return storage.semanticFont
    }
    set {
      Self.activeWriteTracker?.record(.semanticFont)
      guard storage.semanticFont != newValue else { return }
      ensureUnique().semanticFont = newValue
    }
  }

  /// Inherited typeface design (`.serif`, `.rounded`, `.monospaced`, `.default`) applied to
  /// descendant `Text` views.
  public var fontDesign: Font.Design? {
    get {
      Self.activeRecorder?.record(.fontDesign) { .fontDesign(storage.fontDesign) }
      return storage.fontDesign
    }
    set {
      Self.activeWriteTracker?.record(.fontDesign)
      guard storage.fontDesign != newValue else { return }
      ensureUnique().fontDesign = newValue
    }
  }

  /// Inherited OpenType glyph width (`.compressed`, `.condensed`, `.standard`, `.expanded`) applied
  /// to descendant `Text` views.
  public var fontWidth: Font.Width? {
    get {
      Self.activeRecorder?.record(.fontWidth) { .fontWidth(storage.fontWidth) }
      return storage.fontWidth
    }
    set {
      Self.activeWriteTracker?.record(.fontWidth)
      guard storage.fontWidth != newValue else { return }
      ensureUnique().fontWidth = newValue
    }
  }

  /// Inherited explicit font family name applied to descendant `Text` views.
  public var fontFamily: String? {
    get {
      Self.activeRecorder?.record(.fontFamily) { .fontFamily(SendableBox(storage.fontFamily)) }
      return storage.fontFamily
    }
    set {
      Self.activeWriteTracker?.record(.fontFamily)
      guard storage.fontFamily != newValue else { return }
      ensureUnique().fontFamily = newValue
    }
  }

  /// Inherited font weight applied to descendant `Text` views.
  public var fontWeight: FontWeight? {
    get {
      Self.activeRecorder?.record(.fontWeight) { .fontWeight(storage.fontWeight) }
      return storage.fontWeight
    }
    set {
      Self.activeWriteTracker?.record(.fontWeight)
      guard storage.fontWeight != newValue else { return }
      ensureUnique().fontWeight = newValue
    }
  }

  /// Inherited bold toggle applied to descendant `Text` views.
  public var isBold: Bool? {
    get {
      Self.activeRecorder?.record(.isBold) { .isBold(storage.isBold) }
      return storage.isBold
    }
    set {
      Self.activeWriteTracker?.record(.isBold)
      guard storage.isBold != newValue else { return }
      ensureUnique().isBold = newValue
    }
  }

  /// Inherited italic toggle applied to descendant `Text` views.
  public var isItalic: Bool? {
    get {
      Self.activeRecorder?.record(.isItalic) { .isItalic(storage.isItalic) }
      return storage.isItalic
    }
    set {
      Self.activeWriteTracker?.record(.isItalic)
      guard storage.isItalic != newValue else { return }
      ensureUnique().isItalic = newValue
    }
  }

  /// Inherited underline toggle applied to descendant `Text` views.
  public var isUnderlined: Bool? {
    get {
      Self.activeRecorder?.record(.isUnderlined) { .isUnderlined(storage.isUnderlined) }
      return storage.isUnderlined
    }
    set {
      Self.activeWriteTracker?.record(.isUnderlined)
      guard storage.isUnderlined != newValue else { return }
      ensureUnique().isUnderlined = newValue
    }
  }

  /// Inherited strikethrough toggle applied to descendant `Text` views.
  public var isStrikethrough: Bool? {
    get {
      Self.activeRecorder?.record(.isStrikethrough) { .isStrikethrough(storage.isStrikethrough) }
      return storage.isStrikethrough
    }
    set {
      Self.activeWriteTracker?.record(.isStrikethrough)
      guard storage.isStrikethrough != newValue else { return }
      ensureUnique().isStrikethrough = newValue
    }
  }

  /// Inherited paragraph alignment applied to descendant `Text` views.
  public var multilineTextAlignment: TextAlignment? {
    get {
      Self.activeRecorder?.record(.multilineTextAlignment) {
        .multilineTextAlignment(storage.multilineTextAlignment)
      }
      return storage.multilineTextAlignment
    }
    set {
      Self.activeWriteTracker?.record(.multilineTextAlignment)
      guard storage.multilineTextAlignment != newValue else { return }
      ensureUnique().multilineTextAlignment = newValue
    }
  }

  /// Inherited maximum line count applied to descendant `Text` views.
  public var lineLimit: Int? {
    get {
      Self.activeRecorder?.record(.lineLimit) { .lineLimit(storage.lineLimit) }
      return storage.lineLimit
    }
    set {
      Self.activeWriteTracker?.record(.lineLimit)
      guard storage.lineLimit != newValue else { return }
      ensureUnique().lineLimit = newValue
    }
  }

  /// Active layout direction (`.leftToRight` or `.rightToLeft`) propagated to all layout nodes.
  public var layoutDirection: LayoutDirection {
    get {
      Self.activeRecorder?.record(.layoutDirection) { .layoutDirection(storage.layoutDirection) }
      return storage.layoutDirection
    }
    set {
      Self.activeWriteTracker?.record(.layoutDirection)
      guard storage.layoutDirection != newValue else { return }
      ensureUnique().layoutDirection = newValue
    }
  }

  /// Whether read-only `Text` views in this subtree permit pointer selection and clipboard copy.
  public var textSelectionEnabled: Bool {
    get {
      Self.activeRecorder?.record(.textSelectionEnabled) {
        .textSelectionEnabled(storage.textSelectionEnabled)
      }
      return storage.textSelectionEnabled
    }
    set {
      Self.activeWriteTracker?.record(.textSelectionEnabled)
      guard storage.textSelectionEnabled != newValue else { return }
      ensureUnique().textSelectionEnabled = newValue
    }
  }

  /// Inherited ellipsis truncation mode applied to descendant `Text` views.
  public var truncationMode: TruncationMode? {
    get {
      Self.activeRecorder?.record(.truncationMode) { .truncationMode(storage.truncationMode) }
      return storage.truncationMode
    }
    set {
      Self.activeWriteTracker?.record(.truncationMode)
      guard storage.truncationMode != newValue else { return }
      ensureUnique().truncationMode = newValue
    }
  }

  /// Inherited minimum font scale factor applied to descendant `Text` views.
  public var minimumScaleFactor: Float? {
    get {
      Self.activeRecorder?.record(.minimumScaleFactor) {
        .minimumScaleFactor(storage.minimumScaleFactor)
      }
      return storage.minimumScaleFactor
    }
    set {
      Self.activeWriteTracker?.record(.minimumScaleFactor)
      let safe = newValue.map(TextStyle.sanitizeMinimumScaleFactor)
      guard storage.minimumScaleFactor != safe else { return }
      ensureUnique().minimumScaleFactor = safe
    }
  }

  /// Inherited vertical baseline offset in logical points applied to descendant `Text` views.
  public var baselineOffset: Float? {
    get {
      Self.activeRecorder?.record(.baselineOffset) { .baselineOffset(storage.baselineOffset) }
      return storage.baselineOffset
    }
    set {
      Self.activeWriteTracker?.record(.baselineOffset)
      let safe = newValue.flatMap { $0.isFinite ? $0 : nil }
      guard storage.baselineOffset != safe else { return }
      ensureUnique().baselineOffset = safe
    }
  }

  internal var rawTheme: Theme { storage.themeBox.value }
  internal var rawThemeBox: ThemeBox { storage.themeBox }
  internal var rawColorScheme: ColorScheme {
    storage.colorSchemeOverride ?? storage.themeBox.colorScheme
  }
  internal var rawIsEnabled: Bool { storage.isEnabled }
  internal var rawReducedMotion: Bool { storage.reducedMotion }
  internal var rawControlSize: ControlSize { storage.controlSize }
  internal var rawViewportSize: SIMD2<Float> { storage.viewportSize }
  internal var rawSafeAreaInsets: EdgeInsets { storage.safeAreaInsets }
  internal var rawLayoutDirection: LayoutDirection { storage.layoutDirection }
  internal var rawTextSelectionEnabled: Bool { storage.textSelectionEnabled }
  internal var rawTintColor: Color? { storage.tintColor }
  internal var rawForegroundStyle: AnyShapeStyle? { storage.foregroundStyle }
  internal var rawFont: TextStyle? { storage.font }
  internal var rawSemanticFont: Font? { storage.semanticFont }
  internal var rawFontDesign: FontDesign? { storage.fontDesign }
  internal var rawFontWidth: FontWidth? { storage.fontWidth }
  internal var rawFontFamily: String? { storage.fontFamily }
  internal var rawFontWeight: FontWeight? { storage.fontWeight }
  internal var rawIsBold: Bool? { storage.isBold }
  internal var rawIsItalic: Bool? { storage.isItalic }
  internal var rawIsUnderlined: Bool? { storage.isUnderlined }
  internal var rawIsStrikethrough: Bool? { storage.isStrikethrough }
  internal var rawMultilineTextAlignment: TextAlignment? { storage.multilineTextAlignment }
  internal var rawLineLimit: Int? { storage.lineLimit }
  internal var rawTruncationMode: TruncationMode? { storage.truncationMode }
  internal var rawMinimumScaleFactor: Float? { storage.minimumScaleFactor }
  internal var rawBaselineOffset: Float? { storage.baselineOffset }

  internal func rawCustomEntry(for id: ObjectIdentifier) -> AnyEnvironmentEntry? {
    storage.custom[id]
  }

  internal mutating func setTrackingKeys<V>(
    _ keyPath: WritableKeyPath<EnvironmentValues, V>,
    to value: V
  ) -> [EnvironmentKeyID] {
    let tracker = EnvironmentWriteTracker()
    Self.$activeWriteTracker.withValue(tracker) {
      Self.$activeRecorder.withValue(nil) {
        self[keyPath: keyPath] = value
      }
    }
    return tracker.takeKeys()
  }

  internal func withCurrent<T>(_ body: () throws -> T) rethrows -> T {
    try Self.$current.withValue(self) {
      try Self.$activeRecorder.withValue(nil, operation: body)
    }
  }

  internal func withCurrentAsync<T>(_ body: () async throws -> T) async rethrows -> T {
    try await Self.$current.withValue(self) {
      try await Self.$activeRecorder.withValue(nil, operation: body)
    }
  }
}

// MARK: - @Environment Property Wrapper & Scoping Modifiers

private protocol EnvironmentOptionalNil {
  static var environmentNilValue: Self { get }
}

extension Optional: EnvironmentOptionalNil {
  fileprivate static var environmentNilValue: Self { nil }
}

/// Property wrapper reading a value or type-keyed `@Observable` object from the active `@TaskLocal`
/// `EnvironmentValues.current`.
@propertyWrapper
public struct Environment<Value>: Sendable {
  private enum Source: Sendable {
    case keyPath(any KeyPath<EnvironmentValues, Value> & Sendable)
    case requiredObject(typeID: ObjectIdentifier, typeName: String)
    case optionalObject(typeID: ObjectIdentifier)
  }

  private let source: Source

  public init(_ keyPath: any KeyPath<EnvironmentValues, Value> & Sendable) {
    self.source = .keyPath(keyPath)
  }

  /// Reads a required `@Observable` object injected via `.environment(_:)`.
  public init(_ objectType: Value.Type) where Value: AnyObject & Observable {
    self.source = .requiredObject(
      typeID: ObjectIdentifier(objectType),
      typeName: String(reflecting: objectType)
    )
  }

  /// Reads an optional `@Observable` object injected via `.environment(_:)`, returning `nil` when
  /// no instance is present in the enclosing environment.
  @_disfavoredOverload
  public init<T: AnyObject & Observable>(_ objectType: T.Type) where Value == T? {
    self.source = .optionalObject(typeID: ObjectIdentifier(objectType))
  }

  /// Reads an optional `@Observable` object using `@Environment(Model?.self)` shorthand.
  public init<T: AnyObject & Observable>(_ objectType: T?.Type) where Value == T? {
    self.source = .optionalObject(typeID: ObjectIdentifier(T.self))
  }

  @AppActor
  public var wrappedValue: Value {
    let env = EnvironmentValues.current
    switch source {
    case .keyPath(let keyPath):
      return env[keyPath: keyPath]
    case .requiredObject(let typeID, let typeName):
      guard let box = env.objectBox(for: typeID) else {
        preconditionFailure(
          "No Observable object of type \(typeName) found in EnvironmentValues. "
            + "Attach .environment(_:) to an ancestor view or use optional @Environment."
        )
      }
      guard let typed = box.object as? Value else {
        preconditionFailure("Expected @Environment(\(typeName).self) object type mismatch.")
      }
      return typed
    case .optionalObject(let typeID):
      if let box = env.objectBox(for: typeID), let typed = box.object as? Value {
        return typed
      }
      guard let nilProvider = Value.self as? any EnvironmentOptionalNil.Type,
        let empty = nilProvider.environmentNilValue as? Value
      else {
        preconditionFailure("Optional @Environment storage expects an Optional Value type.")
      }
      return empty
    }
  }
}

/// Scoping primitive view that overrides a single `EnvironmentValues` key path for its subtree
/// and restores the enclosing environment cleanly after lowering.
package struct EnvironmentScopeView<
  Content: View, Value: Sendable
>: PrimitiveView, ViewLowerable {
  package let keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable
  package let value: Value
  package let provenance: SourceProvenance
  package let content: Content

  package init(
    keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable,
    value: Value,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.keyPath = keyPath
    self.value = value
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousLayer = session.environmentLayer
    let wrappedOverlay = overlayPatch.map {
      session.wrapStylePatchCallbacks($0, with: previousLayer)
    }
    var scopedEnv = session.environment
    let writtenKeys = scopedEnv.setTrackingKeys(keyPath, to: value)
    let (kp, val) = (keyPath, value)
    let childPath = path.child(tag: 0x0C, value: 1)
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: writtenKeys,
      apply: { $0[keyPath: kp] = val },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
  }
}

extension View {
  /// Overrides a single `EnvironmentValues` property for all descendant views during lowering.
  public func environment<V: Sendable>(
    _ keyPath: any WritableKeyPath<EnvironmentValues, V> & Sendable,
    _ value: V,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentScopeView(
      keyPath: keyPath, value: value, fileID: fileID, line: line, column: column
    ) { self }
  }

  /// Overrides the active `Theme` and `ColorScheme` for all descendant views while restoring the
  /// enclosing environment cleanly after lowering.
  public func preferredTheme(
    _ theme: Theme,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.theme, theme, fileID: fileID, line: line, column: column)
  }

  /// Sets the active tint color for descendant `.tint` / `.accentColor` shape styles.
  public func tint(
    _ color: Color?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.tintColor, color, fileID: fileID, line: line, column: column)
  }
}
