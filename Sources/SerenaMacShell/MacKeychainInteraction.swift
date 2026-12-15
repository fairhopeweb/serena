#if os(macOS)
  private import Darwin
  private import Security
  internal import SerenaHostSPI
  private import Synchronization

  /// Security's login Keychain interaction switch is shared across stores. There must be
  /// no suspension, including between reading the switch and restoring it after a failure.
  @safe
  internal struct MacKeychainInteraction: Sendable {
    private static let lock = Mutex(())
    let read: @Sendable () -> Bool?
    let write: @Sendable (Bool) -> Bool

    // Darwin defines RTLD_DEFAULT as ((void *)-2). Boolean in SecKeychain.h is one byte.
    private typealias Get = @convention(c) (UnsafeMutablePointer<UInt8>) -> Int32
    private typealias Set = @convention(c) (UInt8) -> Int32

    static let system: Self? = {
      let scope = unsafe UnsafeMutableRawPointer(bitPattern: -2)
      guard let get = unsafe dlsym(scope, "SecKeychainGetUserInteractionAllowed"),
        let set = unsafe dlsym(scope, "SecKeychainSetUserInteractionAllowed")
      else { return nil }
      let read = unsafe unsafeBitCast(get, to: Get.self)
      let write = unsafe unsafeBitCast(set, to: Set.self)
      return Self {
        var value: UInt8 = 0
        return unsafe read(&value) == errSecSuccess ? value != 0 : nil
      } write: { enabled in
        write(enabled ? 1 : 0) == errSecSuccess
      }
    }()

    /// The exported CFString constant is available as a data symbol on macOS.
    static func authenticationUIFail() throws(CredentialStoreError) -> String {
      let scope = unsafe UnsafeMutableRawPointer(bitPattern: -2)
      guard let symbol = unsafe dlsym(scope, "kSecUseAuthenticationUIFail"),
        let value = unsafe symbol.load(as: Unmanaged<CFString>?.self)
      else { throw .unavailable("Cannot disable Keychain authentication UI") }
      return unsafe value.takeUnretainedValue() as String
    }

    static func perform<T: Sendable>(
      suppress: Bool, using controls: Self?,
      _ operation: () throws(CredentialStoreError) -> T
    ) throws(CredentialStoreError) -> T {
      try lock.withLock { _ throws(CredentialStoreError) in
        guard suppress else { return try operation() }
        guard let controls, let previous = controls.read() else {
          throw .unavailable("Cannot query Keychain interaction policy")
        }
        guard previous else { return try operation() }
        var restored = false
        let result: Result<T, CredentialStoreError> = Result { () throws(CredentialStoreError) in
          defer { restored = controls.write(previous) }
          guard controls.write(false), controls.read() == false else {
            throw .unavailable("Cannot suppress Keychain interaction")
          }
          return try operation()
        }
        guard restored else { throw .platformFailure("Cannot restore Keychain interaction") }
        return try result.get()
      }
    }
  }
#endif
