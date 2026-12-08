package import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
private import Synchronization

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
/// Keys do not require `Equatable`, allowing `@AppActor` actions and `@Observable` reference
/// models to live directly in `EnvironmentValues` with per-key revision tracking.
public protocol EnvironmentKey {
  associatedtype Value: Sendable
  static var defaultValue: Value { get }
}

internal enum EnvironmentKeyID: Hashable, Sendable {
  case theme, colorScheme, isEnabled, reducedMotion, controlSize, viewportSize, safeAreaInsets
  case custom(ObjectIdentifier)
}

private protocol EnvironmentOptionalInspector {
  var isNilOptional: Bool { get }
  var wrappedObjectIdentifier: ObjectIdentifier? { get }
}

extension Optional: EnvironmentOptionalInspector {
  fileprivate var isNilOptional: Bool { self == nil }

  fileprivate var wrappedObjectIdentifier: ObjectIdentifier? {
    guard let wrapped = self, type(of: wrapped) is AnyClass else { return nil }
    return ObjectIdentifier(wrapped as AnyObject)
  }
}

private enum EnvironmentRevisionCounter {
  private static let nextRevision = Mutex<UInt64>(1)

  static func next() -> UInt64 {
    nextRevision.withLock { current in
      let allocated = current
      current = current == .max ? 1 : current &+ 1
      return allocated
    }
  }
}

internal struct AnyEnvironmentEntry: Sendable {
  internal let value: any Sendable
  internal let revision: UInt64

  internal func matches(_ other: AnyEnvironmentEntry) -> Bool {
    revision == other.revision || (Self.valuesEqual(value, other.value) ?? false)
  }

  internal static func valuesEqual(_ lhs: any Sendable, _ rhs: any Sendable) -> Bool? {
    if let lhsEq = lhs as? any Equatable {
      return openExistentialEqual(lhsEq, rhs)
    }
    if let lhsOpt = lhs as? any EnvironmentOptionalInspector,
      let rhsOpt = rhs as? any EnvironmentOptionalInspector
    {
      if lhsOpt.isNilOptional || rhsOpt.isNilOptional {
        return lhsOpt.isNilOptional && rhsOpt.isNilOptional
      }
      if let lhsID = lhsOpt.wrappedObjectIdentifier,
        let rhsID = rhsOpt.wrappedObjectIdentifier
      {
        return lhsID == rhsID
      }
      return nil
    }
    if type(of: lhs) is AnyClass && type(of: rhs) is AnyClass {
      return ObjectIdentifier(lhs as AnyObject) == ObjectIdentifier(rhs as AnyObject)
    }
    return nil
  }

  private static func openExistentialEqual<T: Equatable>(_ lhs: T, _ rhs: Any) -> Bool {
    guard let rhsTyped = rhs as? T else { return false }
    return lhs == rhsTyped
  }
}

/// Immutable reference box keeping `Theme` out of inline enum and stack payloads.
internal final class ThemeBox: Sendable {
  internal static let light = ThemeBox(.light)

  internal let value: Theme
  internal let colorScheme: ColorScheme

  internal init(_ value: Theme) {
    self.value = value
    self.colorScheme = value.colorScheme
  }

  internal func matches(_ other: ThemeBox) -> Bool { self === other || value == other.value }
}

/// Immutable reference box keeping `.custom` `EnvironmentDependency` payloads pointer-sized.
internal final class CustomEnvironmentDependency: Sendable {
  internal let keyID: ObjectIdentifier
  internal let revision: UInt64
  internal let matchesEntry: @Sendable (AnyEnvironmentEntry?) -> Bool

  internal init(
    keyID: ObjectIdentifier,
    revision: UInt64,
    matchesEntry: @escaping @Sendable (AnyEnvironmentEntry?) -> Bool
  ) {
    self.keyID = keyID
    self.revision = revision
    self.matchesEntry = matchesEntry
  }
}

internal enum EnvironmentDependency: Sendable {
  case theme(ThemeBox)
  case colorScheme(ColorScheme)
  case isEnabled(Bool)
  case reducedMotion(Bool)
  case controlSize(ControlSize)
  case viewportSize(SIMD2<Float>)
  case safeAreaInsets(EdgeInsets)
  case custom(CustomEnvironmentDependency)

  internal var keyID: EnvironmentKeyID {
    switch self {
    case .theme: .theme
    case .colorScheme: .colorScheme
    case .isEnabled: .isEnabled
    case .reducedMotion: .reducedMotion
    case .controlSize: .controlSize
    case .viewportSize: .viewportSize
    case .safeAreaInsets: .safeAreaInsets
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
    case .custom(let box):
      if let entry = env.rawCustomEntry(for: box.keyID) {
        entry.revision == box.revision || box.matchesEntry(entry)
      } else {
        box.revision == 0 || box.matchesEntry(nil)
      }
    }
  }
}

