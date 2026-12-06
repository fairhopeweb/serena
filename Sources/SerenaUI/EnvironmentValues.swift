public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

/// Semantic alias for `SerenaUI.Theme` matching `EnvironmentValues.theme`.
public typealias SerenaTheme = Theme

/// Semantic sizing tier for controls and chrome read via `@Environment(\.controlSize)`.
@frozen
public enum ControlSize: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case small = 0
  case regular = 1
  case large = 2
}

/// Extensible typed key for values propagated through `EnvironmentValues` during lowering.
///
/// Requiring `Equatable & Sendable` lets `ObservedSubtree` compare scoped environments accurately
/// without false cache hits or concurrency warnings.
public protocol EnvironmentKey {
  associatedtype Value: Equatable & Sendable
  static var defaultValue: Value { get }
}

private struct AnyEnvironmentEntry: Sendable {
  let value: any Sendable
  let isEqualToValue: @Sendable (any Sendable) -> Bool

  init<K: EnvironmentKey>(key _: K.Type, value: K.Value) {
    self.value = value
    self.isEqualToValue = { other in
      guard let typed = other as? K.Value else {
        return false
      }
      return typed == value
    }
  }
}

/// Value-semantic, extensible environment bag propagated down the `SerenaUI` view tree during
/// `@AppActor` lowering.
public struct EnvironmentValues: Sendable, Equatable {
  private var storedTheme: Theme
  private var colorSchemeOverride: ColorScheme?
  public var isEnabled: Bool
  public var reducedMotion: Bool
  public var controlSize: ControlSize
  private var storedViewportSize: SIMD2<Float>
  private var storedSafeAreaInsets: EdgeInsets
  private var storage: [ObjectIdentifier: AnyEnvironmentEntry]

  public init(
    theme: Theme = .light,
    colorScheme: ColorScheme? = nil,
    isEnabled: Bool = true,
    reducedMotion: Bool = false,
    controlSize: ControlSize = .regular,
    viewportSize: SIMD2<Float> = SIMD2(800, 600),
    safeAreaInsets: EdgeInsets = .zero
  ) {
    self.storedTheme = theme
    if let colorScheme, colorScheme != theme.colorScheme {
      self.colorSchemeOverride = colorScheme
    } else {
      self.colorSchemeOverride = nil
    }
    self.isEnabled = isEnabled
    self.reducedMotion = reducedMotion
    self.controlSize = controlSize
    self.storedViewportSize = Self.sanitizeViewport(viewportSize)
    self.storedSafeAreaInsets = Self.sanitizeInsets(safeAreaInsets)
    self.storage = [:]
  }

  /// Active design token theme. Updating `theme` synchronizes `colorScheme` automatically.
  public var theme: Theme {
    get { storedTheme }
    set {
      storedTheme = newValue
      colorSchemeOverride = nil
    }
  }

  /// Active semantic color scheme (`theme.colorScheme` unless explicitly overridden).
  public var colorScheme: ColorScheme {
    get { colorSchemeOverride ?? storedTheme.colorScheme }
    set {
      colorSchemeOverride = (newValue == storedTheme.colorScheme) ? nil : newValue
    }
  }

  /// Host viewport size in logical points, always sanitized to finite non-negative coordinates.
  public var viewportSize: SIMD2<Float> {
    get { storedViewportSize }
    set { storedViewportSize = Self.sanitizeViewport(newValue) }
  }

  /// Safe-area insets in logical points, always sanitized to finite non-negative edges.
  public var safeAreaInsets: EdgeInsets {
    get { storedSafeAreaInsets }
    set { storedSafeAreaInsets = Self.sanitizeInsets(newValue) }
  }

