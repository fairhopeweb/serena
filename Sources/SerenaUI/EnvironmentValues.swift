public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
internal import SerenaText
private import Synchronization

/// Semantic alias for `SerenaUI.Theme` matching `EnvironmentValues.theme`.
public typealias SerenaTheme = Theme

/// Semantic sizing tier for controls and chrome read via `@Environment(\.controlSize)`.
@frozen
public enum ControlSize: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case mini = 0
  case small = 1
  case regular = 2
  case large = 3
}

/// Extensible typed key for values propagated through `EnvironmentValues` during lowering.
public protocol EnvironmentKey {
  associatedtype Value: Sendable
  static var defaultValue: Value { get }
}

internal enum EnvironmentKeyID: Hashable, Sendable {
  case theme, colorScheme, isEnabled, reducedMotion, controlSize, viewportSize, safeAreaInsets
  case scenePhase, deviceClass, layoutDirection, textSelectionEnabled
  case tintColor, foregroundStyle, secondaryForegroundStyle, tertiaryForegroundStyle
  case imageScale, symbolRenderingMode, symbolVariant, symbolCatalog
  case font, semanticFont, fontDesign, fontWidth, fontFamily, fontWeight
  case isBold, isItalic, isUnderlined, isStrikethrough
  case multilineTextAlignment, lineLimit, truncationMode, minimumScaleFactor, baselineOffset
  case openURL, dismiss, submitLabel, submitAction, buttonSizing
  case buttonStyle, toggleStyle, textFieldStyle, pickerStyle, labelStyle, progressViewStyle
  case object(ObjectIdentifier)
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

/// Immutable pointer-sized box keeping large payloads out of `EnvironmentDependency`.
internal final class SendableBox<Value: Sendable>: Sendable {
  internal let value: Value
  internal init(_ value: Value) { self.value = value }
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
  case scenePhase(ScenePhase)
  case deviceClass(DeviceClass)
  case layoutDirection(LayoutDirection)
  case textSelectionEnabled(Bool)
  case tintColor(Color?)
  case foregroundStyle(SendableBox<AnyShapeStyle?>)
  case secondaryForegroundStyle(SendableBox<AnyShapeStyle?>)
  case tertiaryForegroundStyle(SendableBox<AnyShapeStyle?>)
  case imageScale(ImageScale)
  case symbolRenderingMode(SymbolRenderingMode?)
  case symbolVariant(SymbolVariant)
  case symbolCatalog(SymbolCatalog)
  case font(SendableBox<TextStyle?>)
  case semanticFont(SendableBox<Font?>)
  case fontDesign(FontDesign?)
  case fontWidth(FontWidth?)
  case fontFamily(SendableBox<String?>)
  case fontWeight(FontWeight?)
  case isBold(Bool?)
  case isItalic(Bool?)
  case isUnderlined(Bool?)
  case isStrikethrough(Bool?)
  case multilineTextAlignment(TextAlignment?)
  case lineLimit(Int?)
  case truncationMode(TruncationMode?)
  case minimumScaleFactor(Float?)
  case baselineOffset(Float?)
  case openURL(OpenURLAction)
  case dismiss(DismissAction)
  case submitLabel(SubmitLabel)
  case submitAction(SubmitAction?)
  case buttonSizing(ButtonSizing)
  case buttonStyle(AnyButtonStyle)
  case toggleStyle(AnyToggleStyle)
  case textFieldStyle(AnyTextFieldStyle)
  case pickerStyle(AnyPickerStyle)
  case labelStyle(AnyLabelStyle)
  case progressViewStyle(AnyProgressViewStyle)
  case object(typeID: ObjectIdentifier, instanceID: ObjectIdentifier?)
  case custom(CustomEnvironmentDependency)
}

/// Value-semantic, extensible environment bag propagated down the `SerenaUI` view tree during
/// `@AppActor` lowering and bound via `@TaskLocal` for `@Environment` reads.
public struct EnvironmentValues: Sendable, Equatable {
  @TaskLocal package static var current = EnvironmentValues()
  @TaskLocal internal static var activeRecorder: EnvironmentAccessRecorder?
  @TaskLocal internal static var activeWriteTracker: EnvironmentWriteTracker?

  internal final class Storage: @unchecked Sendable {
    static let `default` = Storage()

