import Synchronization

/// Honest `SystemTrayDriver` for platforms without a native system-tray implementation.
package struct UnsupportedSystemTrayDriver: SystemTrayDriver, Sendable {
  package init() {}

  package func install(spec _: SystemTrayItemSpec, wake _: (@Sendable () -> Void)?) -> Bool {
    false
  }

  package func update(spec _: SystemTrayItemSpec) {}
  package func drainEvents() -> [SystemTrayEvent] { [] }
  package func remove(id _: String) {}
  package func shutdown() {}
}

/// Deterministic mock `SystemTrayDriver` for headless tests across all platforms.
package final class MockSystemTrayDriver: SystemTrayDriver, Sendable {
  private struct Storage: Sendable {
    var items: [String: SystemTrayItemSpec] = [:]
    var wakes: [String: @Sendable () -> Void] = [:]
    var events: [SystemTrayEvent] = []
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  package init() {}

  package var installedItems: [String: SystemTrayItemSpec] {
    storage.withLock { $0.items }
  }

  package var shutdownCount: Int {
    storage.withLock { $0.shutdownCount }
  }

  package func simulateClick(itemID: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.clicked(itemID: itemID))
      return current.wakes[itemID] ?? current.wakes.values.first
    }
    wake?()
  }

  package func simulateMenuSelection(itemID: String, menuItemID: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.menuItemSelected(itemID: itemID, menuItemID: menuItemID))
      return current.wakes[itemID] ?? current.wakes.values.first
    }
    wake?()
  }

  package func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool {
    guard !spec.id.isEmpty else { return false }
    storage.withLock { current in
      current.items[spec.id] = spec
      if let wake {
        current.wakes[spec.id] = wake
      }
    }
    return true
  }

  package func update(spec: SystemTrayItemSpec) {
    storage.withLock { current in
      guard current.items[spec.id] != nil else { return }
      current.items[spec.id] = spec
    }
  }

  package func drainEvents() -> [SystemTrayEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [SystemTrayEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  package func remove(id: String) {
    storage.withLock { current in
      current.items.removeValue(forKey: id)
      current.wakes.removeValue(forKey: id)
    }
  }

  package func shutdown() {
    storage.withLock { current in
      current.items.removeAll(keepingCapacity: false)
      current.wakes.removeAll(keepingCapacity: false)
      current.events.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

/// High-level cross-platform system tray coordinator managing installed items and event callbacks.
package final class SystemTrayCenter: Sendable {
  private struct Storage: Sendable {
    var handlers: [String: @Sendable (SystemTrayEvent) -> Void] = [:]
    var isShutDown: Bool = false
  }

  package var hasInstalledItems: Bool { storage.withLock { !$0.handlers.isEmpty } }

  package let driver: any SystemTrayDriver
  private let storage = Mutex(Storage())

  package init(driver: any SystemTrayDriver = DesktopShellDriverRegistry.makeSystemTrayDriver()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  @discardableResult
  package func install(
    spec: SystemTrayItemSpec,
    wake: (@Sendable () -> Void)? = nil,
    handler: @escaping @Sendable (SystemTrayEvent) -> Void = { _ in }
  ) -> Bool {
    guard driver.install(spec: spec, wake: wake) else { return false }
    storage.withLock { $0.handlers[spec.id] = handler }
    return true
  }

  package func update(spec: SystemTrayItemSpec) {
    driver.update(spec: spec)
  }

  @discardableResult
  package func pollEvents(deliver: (() -> Void) -> Void = { $0() }) -> [SystemTrayEvent] {
    let events = driver.drainEvents()
    guard !events.isEmpty else { return [] }
    let handlers = storage.withLock { $0.handlers }
    for event in events {
      let itemID: String
      switch event {
      case .clicked(let id): itemID = id
      case .menuItemSelected(let id, _): itemID = id
      }
      if let handler = handlers[itemID] { deliver { handler(event) } }
    }
    return events
  }

  package func remove(id: String) {
    storage.withLock { _ = $0.handlers.removeValue(forKey: id) }
    driver.remove(id: id)
  }

  package func shutdown() {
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
