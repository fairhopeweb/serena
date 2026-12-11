private import SerenaCore
internal import SerenaHost
public import SerenaHostSPI
private import Subprocess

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