    var themeBox: ThemeBox = .light
    var colorSchemeOverride: ColorScheme?
    var isEnabled = true
    var reducedMotion = false
    var controlSize: ControlSize = .regular
    var viewportSize = SIMD2<Float>(800, 600)
    var safeAreaInsets = EdgeInsets.zero
    var scenePhase: ScenePhase = .active
    var deviceClass: DeviceClass = .currentDefault
    var layoutDirection: LayoutDirection = .leftToRight
    var textSelectionEnabled = false
    var tintColor: Color?
    var foregroundStyle: AnyShapeStyle?
    var symbols = SymbolEnvironmentState()
    var font: TextStyle?
    var semanticFont: Font?
    var fontDesign: FontDesign?
    var fontWidth: FontWidth?
    var fontFamily: String?
    var fontWeight: FontWeight?
    var isBold: Bool?
    var isItalic: Bool?
    var isUnderlined: Bool?
    var isStrikethrough: Bool?
    var multilineTextAlignment: TextAlignment?
    var lineLimit: Int?
    var truncationMode: TruncationMode?
    var minimumScaleFactor: Float?
    var baselineOffset: Float?
    var openURL: OpenURLAction = .default
    var dismiss: DismissAction = .default
    var submitLabel: SubmitLabel = .return
    var submitAction: SubmitAction?
    var buttonSizing: ButtonSizing = .automatic
    var buttonStyle: AnyButtonStyle = .automaticSingleton
    var toggleStyle: AnyToggleStyle = .automaticSingleton
    var textFieldStyle: AnyTextFieldStyle = .automaticSingleton
    var pickerStyle: AnyPickerStyle = .automaticSingleton
    var labelStyle: AnyLabelStyle = .automaticSingleton
    var progressViewStyle: AnyProgressViewStyle = .automaticSingleton
    var objects: [ObjectIdentifier: EnvironmentObjectBox] = [:]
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
      clone.scenePhase = scenePhase
      clone.deviceClass = deviceClass
      clone.layoutDirection = layoutDirection
      clone.textSelectionEnabled = textSelectionEnabled
      clone.tintColor = tintColor
      clone.foregroundStyle = foregroundStyle
      clone.symbols = symbols
      clone.font = font
      clone.semanticFont = semanticFont
      clone.fontDesign = fontDesign
      clone.fontWidth = fontWidth
      clone.fontFamily = fontFamily
      clone.fontWeight = fontWeight
      clone.isBold = isBold
      clone.isItalic = isItalic
      clone.isUnderlined = isUnderlined
      clone.isStrikethrough = isStrikethrough
      clone.multilineTextAlignment = multilineTextAlignment
      clone.lineLimit = lineLimit
      clone.truncationMode = truncationMode
      clone.minimumScaleFactor = minimumScaleFactor
      clone.baselineOffset = baselineOffset
      clone.openURL = openURL
      clone.dismiss = dismiss
      clone.submitLabel = submitLabel
      clone.submitAction = submitAction
      clone.buttonSizing = buttonSizing
      clone.buttonStyle = buttonStyle
      clone.toggleStyle = toggleStyle
      clone.textFieldStyle = textFieldStyle
      clone.pickerStyle = pickerStyle
      clone.labelStyle = labelStyle
      clone.progressViewStyle = progressViewStyle
      clone.objects = objects
      clone.custom = custom
      return clone
    }
  }

  internal var storage: Storage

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
    safeAreaInsets: EdgeInsets = .zero,
    tintColor: Color? = nil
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
    storage.tintColor = tintColor
    self.storage = storage
  }

  internal mutating func ensureUnique() -> Storage {
    if !isKnownUniquelyReferenced(&storage) {
      storage = storage.copy()
    }
    return storage
  }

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
      l.scenePhase == r.scenePhase,
      l.deviceClass == r.deviceClass,
      l.layoutDirection == r.layoutDirection,
      l.textSelectionEnabled == r.textSelectionEnabled,
      l.tintColor == r.tintColor,
      l.foregroundStyle == r.foregroundStyle,
      l.symbols == r.symbols,
      l.font == r.font,
      l.semanticFont == r.semanticFont,
      l.fontDesign == r.fontDesign,
      l.fontWidth == r.fontWidth,
      l.fontFamily == r.fontFamily,
      l.fontWeight == r.fontWeight,
      l.isBold == r.isBold,
      l.isItalic == r.isItalic,
      l.isUnderlined == r.isUnderlined,
      l.isStrikethrough == r.isStrikethrough,
      l.multilineTextAlignment == r.multilineTextAlignment,
      l.lineLimit == r.lineLimit,
      l.truncationMode == r.truncationMode,
      l.minimumScaleFactor == r.minimumScaleFactor,
      l.baselineOffset == r.baselineOffset,
      l.openURL == r.openURL,
      l.dismiss == r.dismiss,
      l.submitLabel == r.submitLabel,
      l.submitAction == r.submitAction,
      l.buttonSizing == r.buttonSizing,
      l.buttonStyle == r.buttonStyle,
      l.toggleStyle == r.toggleStyle,
      l.textFieldStyle == r.textFieldStyle,
      l.pickerStyle == r.pickerStyle,
      l.labelStyle == r.labelStyle,
      l.progressViewStyle == r.progressViewStyle,
      l.objects.count == r.objects.count,
      l.custom.count == r.custom.count
    else { return false }
    for (id, lhsBox) in l.objects {
      guard let rhsBox = r.objects[id], lhsBox.instanceID == rhsBox.instanceID else {
        return false
      }
    }
    for (id, lhsEntry) in l.custom {
      guard let rhsEntry = r.custom[id], lhsEntry.matches(rhsEntry) else { return false }
    }
    return true
  }
}

extension EnvironmentValues {
  internal static func sanitizeViewport(_ size: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(Self.sanitizeNonNegative(size.x), Self.sanitizeNonNegative(size.y))
  }

  internal static func sanitizeInsets(_ insets: EdgeInsets) -> EdgeInsets {
    EdgeInsets(
      top: Self.sanitizeNonNegative(insets.top),
      leading: Self.sanitizeNonNegative(insets.leading),
      bottom: Self.sanitizeNonNegative(insets.bottom),
      trailing: Self.sanitizeNonNegative(insets.trailing)
    )
  }

  private static func sanitizeNonNegative(_ value: Float) -> Float {
    (value.isFinite && value > 0) ? value : 0
  }
}
