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

/// Platform-agnostic driver interface backing `GlobalShortcutCenter`.
public protocol GlobalShortcutDriver: Sendable {
  func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool
  func unregisterChord(id: UInt32)
  func activateModifierMonitoring()
  func checkConflict(for shortcut: GlobalShortcut) -> String?
  func drainNativeEvents() -> [GlobalShortcutNativeEvent]
  func setWakeHandler(_ wake: (@Sendable () -> Void)?)
  func shutdown()
}

extension GlobalShortcutDriver {
  public func activateModifierMonitoring() {}
}

/// Factory returning the platform-native `GlobalShortcutDriver`.
public enum GlobalShortcutDriverFactory {
  public static func makeDefault() -> any GlobalShortcutDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacGlobalShortcutDriver()
    #elseif os(Linux)
      return LinuxGlobalShortcutDriver()
    #else
      return MockGlobalShortcutDriver()
    #endif
  }
}

/// Deterministic mock `GlobalShortcutDriver` for headless tests across all platforms.
public final class MockGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
  private struct Storage: Sendable {
    var registeredChords: [UInt32: GlobalShortcut] = [:]
    var simulatedConflicts: [GlobalShortcut: String] = [:]
    var events: [GlobalShortcutNativeEvent] = []
    var wake: (@Sendable () -> Void)?
    var modifierActivationCount: Int = 0
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  public init() {}

  public var registeredChords: [UInt32: GlobalShortcut] {
    storage.withLock { $0.registeredChords }
  }

  public var modifierActivationCount: Int {
    storage.withLock { $0.modifierActivationCount }
  }

  public var shutdownCount: Int {
    storage.withLock { $0.shutdownCount }
  }

  public func setSimulatedConflict(_ reason: String?, for shortcut: GlobalShortcut) {
    storage.withLock { current in
      if let reason {
        current.simulatedConflicts[shortcut] = reason
      } else {
        current.simulatedConflicts.removeValue(forKey: shortcut)
      }
    }
  }

  public func injectNativeEvent(_ event: GlobalShortcutNativeEvent) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(event)
      return current.wake
    }
    wake?()
  }

  public func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool {
    storage.withLock { current in
      current.registeredChords[id] = shortcut
      return true
    }
  }

  public func unregisterChord(id: UInt32) {
    storage.withLock { _ = $0.registeredChords.removeValue(forKey: id) }
  }

  public func activateModifierMonitoring() {
    storage.withLock { $0.modifierActivationCount += 1 }
  }

  public func checkConflict(for shortcut: GlobalShortcut) -> String? {
    storage.withLock { $0.simulatedConflicts[shortcut] }
  }

  public func drainNativeEvents() -> [GlobalShortcutNativeEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [GlobalShortcutNativeEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  public func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
    storage.withLock { $0.wake = wake }
  }

  public func shutdown() {
    storage.withLock { current in
      current.registeredChords.removeAll(keepingCapacity: false)
      current.events.removeAll(keepingCapacity: false)
      current.wake = nil
      current.shutdownCount += 1
    }
  }
}

