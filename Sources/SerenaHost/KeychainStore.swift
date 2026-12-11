private import SerenaCore
package import SerenaHostSPI
private import Synchronization

/// Honest `SecureCredentialStore` for platforms without a native OS credential store.
package struct UnsupportedCredentialStore: SecureCredentialStore, Sendable {
  package let reason: String

  package init(reason: String = "Secure credential storage is not supported on this platform") {
    self.reason = reason
  }

  package func setSecret(
    _: [UInt8],
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) {
    throw .unavailable(reason)
  }

  package func getSecret(
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    throw .unavailable(reason)
  }

  package func deleteSecret(
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) {
    throw .unavailable(reason)
  }
}

/// Deterministic in-memory `SecureCredentialStore` that securely wipes every overwritten, deleted,
/// or deallocated secret buffer via `ProcessMetrics.secureZero`.
package final class InMemoryCredentialStore: SecureCredentialStore, Sendable {
  private struct Key: Hashable, Sendable {
    let service: String
    let account: String
  }

  private struct Storage: Sendable {
    var entries: [Key: [UInt8]] = [:]
    var zeroedByteCount: Int = 0
  }

  private let storage = Mutex(Storage())

  package init() {}

  deinit {
    removeAll()
  }

  /// Number of stored credentials currently held in memory.
  package var count: Int {
    storage.withLock { $0.entries.count }
  }

  /// Cumulative number of secret bytes explicitly wiped via `ProcessMetrics.secureZero`.
  package var zeroedByteCount: Int {
    storage.withLock { $0.zeroedByteCount }
  }

  package func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let key = Key(service: service, account: account)
    storage.withLock { current in
      if var old = current.entries.removeValue(forKey: key) {
        let len = old.count
        ProcessMetrics.secureZero(&old)
        current.zeroedByteCount += len
      }
      current.entries[key] = secret
    }
  }

  package func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let key = Key(service: service, account: account)
    return storage.withLock { $0.entries[key] }
  }

  package func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let key = Key(service: service, account: account)
    storage.withLock { current in
      if var old = current.entries.removeValue(forKey: key) {
        let len = old.count
        ProcessMetrics.secureZero(&old)
        current.zeroedByteCount += len
      }
    }
  }

  /// Securely zeroes and removes every credential held in memory.
  package func removeAll() {
    storage.withLock { current in
      let keys = Array(current.entries.keys)
      for key in keys {
        if var old = current.entries.removeValue(forKey: key) {
          let len = old.count
          ProcessMetrics.secureZero(&old)
          current.zeroedByteCount += len
        }
      }
    }
  }
}
