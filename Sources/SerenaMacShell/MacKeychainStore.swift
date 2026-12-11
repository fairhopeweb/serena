#if os(macOS)
  private import Security
  private import SerenaCore
  package import SerenaHostSPI

  #if canImport(FoundationEssentials)
    private import FoundationEssentials
  #else
    private import Foundation
  #endif

  /// Pure-Swift macOS `Security.framework` generic-password Keychain credential store.
  @safe
  package final class MacKeychainStore: SecureCredentialStore, Sendable {
    private static let maxSecretBytes: Int = 1_048_576

    package init() {}

    package func setSecret(
      _ secret: [UInt8],
      service: String,
      account: String
    ) async throws(CredentialStoreError) {
      guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
        throw .invalidIdentifier
      }
      guard secret.count <= Self.maxSecretBytes else {
        throw .invalidIdentifier
      }
      let data = Data(secret)
      let baseQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ]
      var addQuery = baseQuery
      addQuery[kSecValueData as String] = data

      var status = SecItemAdd(addQuery as CFDictionary, nil)
      if status == errSecDuplicateItem {
        let updateAttrs: [String: Any] = [kSecValueData as String: data]
        status = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
      }
      try Self.checkStatus(status)
    }

    package func getSecret(
      service: String,
      account: String
    ) async throws(CredentialStoreError) -> [UInt8]? {
      guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
        throw .invalidIdentifier
      }
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
      ]
      var result: CFTypeRef?
      let status = unsafe SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound {
        return nil
      }
      try Self.checkStatus(status)
      guard let data = result as? Data, data.count <= Self.maxSecretBytes else {
        throw .platformFailure("macOS Keychain returned unexpected item payload")
      }
      return Array(data)
    }

    package func deleteSecret(
      service: String,
      account: String
    ) async throws(CredentialStoreError) {
      guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
        throw .invalidIdentifier
      }
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ]
      let status = SecItemDelete(query as CFDictionary)
      if status == errSecItemNotFound {
        return
      }
      try Self.checkStatus(status)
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
