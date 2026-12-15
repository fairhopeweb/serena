package import SerenaCore
private import Synchronization

/// Honest `NativeMenuDriver` for platforms without a native menu implementation.
package struct UnsupportedNativeMenuDriver: NativeMenuDriver, Sendable {
  package init() {}

  @discardableResult
  package func installMainMenu(_: NativeMenuSpec, wake _: (@Sendable () -> Void)?) -> Bool {
    false
  }

  package func showContextMenu(
    _: NativeMenuSpec,
    in _: NativeSurfaceHandle,
    at _: SIMD2<Float>
  ) -> String? {
    nil
  }

  package func drainEvents() -> [NativeMenuEvent] { [] }
  package func shutdown() {}
}

/// Recorded OS context-menu presentation request captured by `MockNativeMenuDriver`.
package struct MockContextMenuRequest: Sendable, Equatable {
  package let spec: NativeMenuSpec
  package let windowHandle: NativeSurfaceHandle
  package let position: SIMD2<Float>
}

/// Deterministic mock `NativeMenuDriver` for headless tests across all platforms.
package final class MockNativeMenuDriver: NativeMenuDriver, Sendable {
  private struct Storage: Sendable {
    var mainMenu: NativeMenuSpec?
    var installMainMenuCount: Int = 0
    var contextMenus: [MockContextMenuRequest] = []
    var nextSelection: String?
    var wake: (@Sendable () -> Void)?
    var events: [NativeMenuEvent] = []
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  package init() {}

  package var installedMainMenu: NativeMenuSpec? { storage.withLock { $0.mainMenu } }
  package var installMainMenuCount: Int { storage.withLock { $0.installMainMenuCount } }
  package var contextMenuRequests: [MockContextMenuRequest] { storage.withLock { $0.contextMenus } }
  package var shutdownCount: Int { storage.withLock { $0.shutdownCount } }

  package func simulateItemSelected(id: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.itemSelected(id: id))
      return current.wake
    }
    wake?()
  }

  @discardableResult
  package func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool {
    storage.withLock { current in
      current.mainMenu = spec
      current.installMainMenuCount += 1
      if let wake { current.wake = wake }
    }
    return true
  }

  package func selectNextContextItem(id: String) {
    storage.withLock { $0.nextSelection = id }
  }

  package func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> String? {
    guard !spec.items.isEmpty && position.x.isFinite && position.y.isFinite else { return nil }
    return storage.withLock { current in
      current.contextMenus.append(
        MockContextMenuRequest(spec: spec, windowHandle: windowHandle, position: position)
      )
      defer { current.nextSelection = nil }
      return current.nextSelection
    }
  }

  package func drainEvents() -> [NativeMenuEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [NativeMenuEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  package func shutdown() {
    storage.withLock { current in
      current.mainMenu = nil
      current.wake = nil
      current.events.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

/// High-level cross-platform native application menu bar and context menu coordinator.
public final class NativeMenuCenter: Sendable {
  private struct Storage: Sendable {
    var mainMenuHandlers: [String: @Sendable () -> Void] = [:]
    var explicitHandlers: [String: @Sendable () -> Void] = [:]
    var eventObserver: (@Sendable (NativeMenuEvent) -> Void)?
    var isShutDown: Bool = false
  }

  package let driver: any NativeMenuDriver
  private let storage = Mutex(Storage())

  package init(driver: any NativeMenuDriver = DesktopShellDriverRegistry.makeNativeMenuDriver()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  @discardableResult
  package func installMainMenu(
    _ spec: NativeMenuSpec,
    wake: (@Sendable () -> Void)? = nil,
    handlers: [String: @Sendable () -> Void] = [:]
  ) -> Bool {
    let previous = storage.withLock { current -> [String: @Sendable () -> Void] in
      let old = current.mainMenuHandlers
      current.mainMenuHandlers = handlers
      return old
    }
    let installed = driver.installMainMenu(spec, wake: wake)
    if !installed {
      storage.withLock { $0.mainMenuHandlers = previous }
    }
    return installed
  }

  /// Atomically refreshes main-menu action closures without rebuilding the native `NSMenu`.
  package func updateMainMenuHandlers(_ handlers: [String: @Sendable () -> Void]) {
    storage.withLock { current in
      current.mainMenuHandlers = handlers
    }
  }

  @discardableResult
  package func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>,
    handlers: [String: @Sendable () -> Void] = [:],
    deliver: (() -> Void) -> Void = { $0() }
  ) -> Bool {
    guard !spec.items.isEmpty && position.x.isFinite && position.y.isFinite else { return false }
    guard !storage.withLock({ $0.isShutDown }),
      let id = driver.showContextMenu(spec, in: windowHandle, at: position)
    else { return false }
    // Popup handlers are scoped to one tracking loop, including IDs shared with the main menu.
    let (observer, fallback) = storage.withLock { ($0.eventObserver, $0.explicitHandlers[id]) }
    deliver {
      observer?(.itemSelected(id: id))
      (handlers[id] ?? fallback)?()
    }
    return true
  }

  public func registerHandler(for itemID: String, action: @escaping @Sendable () -> Void) {
    guard !itemID.isEmpty else { return }
    storage.withLock { $0.explicitHandlers[itemID] = action }
  }

  public func setEventObserver(_ observer: (@Sendable (NativeMenuEvent) -> Void)?) {
    storage.withLock { $0.eventObserver = observer }
  }

  @discardableResult
  package func pollEvents(deliver: (() -> Void) -> Void = { $0() }) -> [NativeMenuEvent] {
    let events = driver.drainEvents()
    guard !events.isEmpty else { return [] }
    let (mainHandlers, explicit, observer) = storage.withLock {
      ($0.mainMenuHandlers, $0.explicitHandlers, $0.eventObserver)
    }
    for event in events {
      deliver {
        observer?(event)
        if case .itemSelected(let id) = event {
          let action = mainHandlers[id] ?? explicit[id]
          action?()
        }
      }
    }
    return events
  }

  package func shutdown() {
    let shouldShutdown = storage.withLock { current -> Bool in
      guard !current.isShutDown else { return false }
      current.isShutDown = true
      current.mainMenuHandlers.removeAll(keepingCapacity: false)
      current.explicitHandlers.removeAll(keepingCapacity: false)
      current.eventObserver = nil
      return true
    }
    if shouldShutdown {
      driver.shutdown()
    }
  }
}
