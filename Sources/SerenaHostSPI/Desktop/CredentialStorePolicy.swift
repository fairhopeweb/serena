/// Options for the macOS Keychain. Other platforms use their native credential storage rules.
public struct CredentialStorePolicy: Sendable, Equatable {
  /// Protection class for items in the data protection Keychain.
  public enum Accessibility: Sendable, Equatable {
    case afterFirstUnlockThisDeviceOnly
    case whenUnlockedThisDeviceOnly
  }

  public var accessibility: Accessibility
  /// Set to true only when the application can present system authentication UI.
  public var allowUserInteraction: Bool
  /// Requires an appropriately signed application. The login Keychain is used by default.
  public var useDataProtectionKeychain: Bool

  public init(
    accessibility: Accessibility = .afterFirstUnlockThisDeviceOnly,
    allowUserInteraction: Bool = false,
    useDataProtectionKeychain: Bool = false
  ) {
    self.accessibility = accessibility
    self.allowUserInteraction = allowUserInteraction
    self.useDataProtectionKeychain = useDataProtectionKeychain
  }
}
