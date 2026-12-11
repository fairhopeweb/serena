private import SerenaCore
public import SerenaHostSPI
private import Subprocess
private import Synchronization

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `OSNotificationDriver`.
public enum OSNotificationDriverFactory {
  public static func makeDefault() -> any OSNotificationDriver {
    #if os(macOS)
      return MacOSNotificationDriver()
    #elseif os(Linux)
      return LinuxOSNotificationDriver()
    #else
      return UnsupportedOSNotificationDriver()
    #endif
  }
}

/// Honest `OSNotificationDriver` for platforms without a native notification implementation.
public struct UnsupportedOSNotificationDriver: OSNotificationDriver, Sendable {
  public init() {}
  public func post(
    _: OSNotificationSpec,
    wake _: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus { .unsupported }
  public func drainResponses() -> [OSNotificationResponse] { [] }
  public func shutdown() {}
}

/// Deterministic mock `OSNotificationDriver` for headless tests across all platforms.
public final class MockOSNotificationDriver: OSNotificationDriver, Sendable {
  private struct Storage: Sendable {
    var posted: [OSNotificationSpec] = []
    var responses: [OSNotificationResponse] = []
    var deliveryStatus: OSNotificationDeliveryStatus
    var wake: (@Sendable () -> Void)?
    var shutdownCount: Int = 0
  }

  private let storage: Mutex<Storage>

  public init(deliveryStatus: OSNotificationDeliveryStatus = .delivered) {
    self.storage = Mutex(Storage(deliveryStatus: deliveryStatus))
  }

  public var postedNotifications: [OSNotificationSpec] { storage.withLock { $0.posted } }
  public var shutdownCount: Int { storage.withLock { $0.shutdownCount } }

  public func setDeliveryStatus(_ status: OSNotificationDeliveryStatus) {
    storage.withLock { $0.deliveryStatus = status }
  }

