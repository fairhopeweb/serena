public import Observation
private import SerenaCore
public import SerenaRuntime
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Typed key protocol for persistent preferences mirroring `EnvironmentKey`.
public protocol AppStorageKey {
  associatedtype Value: Codable & Sendable & Equatable
  static var key: String { get }
  static var defaultValue: Value { get }
}

internal final class AppStorageKeyProbe: Sendable {
  private let capturedKey = Mutex<String?>(nil)

  internal func record(key: String) {
    capturedKey.withLock { $0 = key }
  }

  internal var key: String? {
    capturedKey.withLock { $0 }
  }
}

/// Namespace of typed persistent preference entries accessed via `@AppStorage(\.entryName)`.
public struct AppStorageValues: Sendable {
  @TaskLocal internal static var activeProbe: AppStorageKeyProbe?

  public init() {}

  /// Reads or writes a typed `AppStorageKey` descriptor on `AppStorageValues`.
  public subscript<K: AppStorageKey>(key: K.Type) -> K.Value {
    get {
      Self.activeProbe?.record(key: K.key)
      return K.defaultValue
    }
    set {
      // Preserves `WritableKeyPath<AppStorageValues, Value>` ergonomics for typed keys.
    }
  }
}

private protocol AppStorageOptionalInspector {
  var isAppStorageNil: Bool { get }
}

extension Optional: AppStorageOptionalInspector {
  fileprivate var isAppStorageNil: Bool { self == nil }
}

/// Per-key `@Observable` storage cell ensuring SE-0506 `ObservedSubtree` invalidates strictly
/// views reading the mutated key with zero sibling over-invalidation.
@AppActor
@Observable
internal final class AppStorageEntryBox {
  internal var rawBytes: [UInt8]?
  internal var revision: UInt64 = 0

  internal init(rawBytes: [UInt8]?) {
    self.rawBytes = rawBytes
  }
}

/// Per-commit collector tracking providers written during `.background` lifecycle callbacks so
/// `SerenaAppHost` flushes every mutated provider without touching unrelated parallel hosts.
internal final class AppStorageWriteCollector: Sendable {
  private let providers = Mutex<[ObjectIdentifier: any AppStorageProvider]>([:])

  internal func record(_ provider: any AppStorageProvider) {
    providers.withLock { $0[ObjectIdentifier(provider)] = provider }
  }

  internal func takeProviders() -> [any AppStorageProvider] {
    providers.withLock { current in
      let values = Array(current.values)
      current.removeAll(keepingCapacity: false)
      return values
    }
  }
}

/// `@AppActor` reactive cache synchronizing all `@AppStorage` views sharing an
/// `AppStorageProvider` instance via per-key SE-0506 `Observation` cells.
@AppActor
@Observable
public final class AppStorageStore {
  @TaskLocal internal static var activeWriteCollector: AppStorageWriteCollector?

  private final class WeakProviderEntry {
    weak var provider: (any AppStorageProvider)?
    let store: AppStorageStore

    init(provider: any AppStorageProvider, store: AppStorageStore) {
      self.provider = provider
      self.store = store
    }
  }

  private static let sweepThreshold = 64
  private static var registry: [ObjectIdentifier: WeakProviderEntry] = [:]

  @ObservationIgnored private weak var provider: (any AppStorageProvider)?
  @ObservationIgnored private var boxesByKey: [String: AppStorageEntryBox] = [:]

  public init(provider: any AppStorageProvider) {
    self.provider = provider
  }

  /// Returns the shared `@AppActor` `AppStorageStore` bound to `provider` (keyed weakly by
  /// `ObjectIdentifier(provider)` so deallocated providers are automatically swept).
  public static func shared(for provider: any AppStorageProvider) -> AppStorageStore {
    let id = ObjectIdentifier(provider)
    if let existing = registry[id], let live = existing.provider, live === provider {
      return existing.store
    }
    if registry.count >= sweepThreshold {
      registry = registry.filter { $0.value.provider != nil }
    }
    let created = AppStorageStore(provider: provider)
    registry[id] = WeakProviderEntry(provider: provider, store: created)
    return created
  }

  /// Reads and decodes the persisted value for `key`, registering fine-grained SE-0506 tracking
  /// on `key`'s dedicated `AppStorageEntryBox` and returning `defaultValue` on absence or decode
  /// failure without mutating sibling keys.
  public func value<Value: Codable & Sendable & Equatable>(
    forKey key: String,
    default defaultValue: Value,
    provider explicitProvider: (any AppStorageProvider)? = nil
  ) -> Value {
    let activeProvider = explicitProvider ?? provider
    let box = entryBox(forKey: key, provider: activeProvider)
    guard let rawBytes = box.rawBytes else {
      return defaultValue
    }
    do {
      return try JSONDecoder().decode(Value.self, from: Data(rawBytes))
    } catch {
      SerenaLogging.logWarning(
        component: "appstorage",
        "Failed to decode @AppStorage key; returning default value",
        metadata: [
          "key": key,
          "type": "\(Value.self)",
          "error": "\(error)",
        ]
      )
      return defaultValue
    }
  }

