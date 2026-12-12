#if os(macOS)
  private import AppKit
  private import Carbon
  package import SerenaHostSPI
  private import SerenaMacWindow
  private import Synchronization

  /// Pure-Swift macOS Carbon `RegisterEventHotKey` + `NSEvent` `flagsChanged` global shortcut
  /// driver with ARC-safe off-main teardown and wake-outside-lock event delivery.
  @safe
  package final class MacGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
    private static let ringCapacity: Int = 256
    private static let signature: OSType = 0x5352_4E41  // 'SRNA'

    private struct RingStorage: Sendable {
      var events: [GlobalShortcutNativeEvent] = []
      var wake: (@Sendable () -> Void)?
      var isDestroyed: Bool = false
    }

    private final class SharedState: Sendable {
      let storage = Mutex(RingStorage())

      func push(_ event: GlobalShortcutNativeEvent) {
        let wake: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isDestroyed else { return nil }
          if current.events.count >= MacGlobalShortcutDriver.ringCapacity {
            current.events.removeFirst()
          }
          current.events.append(event)
          return current.wake
        }
        wake?()
      }
    }

    /// Thread-0-owned Carbon event handler, registered hotkeys, and `NSEvent` monitors.
    @safe
    @MainActor
    private final class RegistrationImpl {
      var isInstalled: Bool = false
      var carbonHandler: EventHandlerRef?
      var retainedUserDataBits: UInt = 0
      var hotKeyBits: [UInt32: UInt] = [:]
      var globalFlagsMonitor: ShellEventMonitorTokenBox?
      var localFlagsMonitor: ShellEventMonitorTokenBox?
      var localKeyMonitor: ShellEventMonitorTokenBox?

      func ensureInstalled(state: SharedState) {
        guard !isInstalled else { return }
        isInstalled = true

        let userData = unsafe Unmanaged.passRetained(state).toOpaque()
        var specs: [EventTypeSpec] = [
          EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
          ),
          EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyReleased)
          ),
        ]
        var handlerRef: EventHandlerRef?
        let status = specs.withUnsafeMutableBufferPointer { buf in
          unsafe InstallEventHandler(
            GetApplicationEventTarget(),
            MacGlobalShortcutDriver.carbonHotKeyCallback,
            buf.count,
            buf.baseAddress,
            userData,
            &handlerRef
          )
        }
        if status == noErr, let handlerRef = unsafe handlerRef {
          unsafe self.carbonHandler = handlerRef
          self.retainedUserDataBits = UInt(bitPattern: userData)
        } else {
          unsafe Unmanaged<SharedState>.fromOpaque(userData).release()
        }

        self.globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(
          matching: .flagsChanged
        ) { event in
          MainActor.assumeIsolated {
            MacGlobalShortcutDriver.handleFlagsChanged(state: state, event: event)
          }
        }.map(ShellEventMonitorTokenBox.init)

        self.localFlagsMonitor = NSEvent.addLocalMonitorForEvents(
          matching: .flagsChanged
        ) { event in
          MainActor.assumeIsolated {
            MacGlobalShortcutDriver.handleFlagsChanged(state: state, event: event)
          }
          return event
        }.map(ShellEventMonitorTokenBox.init)

        self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(
          matching: .keyDown
        ) { event in
          state.push(.interveningKeyDown(timestamp: ProcessInfo.processInfo.systemUptime))
          return event
        }.map(ShellEventMonitorTokenBox.init)
      }

      func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool {
        let hotKeyID = EventHotKeyID(signature: MacGlobalShortcutDriver.signature, id: id)
        var ref: EventHotKeyRef?
        let err = unsafe RegisterEventHotKey(
          keyCode,
          modifiers,
          hotKeyID,
          GetApplicationEventTarget(),
          0,
          &ref
        )
        guard err == noErr, let ref = unsafe ref else { return false }
        if let oldBits = hotKeyBits[id], let oldRef = unsafe EventHotKeyRef(bitPattern: oldBits) {
          _ = unsafe UnregisterEventHotKey(oldRef)
        }
        hotKeyBits[id] = UInt(bitPattern: ref)
        return true
      }

      func unregisterHotKey(id: UInt32) {
        if let bits = hotKeyBits.removeValue(forKey: id),
          let ref = unsafe EventHotKeyRef(bitPattern: bits)
        {
          _ = unsafe UnregisterEventHotKey(ref)
        }
      }

      func teardown() {
        for bits in hotKeyBits.values {
          if let ref = unsafe EventHotKeyRef(bitPattern: bits) {
            _ = unsafe UnregisterEventHotKey(ref)
          }
        }
        hotKeyBits.removeAll(keepingCapacity: false)

        if let handler = unsafe carbonHandler {
          _ = unsafe RemoveEventHandler(handler)
          unsafe carbonHandler = nil
        }
        if retainedUserDataBits != 0,
          let ptr = unsafe UnsafeMutableRawPointer(bitPattern: retainedUserDataBits)
        {
          retainedUserDataBits = 0
          unsafe Unmanaged<SharedState>.fromOpaque(ptr).release()
        }

        globalFlagsMonitor?.remove()
        globalFlagsMonitor = nil
        localFlagsMonitor?.remove()
        localFlagsMonitor = nil
        localKeyMonitor?.remove()
        localKeyMonitor = nil
        isInstalled = false
      }
    }

    private final class NativeRegistration: Sendable {
      @MainActor
      private var impl: RegistrationImpl?

      @MainActor
      private func ensureImpl() -> RegistrationImpl {
        if let existing = impl { return existing }
        let created = RegistrationImpl()
        self.impl = created
        return created
      }

      @MainActor
      func ensureInstalled(state: SharedState) {
        ensureImpl().ensureInstalled(state: state)
      }

      @MainActor
      func registerHotKey(id: UInt32, keyCode: UInt32, modifiers: UInt32) -> Bool {
        ensureImpl().registerHotKey(id: id, keyCode: keyCode, modifiers: modifiers)
      }

      @MainActor
      func unregisterHotKey(id: UInt32) {
        impl?.unregisterHotKey(id: id)
      }

      @MainActor
      func teardown() {
        impl?.teardown()
        impl = nil
      }
    }

    private let state = SharedState()
    private let registration = NativeRegistration()

    package init() {}

    deinit {
      shutdown()
    }

    package func activateModifierMonitoring() {
      let alive = state.storage.withLock { !$0.isDestroyed }
      guard alive else { return }
      let reg = registration
      let shared = state
      _ = MacThread0Trampoline.runIfMainThread {
        reg.ensureInstalled(state: shared)
      }
    }

    package func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool {
      guard let keyCode = MacCarbonKeyMap.carbonKeyCode(for: shortcut.key) else { return false }
      let mods = MacCarbonKeyMap.carbonModifiers(for: shortcut.modifiers)
      let alive = state.storage.withLock { !$0.isDestroyed }
      guard alive else { return false }
      let reg = registration
      let shared = state
      return MacThread0Trampoline.runIfMainThread {
        reg.ensureInstalled(state: shared)
        return reg.registerHotKey(id: id, keyCode: keyCode, modifiers: mods)
      } ?? false
    }

    package func unregisterChord(id: UInt32) {
      let reg = registration
      MacThread0Trampoline.performOnMainThread {
        reg.unregisterHotKey(id: id)
      }
    }

    package func checkConflict(for shortcut: GlobalShortcut) -> String? {
      guard let keyCode = MacCarbonKeyMap.carbonKeyCode(for: shortcut.key) else { return nil }
      let mods = MacCarbonKeyMap.carbonModifiers(for: shortcut.modifiers)
      var rawHotKeys: Unmanaged<CFArray>?
      guard unsafe CopySymbolicHotKeys(&rawHotKeys) == noErr,
        let list = unsafe rawHotKeys?.takeRetainedValue() as? [[String: Any]]
      else {
        return nil
      }
      let enabledKey = kHISymbolicHotKeyEnabled as String
      let codeKey = kHISymbolicHotKeyCode as String
      let modsKey = kHISymbolicHotKeyModifiers as String
      let relevantMask = UInt32(cmdKey | optionKey | controlKey | shiftKey)
      for dict in list {
        guard (dict[enabledKey] as? Bool) == true,
          let rawCode = (dict[codeKey] as? NSNumber)?.uint32Value,
          let rawMods = (dict[modsKey] as? NSNumber)?.uint32Value
        else {
          continue
        }
        if rawCode == keyCode && (rawMods & relevantMask) == (mods & relevantMask) {
          return "Shortcut conflicts with an enabled macOS system symbolic hotkey"
        }
      }
      return nil
    }

    package func drainNativeEvents() -> [GlobalShortcutNativeEvent] {
      state.storage.withLock { current in
        guard !current.events.isEmpty else { return [] }
        var drained: [GlobalShortcutNativeEvent] = []
        swap(&drained, &current.events)
        return drained
      }
    }

    package func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
      state.storage.withLock { current in
        guard !current.isDestroyed else { return }
        current.wake = wake
      }
    }

    package func shutdown() {
      let shouldTeardown = state.storage.withLock { current -> Bool in
        let wasAlive = !current.isDestroyed
        current.isDestroyed = true
        current.wake = nil
        current.events.removeAll(keepingCapacity: false)
        return wasAlive
      }
      guard shouldTeardown else { return }
      let reg = registration
      MacThread0Trampoline.performOnMainThread {
        reg.teardown()
      }
    }

    /// Evaluates device-specific left/right modifier flag masks accurately for overlapping presses.
    package static func evaluateModifierSideDown(
      side: ModifierKeySide,
      rawModifierFlags: UInt64
    ) -> Bool {
      let leftCtrl: UInt64 = 0x0000_0001
      let leftShift: UInt64 = 0x0000_0002
      let rightShift: UInt64 = 0x0000_0004
      let leftCmd: UInt64 = 0x0000_0008
      let rightCmd: UInt64 = 0x0000_0010
      let leftAlt: UInt64 = 0x0000_0020
      let rightAlt: UInt64 = 0x0000_0040
      let rightCtrl: UInt64 = 0x0000_2000

      switch side {
      case .leftShift:
        return evalSideMask(
          rawModifierFlags, side: leftShift, pair: leftShift | rightShift,
          generic: UInt64(NSEvent.ModifierFlags.shift.rawValue)
        )
      case .rightShift:
        return evalSideMask(
          rawModifierFlags, side: rightShift, pair: leftShift | rightShift,
          generic: UInt64(NSEvent.ModifierFlags.shift.rawValue)
        )
      case .leftControl:
        return evalSideMask(
          rawModifierFlags, side: leftCtrl, pair: leftCtrl | rightCtrl,
          generic: UInt64(NSEvent.ModifierFlags.control.rawValue)
        )
      case .rightControl:
        return evalSideMask(
          rawModifierFlags, side: rightCtrl, pair: leftCtrl | rightCtrl,
          generic: UInt64(NSEvent.ModifierFlags.control.rawValue)
        )
      case .leftAlt:
        return evalSideMask(
          rawModifierFlags, side: leftAlt, pair: leftAlt | rightAlt,
          generic: UInt64(NSEvent.ModifierFlags.option.rawValue)
        )
      case .rightAlt:
        return evalSideMask(
          rawModifierFlags, side: rightAlt, pair: leftAlt | rightAlt,
          generic: UInt64(NSEvent.ModifierFlags.option.rawValue)
        )
      case .leftMeta:
        return evalSideMask(
          rawModifierFlags, side: leftCmd, pair: leftCmd | rightCmd,
          generic: UInt64(NSEvent.ModifierFlags.command.rawValue)
        )
      case .rightMeta:
        return evalSideMask(
          rawModifierFlags, side: rightCmd, pair: leftCmd | rightCmd,
          generic: UInt64(NSEvent.ModifierFlags.command.rawValue)
        )
      case .function:
        return (rawModifierFlags & UInt64(NSEvent.ModifierFlags.function.rawValue)) != 0
      }
    }

    // MARK: - Private Event Handlers

    private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
      guard let userData = unsafe userData, let event = unsafe event else {
        return OSStatus(eventNotHandledErr)
      }
      let shared = unsafe Unmanaged<SharedState>.fromOpaque(userData).takeUnretainedValue()
      var hotKeyID = EventHotKeyID()
      let err = unsafe GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
      )
      guard err == noErr, hotKeyID.signature == MacGlobalShortcutDriver.signature else {
        return OSStatus(eventNotHandledErr)
      }
      let kind = unsafe GetEventKind(event)
      let timestamp = ProcessInfo.processInfo.systemUptime
      if kind == UInt32(kEventHotKeyPressed) {
        shared.push(.chordDown(nativeID: hotKeyID.id, timestamp: timestamp))
        return noErr
      }
      if kind == UInt32(kEventHotKeyReleased) {
        shared.push(.chordUp(nativeID: hotKeyID.id, timestamp: timestamp))
        return noErr
      }
      return OSStatus(eventNotHandledErr)
    }

    @MainActor
    private static func handleFlagsChanged(state: SharedState, event: NSEvent) {
      guard let side = mapModifierSide(keyCode: event.keyCode) else { return }
      let pressed = evaluateModifierSideDown(
        side: side,
        rawModifierFlags: UInt64(event.modifierFlags.rawValue)
      )
      state.push(
        .modifierChanged(
          side: side,
          isPressed: pressed,
          timestamp: ProcessInfo.processInfo.systemUptime
        )
      )
    }

    private static func mapModifierSide(keyCode: UInt16) -> ModifierKeySide? {
      switch keyCode {
      case 56: return .leftShift
      case 60: return .rightShift
      case 59: return .leftControl
      case 62: return .rightControl
      case 58: return .leftAlt
      case 61: return .rightAlt
      case 55: return .leftMeta
      case 54: return .rightMeta
      case 63: return .function
      default: return nil
      }
    }

    private static func evalSideMask(
      _ raw: UInt64,
      side: UInt64,
      pair: UInt64,
      generic: UInt64
    ) -> Bool {
      if (raw & pair) != 0 {
        return (raw & side) != 0
      }
      return (raw & generic) != 0
    }
  }

  /// Keeps the opaque `NSEvent` monitor token on Thread 0.
  @MainActor
  private final class ShellEventMonitorTokenBox {
    private let token: Any

    init(_ token: Any) {
      self.token = token
    }

    func remove() {
      NSEvent.removeMonitor(token)
    }
  }
#endif
