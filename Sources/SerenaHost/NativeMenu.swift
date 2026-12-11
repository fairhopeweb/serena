public import SerenaCore
private import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Single entry inside a native application menu bar or OS context menu hierarchy.
public struct NativeMenuItem: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var keyEquivalent: String?
  public var modifiers: KeyModifiers
  public var isSeparator: Bool
  public var isEnabled: Bool
  public var isChecked: Bool
  public var children: [NativeMenuItem]

  public init(
    id: String,
    title: String,
    keyEquivalent: String? = nil,
    modifiers: KeyModifiers = [],
    isSeparator: Bool = false,
    isEnabled: Bool = true,
    isChecked: Bool = false,
    children: [NativeMenuItem] = []
  ) {
    self.id = id
    self.title = title
    self.keyEquivalent = keyEquivalent
    self.modifiers = modifiers
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = isChecked
    self.children = children
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, title: "", isSeparator: true, isEnabled: false, isChecked: false)
  }

  public static func submenu(
    id: String,
    title: String,
    isEnabled: Bool = true,
    children: [NativeMenuItem]
  ) -> Self {
    Self(id: id, title: title, isEnabled: isEnabled, children: children)
  }
}

/// Complete hierarchical menu specification installed on the OS menu bar or shown as a popup.
public struct NativeMenuSpec: Sendable, Equatable, Hashable {
  public var items: [NativeMenuItem]

  public init(items: [NativeMenuItem] = []) {
    self.items = items
  }
}

/// Semantic event delivered when the user invokes a native menu bar or context menu item.
public enum NativeMenuEvent: Sendable, Equatable, Hashable {
  case itemSelected(id: String)
}

/// Platform-agnostic native menu bar and OS context menu driver interface.
public protocol NativeMenuDriver: Sendable {
  @discardableResult
  func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool

  @discardableResult
  func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> Bool

  func drainEvents() -> [NativeMenuEvent]
  func shutdown()
}

/// Factory creating the default platform-appropriate `NativeMenuDriver`.
public enum NativeMenuDriverFactory {
  public static func makeDefault() -> any NativeMenuDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacNativeMenuDriver()
    #else
      return UnsupportedNativeMenuDriver()
    #endif
  }
}

/// Honest `NativeMenuDriver` for platforms without a native menu implementation.
public struct UnsupportedNativeMenuDriver: NativeMenuDriver, Sendable {
  public init() {}

  @discardableResult
  public func installMainMenu(_: NativeMenuSpec, wake _: (@Sendable () -> Void)?) -> Bool {
    false
  }

  @discardableResult
  public func showContextMenu(
    _: NativeMenuSpec,
    in _: NativeSurfaceHandle,
    at _: SIMD2<Float>
  ) -> Bool {
    false
  }

  public func drainEvents() -> [NativeMenuEvent] { [] }
  public func shutdown() {}
}

/// Recorded OS context-menu presentation request captured by `MockNativeMenuDriver`.
public struct MockContextMenuRequest: Sendable, Equatable {
  public let spec: NativeMenuSpec
  public let windowHandle: NativeSurfaceHandle
  public let position: SIMD2<Float>
}

/// Deterministic mock `NativeMenuDriver` for headless tests across all platforms.
public final class MockNativeMenuDriver: NativeMenuDriver, Sendable {
  private struct Storage: Sendable {
    var mainMenu: NativeMenuSpec?
    var installMainMenuCount: Int = 0
    var contextMenus: [MockContextMenuRequest] = []
    var wake: (@Sendable () -> Void)?
    var events: [NativeMenuEvent] = []
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  public init() {}

  public var installedMainMenu: NativeMenuSpec? { storage.withLock { $0.mainMenu } }
  public var installMainMenuCount: Int { storage.withLock { $0.installMainMenuCount } }
  public var contextMenuRequests: [MockContextMenuRequest] { storage.withLock { $0.contextMenus } }
  public var shutdownCount: Int { storage.withLock { $0.shutdownCount } }