  /// Encodes `newValue`, persists it to the backing `AppStorageProvider`, and notifies all
  /// `ObservedSubtree` observers tracking `key`.
  public func setValue<Value: Codable & Sendable & Equatable>(
    _ newValue: Value,
    forKey key: String,
    default defaultValue: Value,
    provider explicitProvider: (any AppStorageProvider)? = nil
  ) {
    guard AppStorageValidation.isValidKey(key) else {
      SerenaLogging.logWarning(
        component: "appstorage",
        "Ignored write to invalid @AppStorage key",
        metadata: ["key": key]
      )
      return
    }
    let activeProvider = explicitProvider ?? provider
    let encodedBytes: [UInt8]?
    if Self.isNilOptional(newValue) && Self.isNilOptional(defaultValue) {
      encodedBytes = nil
    } else {
      do {
        encodedBytes = Array(try JSONEncoder().encode(newValue))
      } catch {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Failed to encode @AppStorage value",
          metadata: [
            "key": key,
            "type": "\(Value.self)",
            "error": "\(error)",
          ]
        )
        return
      }
    }

    if let activeProvider {
      do {
        try activeProvider.saveRaw(encodedBytes, forKey: key)
      } catch {
        SerenaLogging.logWarning(
          component: "appstorage",
          "Failed to persist @AppStorage key",
          metadata: ["key": key, "error": "\(error)"]
        )
        return
      }
      Self.activeWriteCollector?.record(activeProvider)
    }

    let box = entryBox(forKey: key, provider: activeProvider)
    if box.rawBytes != encodedBytes {
      box.rawBytes = encodedBytes
      box.revision &+= 1
    }
  }

  /// Reloads `key` from the underlying `AppStorageProvider` and notifies observers if changed.
  public func reload(forKey key: String) {
    guard let activeProvider = provider, let box = boxesByKey[key] else { return }
    let latest = activeProvider.loadRaw(forKey: key)
    if box.rawBytes != latest {
      box.rawBytes = latest
      box.revision &+= 1
    }
  }

  /// Clears all entries in the underlying `AppStorageProvider` and resets cached boxes.
  public func removeAll() throws {
    if let activeProvider = provider {
      try activeProvider.removeAll()
      Self.activeWriteCollector?.record(activeProvider)
    }
    for box in boxesByKey.values where box.rawBytes != nil {
      box.rawBytes = nil
      box.revision &+= 1
    }
  }

  private func entryBox(
    forKey key: String,
    provider activeProvider: (any AppStorageProvider)?
  ) -> AppStorageEntryBox {
    if let existing = boxesByKey[key] {
      return existing
    }
    let initialBytes = activeProvider?.loadRaw(forKey: key)
    let created = AppStorageEntryBox(rawBytes: initialBytes)
    boxesByKey[key] = created
    return created
  }

  private static func isNilOptional<T>(_ value: T) -> Bool {
    (value as? any AppStorageOptionalInspector)?.isAppStorageNil ?? false
  }
}

/// Declarative property wrapper persisting reactive preferences via
/// `@Environment(\.appStorageProvider)` (or an explicit `AppStorageProvider`) with fine-grained
/// SE-0506 `ObservedSubtree` invalidation.
@propertyWrapper
public struct AppStorage<Value: Codable & Sendable & Equatable>: Sendable {
  public let key: String
  public let defaultValue: Value
  private let explicitStore: (any AppStorageProvider)?

  /// Creates a string-keyed persistent preference with an explicit default value.
  public init(
    wrappedValue: Value,
    _ key: String,
    store: (any AppStorageProvider)? = nil
  ) {
    self.key = key
    self.defaultValue = wrappedValue
    self.explicitStore = store
  }

  /// Creates a string-keyed optional persistent preference defaulting to `nil`.
  public init(
    _ key: String,
    store: (any AppStorageProvider)? = nil
  ) where Value: ExpressibleByNilLiteral {
    self.key = key
    self.defaultValue = nil
    self.explicitStore = store
  }

  /// Creates a strongly typed persistent preference from an `AppStorageKey` type.
  public init<K: AppStorageKey>(
    _ keyType: K.Type,
    store: (any AppStorageProvider)? = nil
  ) where K.Value == Value {
    self.key = K.key
    self.defaultValue = K.defaultValue
    self.explicitStore = store
  }

  /// Creates a strongly typed persistent preference from an `AppStorageValues` key path.
  public init(
    _ keyPath: any KeyPath<AppStorageValues, Value> & Sendable,
    store: (any AppStorageProvider)? = nil
  ) {
    let probe = AppStorageKeyProbe()
    let resolvedDefault = AppStorageValues.$activeProbe.withValue(probe) {
      AppStorageValues()[keyPath: keyPath]
    }
    guard let resolvedKey = probe.key else {
      preconditionFailure(
        "AppStorageValues key path must access storage via self[SomeAppStorageKey.self]."
      )
    }
    self.key = resolvedKey
    self.defaultValue = resolvedDefault
    self.explicitStore = store
  }

  /// Current preference value read and mutated on `@AppActor`.
  @AppActor
  public var wrappedValue: Value {
    get {
      let provider = resolveProvider()
      let store = AppStorageStore.shared(for: provider)
      return store.value(forKey: key, default: defaultValue, provider: provider)
    }
    nonmutating set {
      let provider = resolveProvider()
      let store = AppStorageStore.shared(for: provider)
      store.setValue(newValue, forKey: key, default: defaultValue, provider: provider)
    }
  }

  /// Two-way `Binding<Value>` projection (`$setting`) suitable for `Toggle`, `Slider`, `Picker`,
  /// and `TextField`.
  @AppActor
  public var projectedValue: Binding<Value> {
    let provider = resolveProvider()
    let store = AppStorageStore.shared(for: provider)
    let storageKey = key
    let fallback = defaultValue
    return Binding(
      get: { store.value(forKey: storageKey, default: fallback, provider: provider) },
      set: { store.setValue($0, forKey: storageKey, default: fallback, provider: provider) }
    )
  }

  private func resolveProvider() -> any AppStorageProvider {
    explicitStore ?? EnvironmentValues.current.appStorageProvider
  }
}
