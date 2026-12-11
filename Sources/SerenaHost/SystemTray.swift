public import SerenaHostSPI
import Synchronization

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `SystemTrayDriver`.
public enum SystemTrayDriverFactory {
  public static func makeDefault() -> any SystemTrayDriver {
    #if os(macOS)
      return MacSystemTrayDriver()
    #else
      return UnsupportedSystemTrayDriver()
    #endif
  }
}

/// Honest `SystemTrayDriver` for platforms without a native system-tray implementation.
public struct UnsupportedSystemTrayDriver: SystemTrayDriver, Sendable {
  public init() {}

  public func install(spec _: SystemTrayItemSpec, wake _: (@Sendable () -> Void)?) -> Bool {
    false
  }

  public func update(spec _: SystemTrayItemSpec) {}
  public func drainEvents() -> [SystemTrayEvent] { [] }
  public func remove(id _: String) {}
  public func shutdown() {}
}

/// Deterministic mock `SystemTrayDriver` for headless tests across all platforms.
public final class MockSystemTrayDriver: SystemTrayDriver, Sendable {
  private struct Storage: Sendable {
    var items: [String: SystemTrayItemSpec] = [:]
    var wakes: [String: @Sendable () -> Void] = [:]
    var events: [SystemTrayEvent] = []
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  public init() {}

  public var installedItems: [String: SystemTrayItemSpec] {
    storage.withLock { $0.items }
  }

  public var shutdownCount: Int {
    storage.withLock { $0.shutdownCount }
  }

  public func simulateClick(itemID: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.clicked(itemID: itemID))
      return current.wakes[itemID] ?? current.wakes.values.first
    }
    wake?()
  }

  public func simulateMenuSelection(itemID: String, menuItemID: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.menuItemSelected(itemID: itemID, menuItemID: menuItemID))
      return current.wakes[itemID] ?? current.wakes.values.first
    }
    wake?()
  }

  public func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool {
    guard !spec.id.isEmpty else { return false }
    storage.withLock { current in
      current.items[spec.id] = spec
      if let wake {
        current.wakes[spec.id] = wake
      }
    }
    return true
  }

  public func update(spec: SystemTrayItemSpec) {
    storage.withLock { current in
      guard current.items[spec.id] != nil else { return }
      current.items[spec.id] = spec
    }
  }

  public func drainEvents() -> [SystemTrayEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [SystemTrayEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  public func remove(id: String) {
    storage.withLock { current in
      current.items.removeValue(forKey: id)
      current.wakes.removeValue(forKey: id)
    }
  }

  public func shutdown() {
    storage.withLock { current in
      current.items.removeAll(keepingCapacity: false)
      current.wakes.removeAll(keepingCapacity: false)
      current.events.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

/// High-level cross-platform system tray coordinator managing installed items and event callbacks.
public final class SystemTrayCenter: Sendable {
  private struct Storage: Sendable {
    var handlers: [String: @Sendable (SystemTrayEvent) -> Void] = [:]
    var isShutDown: Bool = false
  }

  public let driver: any SystemTrayDriver
  private let storage = Mutex(Storage())

  public init(driver: any SystemTrayDriver = SystemTrayDriverFactory.makeDefault()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  @discardableResult
  public func install(
    spec: SystemTrayItemSpec,
    wake: (@Sendable () -> Void)? = nil,
    handler: @escaping @Sendable (SystemTrayEvent) -> Void = { _ in }
  ) -> Bool {
    guard driver.install(spec: spec, wake: wake) else { return false }
    storage.withLock { $0.handlers[spec.id] = handler }
    return true
  }

  public func update(spec: SystemTrayItemSpec) {
    driver.update(spec: spec)
  }

  @discardableResult
  public func pollEvents() -> [SystemTrayEvent] {
    let events = driver.drainEvents()
    guard !events.isEmpty else { return [] }
    let handlers = storage.withLock { $0.handlers }
    for event in events {
      let itemID: String
      switch event {
      case .clicked(let id): itemID = id
      case .menuItemSelected(let id, _): itemID = id
      }
      handlers[itemID]?(event)
    }
    return events
  }

  public func remove(id: String) {
    storage.withLock { _ = $0.handlers.removeValue(forKey: id) }
    driver.remove(id: id)
  }

  public func shutdown() {
    let shouldShutdown = storage.withLock { current -> Bool in
      guard !current.isShutDown else { return false }
      current.isShutDown = true
      current.handlers.removeAll(keepingCapacity: false)
      return true
    }
    if shouldShutdown {
      driver.shutdown()
    }
  }
}