  public func simulateItemSelected(id: String) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(.itemSelected(id: id))
      return current.wake
    }
    wake?()
  }

  @discardableResult
  public func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool {
    storage.withLock { current in
      current.mainMenu = spec
      current.installMainMenuCount += 1
      if let wake { current.wake = wake }
    }
    return true
  }

  @discardableResult
  public func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> Bool {
    guard !spec.items.isEmpty && position.x.isFinite && position.y.isFinite else { return false }
    storage.withLock { current in
      current.contextMenus.append(
        MockContextMenuRequest(spec: spec, windowHandle: windowHandle, position: position)
      )
    }
    return true
  }

  public func drainEvents() -> [NativeMenuEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [NativeMenuEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  public func shutdown() {
    storage.withLock { current in
      current.mainMenu = nil
      current.wake = nil
      current.events.removeAll(keepingCapacity: false)
      current.shutdownCount += 1
    }
  }
}

/// Flattened menu-node metadata suitable for C ABI marshalling across platforms.
package struct FlattenedNativeMenuNode: Sendable, Equatable {
  package let id: String
  package let title: String
  package let keyEquivalent: String?
  package let modifierMask: UInt32
  package let isSeparator: Bool
  package let isEnabled: Bool
  package let isChecked: Bool
  package let parentIndex: Int32
}

/// Pure-Swift hierarchical menu flattener enforcing depth bounds (`<= 16`).
package enum NativeMenuFlattener {
  package static let maxDepth: Int = 16

  package static func modifierMask(for modifiers: KeyModifiers) -> UInt32 {
    var mask: UInt32 = 0
    if modifiers.contains(.shift) { mask |= 1 << 0 }
    if modifiers.contains(.control) { mask |= 1 << 1 }
    if modifiers.contains(.alt) { mask |= 1 << 2 }
    if modifiers.contains(.meta) { mask |= 1 << 3 }
    return mask
  }

  package static func flatten(_ spec: NativeMenuSpec) -> [FlattenedNativeMenuNode] {
    var nodes: [FlattenedNativeMenuNode] = []
    appendItems(spec.items, parentIndex: -1, depth: 0, into: &nodes)
    return nodes
  }

  private static func appendItems(
    _ items: [NativeMenuItem],
    parentIndex: Int32,
    depth: Int,
    into nodes: inout [FlattenedNativeMenuNode]
  ) {
    guard depth <= maxDepth else { return }
    for item in items {
      let currentIndex = Int32(nodes.count)
      nodes.append(
        FlattenedNativeMenuNode(
          id: item.id,
          title: item.title,
          keyEquivalent: item.keyEquivalent,
          modifierMask: modifierMask(for: item.modifiers),
          isSeparator: item.isSeparator,
          isEnabled: item.isEnabled,
          isChecked: item.isChecked,
          parentIndex: parentIndex
        )
      )
      if !item.isSeparator && !item.children.isEmpty {
        appendItems(item.children, parentIndex: currentIndex, depth: depth + 1, into: &nodes)
      }
    }
  }
}

#if os(macOS) && canImport(CSerenaMacDesktop)
  /// `@safe` macOS `NSMenu` / `NSApp.mainMenu` and context-menu driver backed by
  /// `CSerenaMacDesktop` with `NativeHandleLease` lifetime safety.
  @safe
  public final class MacNativeMenuDriver: NativeMenuDriver, Sendable {
    private let wakeBox = MacWakeCallbackBox()
    private let lease = NativeHandleLease()

    public init() {
      let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
      if let raw = unsafe serena_mac_menu_create(MacWakeCallbackBox.cWakeThunk, wakePtr) {
        let installed = lease.install(
          handleBits: UInt(bitPattern: raw), retainedWakeBits: UInt(bitPattern: wakePtr)
        )
        if !installed {
          unsafe serena_mac_menu_destroy(raw)
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        }
      } else {
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
      }
    }

    deinit {
      shutdown()
    }

    @discardableResult
    public func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool {
      if let wake { wakeBox.setHandler(wake) }
      let flat = NativeMenuFlattener.flatten(spec)
      return unsafe lease.borrow { handle -> Bool in
        unsafe Self.withMenuNodes(flat) { ptr, count in
          unsafe serena_mac_menu_set_main_menu(handle, ptr, count) != 0
        }
      } ?? false
    }

    @discardableResult
    public func showContextMenu(
      _ spec: NativeMenuSpec,
      in windowHandle: NativeSurfaceHandle,
      at position: SIMD2<Float>
    ) -> Bool {
      guard !windowHandle.isNull,
        position.x.isFinite,
        position.y.isFinite,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: windowHandle.bitPattern)
      else {
        return false
      }
      let flat = NativeMenuFlattener.flatten(spec)
      guard !flat.isEmpty else { return false }
      return unsafe lease.borrow { handle -> Bool in
        unsafe Self.withMenuNodes(flat) { ptr, count in
          unsafe serena_mac_menu_popup_context(
            handle, rawWin, position.x, position.y, ptr, count
          ) != 0
        }
      } ?? false
    }

    /// Invokes a named menu item through `NSMenu.performActionForItemAtIndex:` for non-interactive
    /// macOS hardware tests.
    @discardableResult
    package func performItemForTesting(id: String) -> Bool {
      guard !id.isEmpty && !id.utf8.contains(0) else { return false }
      return unsafe lease.borrow { handle -> Bool in
        id.withCString { cID in
          unsafe serena_mac_menu_perform_item(handle, cID) != 0
        }
      } ?? false
    }

    /// Simulates a menu item event from any thread to exercise wake-vs-destroy synchronization.
    @discardableResult
    package func simulateItemForTesting(id: String) -> Bool {
      guard !id.isEmpty && !id.utf8.contains(0) else { return false }
      return unsafe lease.borrow { handle -> Bool in
        id.withCString { cID in
          unsafe serena_mac_menu_simulate_item(handle, cID) != 0
        }
      } ?? false
    }

    public func drainEvents() -> [NativeMenuEvent] {
      var buffer = [SerenaMacMenuEvent](repeating: SerenaMacMenuEvent(), count: 32)
      let count =
        unsafe lease.borrow { handle -> Int in
          buffer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            return unsafe serena_mac_menu_drain(handle, base, buf.count)
          }
        } ?? 0
      guard count > 0 else { return [] }
      var events: [NativeMenuEvent] = []
      events.reserveCapacity(count)
      for idx in 0..<count {
        let itemID = withUnsafeBytes(of: buffer[idx].item_id) { raw -> String in
          let bytes = unsafe raw.prefix { $0 != 0 }
          return unsafe String(decoding: bytes, as: UTF8.self)
        }
        if !itemID.isEmpty {
          events.append(.itemSelected(id: itemID))
        }
      }
      return events
    }

    public func shutdown() {
      wakeBox.setHandler(nil)
      unsafe lease.close(
        destroyHandle: { ptr in unsafe serena_mac_menu_destroy(ptr) },
        releaseWake: { wPtr in
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    }

    @unsafe
    private static func withMenuNodes<R>(
      _ flat: [FlattenedNativeMenuNode],
      _ body: (UnsafePointer<SerenaMacMenuNode>?, Int) -> R
    ) -> R {
      if flat.isEmpty { return body(nil, 0) }
      var arena = CStringArena()
      let offsets: [(id: Int, title: Int, keyEq: Int)] = flat.map { node in
        (arena.append(node.id), arena.append(node.title), arena.append(node.keyEquivalent))
      }
      return unsafe arena.withBasePointer { base in
        let cNodes: [SerenaMacMenuNode] = unsafe flat.enumerated().map { idx, node in
          let off = offsets[idx]
          return unsafe SerenaMacMenuNode(
            id: off.id >= 0 ? unsafe base?.advanced(by: off.id) : nil,
            title: off.title >= 0 ? unsafe base?.advanced(by: off.title) : nil,
            key_equivalent: off.keyEq >= 0 ? unsafe base?.advanced(by: off.keyEq) : nil,
            modifier_mask: node.modifierMask,
            is_separator: node.isSeparator ? 1 : 0,
            is_enabled: node.isEnabled ? 1 : 0,
            is_checked: node.isChecked ? 1 : 0,
            parent_index: node.parentIndex
          )
        }
        return cNodes.withUnsafeBufferPointer { buf in
          unsafe body(buf.baseAddress, buf.count)
        }
      }
    }
  }
#endif

/// High-level cross-platform native application menu bar and context menu coordinator.
public final class NativeMenuCenter: Sendable {
  private struct Storage: Sendable {
    var mainMenuHandlers: [String: @Sendable () -> Void] = [:]
    var contextMenuHandlers: [String: @Sendable () -> Void] = [:]
    var explicitHandlers: [String: @Sendable () -> Void] = [:]
    var eventObserver: (@Sendable (NativeMenuEvent) -> Void)?
    var isShutDown: Bool = false
  }

  public let driver: any NativeMenuDriver
  private let storage = Mutex(Storage())

  public init(driver: any NativeMenuDriver = NativeMenuDriverFactory.makeDefault()) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  @discardableResult
  public func installMainMenu(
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
  public func updateMainMenuHandlers(_ handlers: [String: @Sendable () -> Void]) {
    storage.withLock { current in
      current.mainMenuHandlers = handlers
    }
  }

  @discardableResult
  public func showContextMenu(
    _ spec: NativeMenuSpec,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>,
    handlers: [String: @Sendable () -> Void] = [:]
  ) -> Bool {
    guard !spec.items.isEmpty && position.x.isFinite && position.y.isFinite else { return false }
    let previous = storage.withLock { current -> [String: @Sendable () -> Void] in
      let old = current.contextMenuHandlers
      current.contextMenuHandlers = handlers
      return old
    }
    let shown = driver.showContextMenu(spec, in: windowHandle, at: position)
    if !shown {
      storage.withLock { $0.contextMenuHandlers = previous }
    }
    return shown
  }

  public func registerHandler(for itemID: String, action: @escaping @Sendable () -> Void) {
    guard !itemID.isEmpty else { return }
    storage.withLock { $0.explicitHandlers[itemID] = action }
  }

  public func setEventObserver(_ observer: (@Sendable (NativeMenuEvent) -> Void)?) {
    storage.withLock { $0.eventObserver = observer }
  }

  @discardableResult
  public func pollEvents() -> [NativeMenuEvent] {
    let events = driver.drainEvents()
    guard !events.isEmpty else { return [] }
    let (mainHandlers, ctxHandlers, explicit, observer) = storage.withLock {
      ($0.mainMenuHandlers, $0.contextMenuHandlers, $0.explicitHandlers, $0.eventObserver)
    }
    for event in events {
      observer?(event)
      if case .itemSelected(let id) = event {
        let action = mainHandlers[id] ?? ctxHandlers[id] ?? explicit[id]
        action?()
      }
    }
    return events
  }

  public func shutdown() {
    let shouldShutdown = storage.withLock { current -> Bool in
      guard !current.isShutDown else { return false }
      current.isShutDown = true
      current.mainMenuHandlers.removeAll(keepingCapacity: false)
      current.contextMenuHandlers.removeAll(keepingCapacity: false)
      current.explicitHandlers.removeAll(keepingCapacity: false)
      current.eventObserver = nil
      return true
    }
    if shouldShutdown {
      driver.shutdown()
    }
  }
}
