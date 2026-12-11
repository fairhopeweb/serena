public import SerenaHostSPI
import Synchronization

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory returning the platform-native `GlobalShortcutDriver`.
public enum GlobalShortcutDriverFactory {
  public static func makeDefault() -> any GlobalShortcutDriver {
    #if os(macOS)
      return MacGlobalShortcutDriver()
    #else
      return UnsupportedGlobalShortcutDriver()
    #endif
  }
}

/// Honest `GlobalShortcutDriver` for platforms without a native global-shortcut implementation.
public struct UnsupportedGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
  public init() {}

  public func registerChord(id _: UInt32, shortcut _: GlobalShortcut) -> Bool { false }
  public func unregisterChord(id _: UInt32) {}
  public func activateModifierMonitoring() {}
  public func checkConflict(for _: GlobalShortcut) -> String? { nil }
  public func drainNativeEvents() -> [GlobalShortcutNativeEvent] { [] }
  public func setWakeHandler(_: (@Sendable () -> Void)?) {}
  public func shutdown() {}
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
