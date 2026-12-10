import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#elseif os(Linux) && (canImport(Glibc) || canImport(Musl))
  #if canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif
#endif

/// Single menu entry inside a cross-platform `SystemTrayItemSpec`.
public struct SystemTrayMenuItem: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var isSeparator: Bool
  public var isEnabled: Bool
  public var isChecked: Bool

  public init(
    id: String,
    title: String,
    isSeparator: Bool = false,
    isEnabled: Bool = true,
    isChecked: Bool = false
  ) {
    self.id = id
    self.title = title
    self.isSeparator = isSeparator
    self.isEnabled = isEnabled
    self.isChecked = isChecked
  }

  public static func separator(id: String = "") -> Self {
    Self(id: id, title: "", isSeparator: true, isEnabled: false, isChecked: false)
  }
}

/// Cross-platform status-bar / system-tray icon & menu specification.
public struct SystemTrayItemSpec: Sendable, Equatable, Hashable {
  public var id: String
  public var title: String
  public var symbolName: String?
  public var iconRGBA: [UInt8]?
  public var iconWidth: Int
  public var iconHeight: Int
  public var tooltip: String?
  public var menuItems: [SystemTrayMenuItem]

  public init(
    id: String,
    title: String = "",
    symbolName: String? = nil,
    iconRGBA: [UInt8]? = nil,
    iconWidth: Int = 0,
    iconHeight: Int = 0,
    tooltip: String? = nil,
    menuItems: [SystemTrayMenuItem] = []
  ) {
    self.id = id
    self.title = title
    self.symbolName = symbolName
    if let rgba = iconRGBA, iconWidth > 0, iconHeight > 0,
      rgba.count == iconWidth * iconHeight * 4
    {
      self.iconRGBA = rgba
      self.iconWidth = iconWidth
      self.iconHeight = iconHeight
    } else {
      self.iconRGBA = nil
      self.iconWidth = 0
      self.iconHeight = 0
    }
    self.tooltip = tooltip
    self.menuItems = menuItems
  }
}

/// Semantic event delivered when the user clicks a tray icon or selects a menu item.
public enum SystemTrayEvent: Sendable, Equatable, Hashable {
  case clicked(itemID: String)
  case menuItemSelected(itemID: String, menuItemID: String)
}

/// Platform-agnostic system tray driver interface.
public protocol SystemTrayDriver: Sendable {
  func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool
  func update(spec: SystemTrayItemSpec)
  func drainEvents() -> [SystemTrayEvent]
  func remove(id: String)
  func shutdown()
}

/// Factory creating the default platform-appropriate `SystemTrayDriver`.
public enum SystemTrayDriverFactory {
  public static func makeDefault() -> any SystemTrayDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacSystemTrayDriver()
    #elseif os(Linux)
      return LinuxSystemTrayDriver()
    #else
      return MockSystemTrayDriver()
    #endif
  }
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

