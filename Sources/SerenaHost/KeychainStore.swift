private import SerenaCore
private import Subprocess
private import Synchronization

/// Structured errors emitted by `SecureCredentialStore` implementations.
public enum CredentialStoreError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidIdentifier
  case notFound
  case authenticationFailed
  case unavailable(String)
  case platformFailure(String)

  public var description: String {
    switch self {
    case .invalidIdentifier:
      return "Credential service and account identifiers must be non-empty without NUL bytes"
    case .notFound:
      return "Credential was not found"
    case .authenticationFailed:
      return "OS keychain authentication failed or was cancelled"
    case .unavailable(let detail):
      return "Secure credential store unavailable: \(detail)"
    case .platformFailure(let detail):
      return "Secure credential store failure: \(detail)"
    }
  }
}

/// Cross-platform OS credential storage abstraction (macOS Keychain, Linux Secret Service via
/// `secret-tool`, and zeroizing in-memory store for tests/headless runs).
public protocol SecureCredentialStore: Sendable {
  func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError)

  func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]?

  func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError)
}

extension SecureCredentialStore {
  /// Validates `service` and `account` identifiers.
  package static func isValidIdentifier(_ value: String) -> Bool {
    !value.isEmpty
      && !value.utf8.contains(0)
      && value.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
  }

  /// Stores a UTF-8 password string, securely wiping temporary staging bytes afterward.
  public func setPassword(
    _ password: String,
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    var bytes = Array(password.utf8)
    defer { ProcessMetrics.secureZero(&bytes) }
    try await setSecret(bytes, service: service, account: account)
  }

  /// Reads a UTF-8 password string (`nil` if absent), wiping the retrieved raw buffer afterward.
  public func getPassword(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> String? {
    guard var bytes = try await getSecret(service: service, account: account) else { return nil }
    defer { ProcessMetrics.secureZero(&bytes) }
    return String(decoding: bytes, as: UTF8.self)
  }
}

/// Factory creating the default platform-appropriate `SecureCredentialStore`.
public enum SecureCredentialStoreFactory {
  public static func makeDefault() -> any SecureCredentialStore {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacKeychainStore()
    #elseif os(Linux)
      return LinuxSecretStore()
    #else
      return UnsupportedCredentialStore()
    #endif
  }
}

/// Honest `SecureCredentialStore` for platforms without a native OS credential store.
public struct UnsupportedCredentialStore: SecureCredentialStore, Sendable {
  public let reason: String

  public init(reason: String = "Secure credential storage is not supported on this platform") {
    self.reason = reason
  }

  public func setSecret(
    _: [UInt8],
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) {
    throw .unavailable(reason)
  }

  public func getSecret(
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    throw .unavailable(reason)
  }

  public func deleteSecret(
    service _: String,
    account _: String
  ) async throws(CredentialStoreError) {
    throw .unavailable(reason)
  }
}

/// macOS `Security.framework` generic-password Keychain store backed by `MacShellBridge`.
public final class MacKeychainStore: SecureCredentialStore, Sendable {
  public init() {}

  public func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let status = MacShellBridge.keychainSet(service: service, account: account, secret: secret)
    try Self.checkStatus(status)
  }

  public func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let (status, bytes) = MacShellBridge.keychainGet(service: service, account: account)
    if status == .notFound { return nil }
    try Self.checkStatus(status)
    return bytes
  }

  public func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let status = MacShellBridge.keychainDelete(service: service, account: account)
    if status == .notFound { return }
    try Self.checkStatus(status)
  }

  private static func checkStatus(_ status: MacKeychainStatus) throws(CredentialStoreError) {
    switch status {
    case .ok: return
    case .notFound: throw .notFound
    case .invalidArgs: throw .invalidIdentifier
    case .authFailed: throw .authenticationFailed
    case .error: throw .platformFailure("macOS Security.framework keychain call failed")
    }
  }
}

/// Linux Secret Service credential store backed by `Subprocess` invoking `secret-tool`, streaming
/// secrets exclusively via stdin so credentials never appear in argv / `/proc/<pid>/cmdline`.
public final class LinuxSecretStore: SecureCredentialStore, Sendable {
  public static let maxSecretBytes: Int = 1_048_576

  public init() {}

  public static func buildStoreArguments(service: String, account: String) -> [String] {
    ["store", "--label=\(service):\(account)", "--", "service", service, "account", account]
  }

  public static func buildLookupArguments(service: String, account: String) -> [String] {
    ["lookup", "--", "service", service, "account", account]
  }

  public static func buildClearArguments(service: String, account: String) -> [String] {
    ["clear", "--", "service", service, "account", account]
  }

  public func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    guard secret.count <= Self.maxSecretBytes else {
      throw .platformFailure("Secret exceeds 1 MiB size cap")
    }
    let args = Self.buildStoreArguments(service: service, account: account)
    do {
      let result = try await Subprocess.run(
        Executable.name("secret-tool"),
        arguments: Arguments(args),
        input: .inputWriter,
        output: .discarded,
        error: .string(limit: 16_384)
      ) { execution in
        if !secret.isEmpty {
          _ = try await execution.standardInputWriter.write(secret)
        }
        try? await execution.standardInputWriter.finish()
      }
      guard result.terminationStatus.isSuccess else {
        throw CredentialStoreError.platformFailure(result.standardError.trimmingASCIIWhitespace())
      }
    } catch let err as CredentialStoreError {
      throw err
    } catch {
      throw .unavailable("secret-tool unavailable: \(error)")
    }
  }

  public func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let args = Self.buildLookupArguments(service: service, account: account)
    do {
      let result = try await Subprocess.run(
        Executable.name("secret-tool"),
        arguments: Arguments(args),
        output: .bytes(limit: Self.maxSecretBytes),
        error: .string(limit: 16_384)
      )
      guard result.terminationStatus.isSuccess else {
        return nil
      }
      return Array(result.standardOutput)
    } catch {
      throw .unavailable("secret-tool unavailable: \(error)")
    }
  }

  public func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let args = Self.buildClearArguments(service: service, account: account)
    do {
      let result = try await Subprocess.run(
        Executable.name("secret-tool"),
        arguments: Arguments(args),
        output: .discarded,
        error: .string(limit: 16_384)
      )
      guard result.terminationStatus.isSuccess else {
        throw CredentialStoreError.platformFailure(result.standardError.trimmingASCIIWhitespace())
      }
    } catch let err as CredentialStoreError {
      throw err
    } catch {
      throw .unavailable("secret-tool unavailable: \(error)")
    }
  }
}

/// Deterministic in-memory `SecureCredentialStore` that securely wipes every overwritten, deleted,
/// or deallocated secret buffer via `ProcessMetrics.secureZero`.
public final class InMemoryCredentialStore: SecureCredentialStore, Sendable {
  private struct Key: Hashable, Sendable {
    let service: String
    let account: String
  }

  private struct Storage: Sendable {
    var entries: [Key: [UInt8]] = [:]
    var zeroedByteCount: Int = 0
  }

  private let storage = Mutex(Storage())

  public init() {}

  deinit {
    removeAll()
  }

  /// Number of stored credentials currently held in memory.
  public var count: Int {
    storage.withLock { $0.entries.count }
  }

  /// Cumulative number of secret bytes explicitly wiped via `ProcessMetrics.secureZero`.
  public var zeroedByteCount: Int {
    storage.withLock { $0.zeroedByteCount }
  }

  public func setSecret(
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

  public func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    let key = Key(service: service, account: account)
    return storage.withLock { $0.entries[key] }
  }

  public func deleteSecret(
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
  public func removeAll() {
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