  public func simulateResponse(_ response: OSNotificationResponse) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.responses.append(response)
      return current.wake
    }
    wake?()
  }

  public func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus {
    guard !spec.id.isEmpty && !spec.title.isEmpty else {
      return .failed("Notification id and title must be non-empty")
    }
    return storage.withLock { current in
      if let wake { current.wake = wake }
      current.posted.append(spec)
      return current.deliveryStatus
    }
  }

  public func drainResponses() -> [OSNotificationResponse] {
    storage.withLock { current in
      guard !current.responses.isEmpty else { return [] }
      var drained: [OSNotificationResponse] = []
      swap(&drained, &current.responses)
      return drained
    }
  }

  public func shutdown() {
    storage.withLock { current in
      current.wake = nil
      current.responses.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

/// Linux desktop notification driver using `Subprocess` to invoke `notify-send` cleanly with
/// direct argv arrays (zero shell invocation / zero shell injection).
public final class LinuxOSNotificationDriver: OSNotificationDriver, Sendable {
  public let appName: String
  private let responses = Mutex<[OSNotificationResponse]>([])

  public init(appName: String = "Serena") {
    self.appName = Self.sanitizeAppName(appName)
  }

  /// Strips NUL/control characters from an application name, defaulting to `"Serena"` if empty.
  public static func sanitizeAppName(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let trimmed = String(String.UnicodeScalarView(filtered)).trimmingASCIIWhitespace()
    return trimmed.isEmpty ? "Serena" : trimmed
  }

  /// Builds argv arguments for `notify-send` with `--` termination before positional summary/body.
  public static func buildNotifySendArguments(
    _ spec: OSNotificationSpec,
    appName: String = "Serena"
  ) -> [String] {
    var args = ["--app-name=\(sanitizeAppName(appName))"]
    for action in spec.actions where !action.id.isEmpty && !action.title.isEmpty {
      let cleanID = action.id.replacingControlAndEquals()
      let cleanTitle = action.title.replacingControlChars()
      if !cleanID.isEmpty && !cleanTitle.isEmpty {
        args.append("--action=\(cleanID)=\(cleanTitle)")
      }
    }
    args.append("--")
    args.append(spec.title.replacingControlChars())
    let combinedBody: String
    if let sub = spec.subtitle, !sub.isEmpty {
      combinedBody = spec.body.isEmpty ? sub : "\(sub)\n\(spec.body)"
    } else {
      combinedBody = spec.body
    }
    if !combinedBody.isEmpty {
      args.append(combinedBody.replacingControlChars())
    }
    return args
  }

  package func recordActionResponse(
    notificationID: String,
    actionID: String,
    wake: (@Sendable () -> Void)?
  ) {
    let trimmed = actionID.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    responses.withLock {
      $0.append(OSNotificationResponse(notificationID: notificationID, actionID: trimmed))
    }
    wake?()
  }

  public func post(
    _ spec: OSNotificationSpec,
    wake: (@Sendable () -> Void)?
  ) async -> OSNotificationDeliveryStatus {
    guard !spec.id.isEmpty && !spec.title.isEmpty else {
      return .failed("Notification id and title must be non-empty")
    }
    let args = Self.buildNotifySendArguments(spec, appName: appName)
    do {
      let result = try await Subprocess.run(
        Executable.name("notify-send"),
        arguments: Arguments(args),
        output: .string(limit: 65_536),
        error: .string(limit: 65_536)
      )
      guard result.terminationStatus.isSuccess else {
        return .failed(result.standardError.trimmingASCIIWhitespace())
      }
      recordActionResponse(
        notificationID: spec.id,
        actionID: result.standardOutput,
        wake: wake
      )
      return .delivered
    } catch {
      return .unsupported
    }
  }

  public func drainResponses() -> [OSNotificationResponse] {
    responses.withLock { current in
      guard !current.isEmpty else { return [] }
      var drained: [OSNotificationResponse] = []
      swap(&drained, &current)
      return drained
    }
  }

  public func shutdown() {
    responses.withLock { $0.removeAll(keepingCapacity: false) }
  }
}

/// High-level cross-platform OS notification coordinator.
public final class OSNotificationCenter: Sendable {
  private struct Storage: Sendable {
    var responseHandler: (@Sendable (OSNotificationResponse) -> Void)?
    var wakeHandler: (@Sendable () -> Void)?
    var isShutDown: Bool = false
  }

  public let driver: any OSNotificationDriver
  private let storage = Mutex(Storage())

  public init(driver: any OSNotificationDriver = OSNotificationDriverFactory.makeDefault()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  public func setResponseHandler(_ handler: (@Sendable (OSNotificationResponse) -> Void)?) {
    storage.withLock { $0.responseHandler = handler }
  }

  public func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
    storage.withLock { $0.wakeHandler = wake }
  }

  @discardableResult
  public func post(_ spec: OSNotificationSpec) async -> OSNotificationDeliveryStatus {
    let wake = storage.withLock { $0.wakeHandler }
    return await driver.post(spec, wake: wake)
  }

  @discardableResult
  public func pollResponses() -> [OSNotificationResponse] {
    let drained = driver.drainResponses()
    guard !drained.isEmpty else { return [] }
    let handler = storage.withLock { $0.responseHandler }
    for response in drained {
      handler?(response)
    }
    return drained
  }

  public func shutdown() {
    let shouldShutdown = storage.withLock { current -> Bool in
      guard !current.isShutDown else { return false }
      current.isShutDown = true
      current.responseHandler = nil
      current.wakeHandler = nil
      return true
    }
    if shouldShutdown {
      driver.shutdown()
    }
  }
}

extension String {
  fileprivate func replacingControlChars() -> String {
    let filtered = unicodeScalars.filter {
      $0.value >= 0x20 || $0.value == 0x0A || $0.value == 0x09
    }
    return String(String.UnicodeScalarView(filtered))
  }

  fileprivate func replacingControlAndEquals() -> String {
    let filtered = unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F && $0 != "=" }
    return String(String.UnicodeScalarView(filtered))
  }
}