#if os(macOS) && canImport(CSerenaMacDesktop)
  /// `@safe` macOS `NSStatusItem` + `NSMenu` driver backed by `CSerenaMacDesktop` with in-flight
  /// lease synchronization so concurrent `drainEvents`/`update` calls never UAF against teardown.
  @safe
  public final class MacSystemTrayDriver: SystemTrayDriver, Sendable {
    private struct ItemSlot: Sendable {
      let lease: NativeHandleLease
      let wakeBox: MacWakeCallbackBox
    }

    private let slots = Mutex<[String: ItemSlot]>([:])

    public init() {}

    deinit {
      shutdown()
    }

    public func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool {
      guard !spec.id.isEmpty else { return false }
      remove(id: spec.id)
      let wakeBox = MacWakeCallbackBox(wake)
      let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
      let rawHandle = unsafe Self.createNativeItem(spec: spec, wakePtr: wakePtr)
      guard let handle = unsafe rawHandle else {
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        return false
      }
      unsafe Self.applyMenu(spec.menuItems, to: handle)
      let lease = NativeHandleLease()
      _ = lease.install(
        handleBits: UInt(bitPattern: handle), retainedWakeBits: UInt(bitPattern: wakePtr)
      )
      let slot = ItemSlot(lease: lease, wakeBox: wakeBox)
      slots.withLock { $0[spec.id] = slot }
      return true
    }

    public func update(spec: SystemTrayItemSpec) {
      guard let slot = slots.withLock({ $0[spec.id] }) else { return }
      _ = unsafe slot.lease.borrow { handle in
        unsafe Self.updateNativeItem(handle: handle, spec: spec)
        unsafe Self.applyMenu(spec.menuItems, to: handle)
      }
    }

    public func drainEvents() -> [SystemTrayEvent] {
      let entries = slots.withLock { Array($0) }
      var output: [SystemTrayEvent] = []
      var buffer = [SerenaMacTrayEvent](
        repeating: SerenaMacTrayEvent(kind: 0, item_id: Self.emptyItemIDTuple()),
        count: 32
      )
      for (itemID, slot) in entries {
        let count =
          unsafe slot.lease.borrow { ptr -> Int in
            buffer.withUnsafeMutableBufferPointer { buf -> Int in
              guard let base = buf.baseAddress else { return 0 }
              return unsafe serena_mac_tray_drain(ptr, base, buf.count)
            }
          } ?? 0
        for idx in 0..<count {
          let ev = buffer[idx]
          if Int(ev.kind) == SERENA_MAC_TRAY_EVENT_CLICKED {
            output.append(.clicked(itemID: itemID))
          } else if Int(ev.kind) == SERENA_MAC_TRAY_EVENT_MENU_ITEM {
            let menuID = withUnsafeBytes(of: ev.item_id) { raw -> String in
              let bytes = unsafe raw.prefix { $0 != 0 }
              return unsafe String(decoding: bytes, as: UTF8.self)
            }
            output.append(.menuItemSelected(itemID: itemID, menuItemID: menuID))
          }
        }
      }
      return output
    }

    public func remove(id: String) {
      guard let removed = slots.withLock({ $0.removeValue(forKey: id) }) else { return }
      Self.destroySlot(removed)
    }

    public func shutdown() {
      let all = slots.withLock { current -> [ItemSlot] in
        let list = Array(current.values)
        current.removeAll(keepingCapacity: false)
        return list
      }
      for slot in all {
        Self.destroySlot(slot)
      }
    }

    private static func destroySlot(_ slot: ItemSlot) {
      slot.wakeBox.setHandler(nil)
      unsafe slot.lease.close(
        destroyHandle: { ptr in unsafe serena_mac_tray_destroy(ptr) },
        releaseWake: { wPtr in
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    }

    private static func createNativeItem(
      spec: SystemTrayItemSpec,
      wakePtr: UnsafeMutableRawPointer
    ) -> UnsafeMutableRawPointer? {
      unsafe withOptionalCStrings(spec.title, spec.symbolName, spec.tooltip) { cTitle, cSym, cTip in
        if let rgba = spec.iconRGBA {
          return rgba.withUnsafeBufferPointer { buf in
            unsafe serena_mac_tray_create(
              cTitle, cSym, cTip, buf.baseAddress, UInt32(spec.iconWidth), UInt32(spec.iconHeight),
              MacWakeCallbackBox.cWakeThunk, wakePtr
            )
          }
        }
        return unsafe serena_mac_tray_create(
          cTitle, cSym, cTip, nil, 0, 0, MacWakeCallbackBox.cWakeThunk, wakePtr
        )
      }
    }

    private static func updateNativeItem(
      handle: UnsafeMutableRawPointer,
      spec: SystemTrayItemSpec
    ) {
      unsafe withOptionalCStrings(spec.title, spec.symbolName, spec.tooltip) { cTitle, cSym, cTip in
        if let rgba = spec.iconRGBA {
          rgba.withUnsafeBufferPointer { buf in
            _ = unsafe serena_mac_tray_update(
              handle, cTitle, cSym, cTip, buf.baseAddress,
              UInt32(spec.iconWidth), UInt32(spec.iconHeight)
            )
          }
        } else {
          _ = unsafe serena_mac_tray_update(handle, cTitle, cSym, cTip, nil, 0, 0)
        }
      }
    }

    private static func applyMenu(
      _ items: [SystemTrayMenuItem],
      to handle: UnsafeMutableRawPointer
    ) {
      if items.isEmpty {
        _ = unsafe serena_mac_tray_set_menu(handle, nil, 0)
        return
      }
      var idBuffers: [[CChar]] = []
      var titleBuffers: [[CChar]] = []
      idBuffers.reserveCapacity(items.count)
      titleBuffers.reserveCapacity(items.count)
      for item in items {
        idBuffers.append(Array(item.id.utf8CString))
        titleBuffers.append(Array(item.title.utf8CString))
      }
      var cItems: [SerenaMacTrayMenuItem] = unsafe []
      unsafe cItems.reserveCapacity(items.count)
      func buildAndSubmit(_ index: Int) {
        if index == items.count {
          cItems.withUnsafeBufferPointer { buf in
            _ = unsafe serena_mac_tray_set_menu(handle, buf.baseAddress, buf.count)
          }
          return
        }
        let item = items[index]
        idBuffers[index].withUnsafeBufferPointer { idBuf in
          titleBuffers[index].withUnsafeBufferPointer { titleBuf in
            unsafe cItems.append(
              SerenaMacTrayMenuItem(
                id: idBuf.baseAddress,
                title: titleBuf.baseAddress,
                is_separator: item.isSeparator ? 1 : 0,
                is_enabled: item.isEnabled ? 1 : 0,
                is_checked: item.isChecked ? 1 : 0
              )
            )
            buildAndSubmit(index + 1)
          }
        }
      }
      buildAndSubmit(0)
    }

    private static func withOptionalCStrings<R>(
      _ title: String,
      _ symbol: String?,
      _ tooltip: String?,
      body: (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> R
    ) -> R {
      title.withCString { cTitle in
        if let symbol {
          return symbol.withCString { cSym in
            if let tooltip {
              return tooltip.withCString { cTip in
                unsafe body(cTitle, cSym, cTip)
              }
            }
            return unsafe body(cTitle, cSym, nil)
          }
        }
        if let tooltip {
          return tooltip.withCString { cTip in
            unsafe body(cTitle, nil, cTip)
          }
        }
        return unsafe body(cTitle, nil, nil)
      }
    }

    private static func emptyItemIDTuple() -> (
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar,
      CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar
    ) {
      (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
      )
    }
  }
#endif

/// Linux StatusNotifierItem (`org.kde.StatusNotifierWatcher`) environment probe and driver.
@safe
public final class LinuxSystemTrayDriver: SystemTrayDriver, Sendable {
  public let hasStatusNotifierSession: Bool
  private let specs = Mutex<[String: SystemTrayItemSpec]>([:])

  public init() {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      self.hasStatusNotifierSession = unsafe getenv("DBUS_SESSION_BUS_ADDRESS") != nil
    #else
      self.hasStatusNotifierSession = false
    #endif
  }

  public func install(spec: SystemTrayItemSpec, wake _: (@Sendable () -> Void)?) -> Bool {
    guard hasStatusNotifierSession && !spec.id.isEmpty else { return false }
    specs.withLock { $0[spec.id] = spec }
    return true
  }

  public func update(spec: SystemTrayItemSpec) {
    specs.withLock { current in
      guard current[spec.id] != nil else { return }
      current[spec.id] = spec
    }
  }

  public func drainEvents() -> [SystemTrayEvent] { [] }
  public func remove(id: String) { specs.withLock { _ = $0.removeValue(forKey: id) } }
  public func shutdown() { specs.withLock { $0.removeAll(keepingCapacity: false) } }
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