/// Value-semantic, extensible environment bag propagated down the `SerenaUI` view tree during
/// `@AppActor` lowering and bound via `@TaskLocal` for `@Environment` reads.
public struct EnvironmentValues: Sendable, Equatable {
  /// Active scoped `EnvironmentValues` bound during view lowering, event callbacks, and lifecycle
  /// hooks.
  @TaskLocal package static var current = EnvironmentValues()
  @TaskLocal internal static var activeRecorder: EnvironmentAccessRecorder?
  @TaskLocal internal static var activeWriteTracker: EnvironmentWriteTracker?

  /// Heap-allocated Copy-on-Write backing storage keeping `EnvironmentValues` one pointer wide.
  ///
  /// Shared instances (including `default`) are strictly immutable; every mutating setter calls
  /// `EnvironmentValues.ensureUnique()` before writing, preserving value and `Sendable` safety.
  private final class Storage: @unchecked Sendable {
    static let `default` = Storage()

    var themeBox: ThemeBox = .light
    var colorSchemeOverride: ColorScheme?
    var isEnabled = true
    var reducedMotion = false
    var controlSize: ControlSize = .regular
    var viewportSize = SIMD2<Float>(800, 600)
    var safeAreaInsets = EdgeInsets.zero
    var custom: [ObjectIdentifier: AnyEnvironmentEntry] = [:]

    func copy() -> Storage {
      let clone = Storage()
      clone.themeBox = themeBox
      clone.colorSchemeOverride = colorSchemeOverride
      clone.isEnabled = isEnabled
      clone.reducedMotion = reducedMotion
      clone.controlSize = controlSize
      clone.viewportSize = viewportSize
      clone.safeAreaInsets = safeAreaInsets
      clone.custom = custom
      return clone
    }
  }

  private var storage: Storage

  /// Fast zero-argument initializer sharing immutable default storage with zero heap allocations.
  public init() {
    self.storage = .default
  }

  public init(
    theme: Theme = .light,
    colorScheme: ColorScheme? = nil,
    isEnabled: Bool = true,
    reducedMotion: Bool = false,
    controlSize: ControlSize = .regular,
    viewportSize: SIMD2<Float> = SIMD2(800, 600),
    safeAreaInsets: EdgeInsets = .zero
  ) {
    let storage = Storage()
    storage.themeBox = ThemeBox(theme)
    storage.colorSchemeOverride =
      (colorScheme != nil && colorScheme != theme.colorScheme) ? colorScheme : nil
    storage.isEnabled = isEnabled
    storage.reducedMotion = reducedMotion
    storage.controlSize = controlSize
    storage.viewportSize = Self.sanitizeViewport(viewportSize)
    storage.safeAreaInsets = Self.sanitizeInsets(safeAreaInsets)
    self.storage = storage
  }

  private mutating func ensureUnique() -> Storage {
    if !isKnownUniquelyReferenced(&storage) {
      storage = storage.copy()
    }
    return storage
  }

  /// Identity of the underlying CoW storage instance.
  internal var storageIdentity: ObjectIdentifier { ObjectIdentifier(storage) }

  /// Active design token theme. Updating `theme` synchronizes `colorScheme` automatically.
  public var theme: Theme {
    get {
      Self.activeRecorder?.record(.theme) { .theme(storage.themeBox) }
      return storage.themeBox.value
    }
    set {
      Self.activeWriteTracker?.record(.theme)
      Self.activeWriteTracker?.record(.colorScheme)
      let unique = ensureUnique()
      unique.themeBox = ThemeBox(newValue)
      unique.colorSchemeOverride = nil
    }
  }

  /// Active semantic color scheme (`theme.colorScheme` unless explicitly overridden).
  public var colorScheme: ColorScheme {
    get {
      let resolved = storage.colorSchemeOverride ?? storage.themeBox.colorScheme
      Self.activeRecorder?.record(.colorScheme) { .colorScheme(resolved) }
      return resolved
    }
    set {
      Self.activeWriteTracker?.record(.colorScheme)
      let override: ColorScheme? = (newValue == storage.themeBox.colorScheme) ? nil : newValue
      guard storage.colorSchemeOverride != override else { return }
      ensureUnique().colorSchemeOverride = override
    }
  }

  /// Whether interactive controls in the current subtree are enabled.
  public var isEnabled: Bool {
    get {
      Self.activeRecorder?.record(.isEnabled) { .isEnabled(storage.isEnabled) }
      return storage.isEnabled
    }
    set {
      Self.activeWriteTracker?.record(.isEnabled)
      guard storage.isEnabled != newValue else { return }
      ensureUnique().isEnabled = newValue
    }
  }

