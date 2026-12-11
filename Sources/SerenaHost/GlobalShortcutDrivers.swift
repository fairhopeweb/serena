package import SerenaHostSPI
import Synchronization

/// Honest `GlobalShortcutDriver` for platforms without a native global-shortcut implementation.
package struct UnsupportedGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
  package init() {}

  package func registerChord(id _: UInt32, shortcut _: GlobalShortcut) -> Bool { false }
  package func unregisterChord(id _: UInt32) {}
  package func activateModifierMonitoring() {}
  package func checkConflict(for _: GlobalShortcut) -> String? { nil }
  package func drainNativeEvents() -> [GlobalShortcutNativeEvent] { [] }
  package func setWakeHandler(_: (@Sendable () -> Void)?) {}
  package func shutdown() {}
}

/// Deterministic mock `GlobalShortcutDriver` for headless tests across all platforms.
package final class MockGlobalShortcutDriver: GlobalShortcutDriver, Sendable {
  private struct Storage: Sendable {
    var registeredChords: [UInt32: GlobalShortcut] = [:]
    var simulatedConflicts: [GlobalShortcut: String] = [:]
    var events: [GlobalShortcutNativeEvent] = []
    var wake: (@Sendable () -> Void)?
    var modifierActivationCount: Int = 0
    var shutdownCount: Int = 0
  }

  private let storage = Mutex(Storage())

  package init() {}

  package var registeredChords: [UInt32: GlobalShortcut] {
    storage.withLock { $0.registeredChords }
  }

  package var modifierActivationCount: Int {
    storage.withLock { $0.modifierActivationCount }
  }

  package var shutdownCount: Int {
    storage.withLock { $0.shutdownCount }
  }

  package func setSimulatedConflict(_ reason: String?, for shortcut: GlobalShortcut) {
    storage.withLock { current in
      if let reason {
        current.simulatedConflicts[shortcut] = reason
      } else {
        current.simulatedConflicts.removeValue(forKey: shortcut)
      }
    }
  }

  package func injectNativeEvent(_ event: GlobalShortcutNativeEvent) {
    let wake = storage.withLock { current -> (@Sendable () -> Void)? in
      current.events.append(event)
      return current.wake
    }
    wake?()
  }

  package func registerChord(id: UInt32, shortcut: GlobalShortcut) -> Bool {
    storage.withLock { current in
      current.registeredChords[id] = shortcut
      return true
    }
  }

  package func unregisterChord(id: UInt32) {
    storage.withLock { _ = $0.registeredChords.removeValue(forKey: id) }
  }

  package func activateModifierMonitoring() {
    storage.withLock { $0.modifierActivationCount += 1 }
  }

  package func checkConflict(for shortcut: GlobalShortcut) -> String? {
    storage.withLock { $0.simulatedConflicts[shortcut] }
  }

  package func drainNativeEvents() -> [GlobalShortcutNativeEvent] {
    storage.withLock { current in
      guard !current.events.isEmpty else { return [] }
      var drained: [GlobalShortcutNativeEvent] = []
      swap(&drained, &current.events)
      return drained
    }
  }

  package func setWakeHandler(_ wake: (@Sendable () -> Void)?) {
    storage.withLock { $0.wake = wake }
  }

  package func shutdown() {
    storage.withLock { current in
      current.registeredChords.removeAll(keepingCapacity: false)
      current.events.removeAll(keepingCapacity: false)
      current.wake = nil
      current.shutdownCount += 1
    }
  }
}