#if os(macOS) && canImport(CSerenaMacDesktop)
  /// `@safe` macOS Carbon `RegisterEventHotKey` + `NSEvent` `flagsChanged` global shortcut driver.
  @safe
  public final class MacGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
    private let wakeBox = MacWakeCallbackBox()
    private let lease = NativeHandleLease()
    private let initLock = Mutex(())

    public init() {}

    deinit {
      shutdown()
    }

    private func ensureInitialized() {
      guard !lease.hasHandle else { return }
      initLock.withLock { _ in
        guard !lease.hasHandle else { return }
        let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
        guard let ptr = unsafe serena_mac_shortcuts_create(MacWakeCallbackBox.cWakeThunk, wakePtr)
        else {
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
          return
        }
        let installed = lease.install(
          handleBits: UInt(bitPattern: ptr), retainedWakeBits: UInt(bitPattern: wakePtr)
        )
        if !installed {
          unsafe serena_mac_shortcuts_destroy(ptr)
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        }
      }
    }

    public func activateModifierMonitoring() {
      ensureInitialized()
    }

    public func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool {
      guard let keyCode = MacCarbonKeyMap.carbonKeyCode(for: shortcut.key) else { return false }
      let mods = MacCarbonKeyMap.carbonModifiers(for: shortcut.modifiers)
      ensureInitialized()
      return unsafe lease.borrow { ptr in
        unsafe serena_mac_shortcuts_register_hotkey(ptr, id, keyCode, mods) != 0
      } ?? false
    }

    public func unregisterChord(id: UInt32) {
      _ = unsafe lease.borrow { ptr in
        _ = unsafe serena_mac_shortcuts_unregister_hotkey(ptr, id)
      }
    }

    public func checkConflict(for shortcut: GlobalShortcut) -> String? {
      guard let keyCode = MacCarbonKeyMap.carbonKeyCode(for: shortcut.key) else { return nil }
      let mods = MacCarbonKeyMap.carbonModifiers(for: shortcut.modifiers)
      guard serena_mac_shortcuts_check_symbolic_conflict(keyCode, mods) != 0 else { return nil }
      return "Shortcut conflicts with an enabled macOS system symbolic hotkey"
    }

    public func drainNativeEvents() -> [GlobalShortcutNativeEvent] {
      unsafe lease.borrow { ptr -> [GlobalShortcutNativeEvent] in
        var buffer = [SerenaMacShortcutEvent](
          repeating: SerenaMacShortcutEvent(
            shortcut_id: 0, kind: 0, modifier_side: 255, is_pressed: 0, reserved: 0, timestamp: 0
          ),
          count: 64
        )
        let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
          guard let base = buf.baseAddress else { return 0 }
          return unsafe serena_mac_shortcuts_drain(ptr, base, buf.count)
        }
        guard count > 0 else { return [] }
        var output: [GlobalShortcutNativeEvent] = []
        output.reserveCapacity(count)
        for idx in 0..<count {
          let ev = buffer[idx]
          switch Int(ev.kind) {
          case SERENA_MAC_SHORTCUT_EVENT_CHORD_PRESSED:
            output.append(.chordDown(nativeID: ev.shortcut_id, timestamp: ev.timestamp))
          case SERENA_MAC_SHORTCUT_EVENT_CHORD_RELEASED:
            output.append(.chordUp(nativeID: ev.shortcut_id, timestamp: ev.timestamp))
          case SERENA_MAC_SHORTCUT_EVENT_MODIFIER_CHANGED:
            if let side = ModifierKeySide(rawValue: ev.modifier_side) {
              output.append(
                .modifierChanged(
                  side: side, isPressed: ev.is_pressed != 0, timestamp: ev.timestamp
                )
              )
            }
          case SERENA_MAC_SHORTCUT_EVENT_OTHER_KEY_DOWN:
            output.append(.interveningKeyDown(timestamp: ev.timestamp))
          default:
            break
          }
        }
        return output
      } ?? []
    }

    public func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
      wakeBox.setHandler(wake)
    }

    public func shutdown() {
      wakeBox.setHandler(nil)
      unsafe lease.close(
        destroyHandle: { ptr in unsafe serena_mac_shortcuts_destroy(ptr) },
        releaseWake: { wPtr in
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    }

    /// Evaluates device-specific left/right modifier flag masks directly via the C bridge.
    package static func evaluateModifierSideDown(
      side: ModifierKeySide,
      rawModifierFlags: UInt64
    ) -> Bool {
      serena_mac_shortcuts_eval_modifier_side_down(side.rawValue, rawModifierFlags) != 0
    }
  }
#endif

/// Linux X11 `XGrabKey` / XDG GlobalShortcuts portal availability probe and driver.
@safe
public final class LinuxGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
  public struct ProbeStatus: Sendable, Equatable {
    public let hasX11GrabSupport: Bool
    public let hasXDGPortalSession: Bool

    public init(hasX11GrabSupport: Bool, hasXDGPortalSession: Bool) {
      self.hasX11GrabSupport = hasX11GrabSupport
      self.hasXDGPortalSession = hasXDGPortalSession
    }
  }

  private struct Storage: Sendable {
    var registered: [UInt32: GlobalShortcut] = [:]
    var wake: (@Sendable () -> Void)?
  }

  public let probeStatus: ProbeStatus
  private let storage = Mutex(Storage())

  public init() {
    self.probeStatus = Self.probeEnvironment()
  }

  public static func probeEnvironment() -> ProbeStatus {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      let hasDBus = unsafe getenv("DBUS_SESSION_BUS_ADDRESS") != nil
      let hasDisplay = unsafe getenv("DISPLAY") != nil
      var hasX11 = false
      if hasDisplay {
        if let handle = "libX11.so.6".withCString({ unsafe dlopen($0, RTLD_NOW | RTLD_LOCAL) }) {
          hasX11 = "XGrabKey".withCString { unsafe dlsym(handle, $0) != nil }
          _ = unsafe dlclose(handle)
        }
      }
      return ProbeStatus(hasX11GrabSupport: hasX11, hasXDGPortalSession: hasDBus)
    #else
      return ProbeStatus(hasX11GrabSupport: false, hasXDGPortalSession: false)
    #endif
  }

  public func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool {
    guard probeStatus.hasX11GrabSupport || probeStatus.hasXDGPortalSession else { return false }
    storage.withLock { $0.registered[id] = shortcut }
    return true
  }

  public func unregisterChord(id: UInt32) {
    storage.withLock { _ = $0.registered.removeValue(forKey: id) }
  }

  public func checkConflict(for _: GlobalShortcut) -> String? { nil }
  public func drainNativeEvents() -> [GlobalShortcutNativeEvent] { [] }
  public func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
    storage.withLock { $0.wake = wake }
  }
  public func shutdown() {
    storage.withLock { current in
      current.registered.removeAll(keepingCapacity: false)
      current.wake = nil
    }
  }
}