  /// Whether motion-sensitive animations should prefer reduced motion.
  public var reducedMotion: Bool {
    get {
      Self.activeRecorder?.record(.reducedMotion) { .reducedMotion(storage.reducedMotion) }
      return storage.reducedMotion
    }
    set {
      Self.activeWriteTracker?.record(.reducedMotion)
      guard storage.reducedMotion != newValue else { return }
      ensureUnique().reducedMotion = newValue
    }
  }

  /// Semantic sizing tier for controls and chrome.
  public var controlSize: ControlSize {
    get {
      Self.activeRecorder?.record(.controlSize) { .controlSize(storage.controlSize) }
      return storage.controlSize
    }
    set {
      Self.activeWriteTracker?.record(.controlSize)
      guard storage.controlSize != newValue else { return }
      ensureUnique().controlSize = newValue
    }
  }

  /// Host viewport size in logical points, always sanitized to finite non-negative coordinates.
  public var viewportSize: SIMD2<Float> {
    get {
      Self.activeRecorder?.record(.viewportSize) { .viewportSize(storage.viewportSize) }
      return storage.viewportSize
    }
    set {
      Self.activeWriteTracker?.record(.viewportSize)
      let sanitized = Self.sanitizeViewport(newValue)
      guard storage.viewportSize != sanitized else { return }
      ensureUnique().viewportSize = sanitized
    }
  }

  /// Safe-area insets in logical points, always sanitized to finite non-negative edges.
  public var safeAreaInsets: EdgeInsets {
    get {
      Self.activeRecorder?.record(.safeAreaInsets) { .safeAreaInsets(storage.safeAreaInsets) }
      return storage.safeAreaInsets
    }
    set {
      Self.activeWriteTracker?.record(.safeAreaInsets)
      let sanitized = Self.sanitizeInsets(newValue)
      guard storage.safeAreaInsets != sanitized else { return }
      ensureUnique().safeAreaInsets = sanitized
    }
  }

  /// Reads or writes a custom `EnvironmentKey` value with per-key revision tracking.
  public subscript<K: EnvironmentKey>(key: K.Type) -> K.Value {
    get {
      let id = ObjectIdentifier(key)
      let entry = storage.custom[id]
      if let recorder = Self.activeRecorder {
        recorder.record(.custom(id)) {
          if let entry {
            return .custom(
              CustomEnvironmentDependency(keyID: id, revision: entry.revision) { other in
                other.map { entry.matches($0) } ?? false
              })
          }
          let defaultVal = K.defaultValue
          return .custom(
            CustomEnvironmentDependency(keyID: id, revision: 0) { other in
              guard let other else { return true }
              return AnyEnvironmentEntry.valuesEqual(defaultVal, other.value) ?? false
            })
        }
      }
      if let entry, let typed = entry.value as? K.Value { return typed }
      return K.defaultValue
    }
    set {
      let id = ObjectIdentifier(key)
      Self.activeWriteTracker?.record(.custom(id))
      if AnyEnvironmentEntry.valuesEqual(newValue, K.defaultValue) == true {
        if storage.custom[id] != nil {
          ensureUnique().custom.removeValue(forKey: id)
        }
        return
      }
      if let existing = storage.custom[id],
        AnyEnvironmentEntry.valuesEqual(existing.value, newValue) == true
      {
        return
      }
      let rev = EnvironmentRevisionCounter.next()
      ensureUnique().custom[id] = AnyEnvironmentEntry(value: newValue, revision: rev)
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

  public static func == (lhs: Self, rhs: Self) -> Bool {
    if lhs.storage === rhs.storage { return true }
    let l = lhs.storage
    let r = rhs.storage
    guard l.themeBox.matches(r.themeBox),
      l.colorSchemeOverride == r.colorSchemeOverride,
      l.isEnabled == r.isEnabled,
      l.reducedMotion == r.reducedMotion,
      l.controlSize == r.controlSize,
      l.viewportSize == r.viewportSize,
      l.safeAreaInsets == r.safeAreaInsets,
      l.custom.count == r.custom.count
    else { return false }
    for (id, lhsEntry) in l.custom {
      guard let rhsEntry = r.custom[id], lhsEntry.matches(rhsEntry) else { return false }
    }
    return true
  }

  internal static func sanitizeViewport(_ size: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(Self.sanitizeNonNegative(size.x), Self.sanitizeNonNegative(size.y))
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

/// Property wrapper reading a value from the active `@TaskLocal` `EnvironmentValues.current`.
@propertyWrapper
public struct Environment<Value>: Sendable {
  private let keyPath: any KeyPath<EnvironmentValues, Value> & Sendable

  public init(_ keyPath: any KeyPath<EnvironmentValues, Value> & Sendable) {
    self.keyPath = keyPath
  }

  public var wrappedValue: Value { EnvironmentValues.current[keyPath: keyPath] }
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
}
