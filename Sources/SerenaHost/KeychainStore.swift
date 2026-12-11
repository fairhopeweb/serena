private import SerenaCore
public import SerenaHostSPI
private import Subprocess
private import Synchronization

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `SecureCredentialStore`.
public enum SecureCredentialStoreFactory {
  public static func makeDefault() -> any SecureCredentialStore {
    #if os(macOS)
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
