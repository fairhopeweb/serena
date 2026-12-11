public import SerenaHostSPI
private import Synchronization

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

/// High-level cross-platform OS notification coordinator.
public final class OSNotificationCenter: Sendable {
  private struct Storage: Sendable {
    var responseHandler: (@Sendable (OSNotificationResponse) -> Void)?
    var wakeHandler: (@Sendable () -> Void)?
    var isShutDown: Bool = false
  }

  public let driver: any OSNotificationDriver
  private let storage = Mutex(Storage())

  public init(
    driver: any OSNotificationDriver = DesktopShellDriverRegistry.makeOSNotificationDriver()
  ) {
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
