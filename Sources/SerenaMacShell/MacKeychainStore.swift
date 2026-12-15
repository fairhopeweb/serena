#if os(macOS)
  private import Security
  package import SerenaHostSPI

  #if canImport(FoundationEssentials)
    private import FoundationEssentials
  #else
    private import Foundation
  #endif

  /// Generic passwords in the macOS login or data protection Keychain.
  @safe
  package final class MacKeychainStore: SecureCredentialStore, Sendable {
    private static let maxSecretBytes: Int = 1_048_576
    internal let policy: CredentialStorePolicy
    private let interaction: MacKeychainInteraction?

    package convenience init(
      accessibility: CredentialStorePolicy.Accessibility = .afterFirstUnlockThisDeviceOnly,
      allowUserInteraction: Bool = false,
      useDataProtectionKeychain: Bool = false
    ) {
      self.init(
        policy: .init(
          accessibility: accessibility,
          allowUserInteraction: allowUserInteraction,
          useDataProtectionKeychain: useDataProtectionKeychain
        ), interaction: .system)
    }

    internal init(policy: CredentialStorePolicy, interaction: MacKeychainInteraction?) {
      self.policy = policy
      self.interaction = interaction
    }

    private func withItem<T: Sendable>(
      service: String, account: String,
      _ operation: ([String: Any]) throws(CredentialStoreError) -> T
    ) throws(CredentialStoreError) -> T {
      guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
        throw .invalidIdentifier
      }
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ]
      if policy.useDataProtectionKeychain {
        query[kSecUseDataProtectionKeychain as String] = true
        if !policy.allowUserInteraction {
          query[kSecUseAuthenticationUI as String] =
            try MacKeychainInteraction.authenticationUIFail()
        }
      }
      return try MacKeychainInteraction.perform(
        suppress: !policy.allowUserInteraction,
        using: interaction
      ) { () throws(CredentialStoreError) in
        try operation(query)
      }
    }

    @concurrent
    package func setSecret(
      _ secret: [UInt8],
      service: String,
      account: String
    ) async throws(CredentialStoreError) {
      guard secret.count <= Self.maxSecretBytes else {
        throw .platformFailure("Secret exceeds 1 MiB size cap")
      }
      try withItem(service: service, account: account) { query throws(CredentialStoreError) in
        var attributes: [String: Any] = [kSecValueData as String: Data(secret)]
        if policy.useDataProtectionKeychain {
          attributes[kSecAttrAccessible as String] =
            policy.accessibility == .afterFirstUnlockThisDeviceOnly
            ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let add = query.merging(attributes) { _, value in value }
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
          status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        try Self.checkStatus(status)
      }
    }

    @concurrent
    package func getSecret(
      service: String,
      account: String
    ) async throws(CredentialStoreError) -> [UInt8]? {
      try withItem(service: service, account: account) { item throws(CredentialStoreError) in
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = unsafe SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try Self.checkStatus(status)
        guard let data = result as? Data, data.count <= Self.maxSecretBytes else {
          throw .platformFailure("macOS Keychain returned unexpected item payload")
        }
        return Array(data)
      }
    }

    @concurrent
    package func deleteSecret(
      service: String,
      account: String
    ) async throws(CredentialStoreError) {
      try withItem(service: service, account: account) { query throws(CredentialStoreError) in
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try Self.checkStatus(status) }
      }
    }

    private static func checkStatus(_ status: OSStatus) throws(CredentialStoreError) {
      if status == errSecSuccess { return }
      if status == errSecItemNotFound { throw .notFound }
      if status == errSecAuthFailed || status == errSecUserCanceled
        || status == errSecInteractionNotAllowed
      {
        throw .authenticationFailed
      }
      throw .platformFailure("macOS Security.framework keychain call failed (OSStatus \(status))")
    }
  }
#endif
