private import Synchronization

/// Structured persistence error thrown by `AppStorageProvider` implementations.
public enum AppStorageError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidKey(String)
  case invalidPath(String)
  case storageLimitExceeded(bytes: Int, limit: Int)
  case ioFailure(operation: String, path: String, reason: String)

  public var description: String {
    switch self {
    case .invalidKey(let key):
      return "Invalid AppStorage key '\(key)' (empty, contains NUL, or exceeds 256 UTF-8 bytes)."
    case .invalidPath(let path):
      return "Invalid AppStorage file path '\(path)' (empty or contains embedded NUL byte)."
    case .storageLimitExceeded(let bytes, let limit):
      return "AppStorage payload (\(bytes) bytes) exceeds maximum limit of \(limit) bytes."
    case .ioFailure(let operation, let path, let reason):
      return "AppStorage \(operation) failed at '\(path)': \(reason)"
    }
  }
}

/// Key and path validation helpers shared by `AppStorageProvider` and `@AppStorage`.
internal enum AppStorageValidation {
  internal static let maxKeyLengthBytes = 256
  internal static let maxFileBytes = 8 * 1_024 * 1_024

  internal static func isValidKey(_ key: String) -> Bool {
    !key.isEmpty && key.utf8.count <= maxKeyLengthBytes && !key.utf8.contains(0)
  }

  internal static func validateKey(_ key: String) throws {
    guard isValidKey(key) else {
      throw AppStorageError.invalidKey(key)
    }
  }

  internal static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }
}

/// Pure-Swift cross-platform preference persistence backend consumed by `@AppStorage`.
public protocol AppStorageProvider: AnyObject, Sendable {
  /// Returns previously persisted raw bytes for `key`, or `nil` if absent.
  func loadRaw(forKey key: String) -> [UInt8]?

  /// Persists `bytes` for `key`, or removes the key when `bytes` is `nil`.
  func saveRaw(_ bytes: [UInt8]?, forKey key: String) throws

  /// Removes every persisted key from this store.
  func removeAll() throws

  /// Flushes any buffered or debounced writes durably to backing storage.
  func flush() throws
}

extension AppStorageProvider {
  public func flush() throws {}
}

/// Deterministic in-memory `AppStorageProvider` used automatically by `SerenaAppHost` and
/// `HeadlessSession` so unit tests never touch user home directories.
public final class MemoryAppStorageProvider: AppStorageProvider, Sendable {
  private struct Storage: Sendable {
    var entries: [String: [UInt8]]
    var flushCount: Int = 0
  }

  private let storage: Mutex<Storage>

  public init(initial: [String: [UInt8]] = [:]) {
    var valid: [String: [UInt8]] = [:]
    valid.reserveCapacity(initial.count)
    for (key, value) in initial where AppStorageValidation.isValidKey(key) {
      valid[key] = value
    }
    self.storage = Mutex(Storage(entries: valid))
  }

  /// Sorted list of all keys currently present in memory.
  public var allKeys: [String] {
    storage.withLock { Array($0.entries.keys).sorted() }
  }

  /// Number of times `flush()` has been called on this provider.
  public var flushCount: Int {
    storage.withLock { $0.flushCount }
  }

  /// Point-in-time snapshot of all stored key/byte entries.
  public func snapshot() -> [String: [UInt8]] {
    storage.withLock { $0.entries }
  }

  public func loadRaw(forKey key: String) -> [UInt8]? {
    guard AppStorageValidation.isValidKey(key) else { return nil }
    return storage.withLock { $0.entries[key] }
  }

  public func saveRaw(_ bytes: [UInt8]?, forKey key: String) throws {
    try AppStorageValidation.validateKey(key)
    storage.withLock { current in
      if let bytes {
        current.entries[key] = bytes
      } else {
        current.entries.removeValue(forKey: key)
      }
    }
  }

  public func removeAll() throws {
    storage.withLock { $0.entries.removeAll(keepingCapacity: false) }
  }

  public func flush() throws {
    storage.withLock { $0.flushCount &+= 1 }
  }
}