  /// Reads or writes a custom `EnvironmentKey` value. Storing `K.defaultValue` removes any override
  /// so canonical `Equatable` comparison remains exact.
  public subscript<K: EnvironmentKey>(key: K.Type) -> K.Value {
    get {
      if let entry = storage[ObjectIdentifier(key)], let typed = entry.value as? K.Value {
        return typed
      }
      return K.defaultValue
    }
    set {
      let id = ObjectIdentifier(key)
      if newValue == K.defaultValue {
        storage.removeValue(forKey: id)
      } else {
        storage[id] = AnyEnvironmentEntry(key: key, value: newValue)
      }
    }
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.storedTheme == rhs.storedTheme,
      lhs.colorSchemeOverride == rhs.colorSchemeOverride,
      lhs.isEnabled == rhs.isEnabled,
      lhs.reducedMotion == rhs.reducedMotion,
      lhs.controlSize == rhs.controlSize,
      lhs.storedViewportSize == rhs.storedViewportSize,
      lhs.storedSafeAreaInsets == rhs.storedSafeAreaInsets,
      lhs.storage.count == rhs.storage.count
    else {
      return false
    }
    for (id, lhsEntry) in lhs.storage {
      guard let rhsEntry = rhs.storage[id],
        lhsEntry.isEqualToValue(rhsEntry.value)
      else {
        return false
      }
    }
    return true
  }

  internal static func sanitizeViewport(_ size: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(
      Self.sanitizeNonNegative(size.x),
      Self.sanitizeNonNegative(size.y)
    )
  }

  internal static func sanitizeInsets(_ insets: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: Self.sanitizeNonNegative(insets.top),
      right: Self.sanitizeNonNegative(insets.right),
      bottom: Self.sanitizeNonNegative(insets.bottom),
      left: Self.sanitizeNonNegative(insets.left)
    )
  }

  private static func sanitizeNonNegative(_ value: Float) -> Float {
    (value.isFinite && value > 0) ? value : 0
  }
}

/// Property wrapper reading a value from the active `@AppActor` `UIEnvironment.current.values`.
@propertyWrapper
public struct Environment<Value> {
  private let keyPath: KeyPath<EnvironmentValues, Value>

  public init(_ keyPath: KeyPath<EnvironmentValues, Value>) {
    self.keyPath = keyPath
  }

  @AppActor
  public var wrappedValue: Value {
    UIEnvironment.current.values[keyPath: keyPath]
  }
}

/// Scoping primitive view that overrides a single `EnvironmentValues` key path for its subtree
/// and restores the enclosing environment cleanly after lowering.
public struct EnvironmentScopeView<
  Content: View,
  Value: Equatable & Sendable
>: PrimitiveView, ViewLowerable {
  public let keyPath: WritableKeyPath<EnvironmentValues, Value>
  public let value: Value
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    keyPath: WritableKeyPath<EnvironmentValues, Value>,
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
    let previousEnv = session.environment
    var scopedEnv = previousEnv
    scopedEnv.values[keyPath: keyPath] = value
    session.environment = scopedEnv
    defer { session.environment = previousEnv }
    return scopedEnv.withActive {
      session.lowerView(
        content,
        path: path.child(tag: 0x0C, value: 1),
        overlayPatch: overlayPatch
      )
    }
  }
}

extension UIEnvironment {
  public init(values: EnvironmentValues) {
    self.init(
      theme: values.theme,
      colorScheme: values.colorScheme,
      reducedMotion: values.reducedMotion,
      viewportSize: values.viewportSize
    )
    self.values = values
  }

  public var isEnabled: Bool {
    get { values.isEnabled }
    set { values.isEnabled = newValue }
  }

  public var controlSize: ControlSize {
    get { values.controlSize }
    set { values.controlSize = newValue }
  }
}

extension View {
  /// Overrides a single `EnvironmentValues` property for all descendant views during lowering.
  public func environment<V: Equatable & Sendable>(
    _ keyPath: WritableKeyPath<EnvironmentValues, V>,
    _ value: V,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> EnvironmentScopeView<Self, V> {
    EnvironmentScopeView(
      keyPath: keyPath,
      value: value,
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}
