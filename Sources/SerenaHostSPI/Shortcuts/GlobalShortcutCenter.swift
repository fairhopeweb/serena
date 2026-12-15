internal import SerenaCore
import Synchronization

/// Cross-platform global shortcut registry supporting chord hotkeys, hold-to-talk, modifier
/// double-press gestures, OS conflict probing, Thread-0 marshalling for `@AppActor` callers, and
/// thread-safe event draining.
public final class GlobalShortcutCenter: Sendable {
  private struct ChordRegistration: Sendable {
    let id: String
    let nativeID: UInt32
    let shortcut: GlobalShortcut
    var machineState: GlobalShortcutHoldMachine.State = .idle
    var sequence = AttemptSequence()
    let handler: @Sendable (GlobalShortcutEvent) -> Void
  }

  private struct ModifierRegistration: Sendable {
    let id: String
    let trigger: GlobalModifierTrigger
    var machineState: GlobalShortcutHoldMachine.State = .idle
    var sequence = AttemptSequence()
    var pendingExpiry: (attempt: Attempt, due: Double)?
    let handler: @Sendable (GlobalShortcutEvent) -> Void
  }

  private enum PendingDriverOp: Sendable {
    case registerChord(nativeID: UInt32, shortcut: GlobalShortcut)
    case unregisterChord(nativeID: UInt32)
    case activateModifiers
  }

  private struct Storage: Sendable {
    var nextNativeID: UInt32 = 1
    var chordsByID: [String: ChordRegistration] = [:]
    var idByNativeID: [UInt32: String] = [:]
    var modifiersByID: [String: ModifierRegistration] = [:]
    var pendingDriverOps: [PendingDriverOp] = []
    var eventQueue: [GlobalShortcutEvent] = []
    var wakeHandler: (@Sendable () -> Void)?
    var deferDriverCallsToPoll: Bool = false
    var isShutDown: Bool = false
  }

  package let driver: any GlobalShortcutDriver
  private let storage = Mutex(Storage())

  package init(
    driver: any GlobalShortcutDriver = DesktopShellDriverRegistry.makeGlobalShortcutDriver()
  ) {
    self.driver = driver
  }

  deinit {
    shutdown()
  }

  /// Defers native driver registration/unregistration onto OS Thread 0 (`pollEvents`) so calls
  /// from `@AppActor` views using `@Environment(\.globalShortcuts)` run safely on Thread 0.
  package func enableThread0Marshalling(_ enabled: Bool = true) {
    storage.withLock { $0.deferDriverCallsToPoll = enabled }
  }

  /// Registers a thread-safe wake callback signaled whenever a native global shortcut arrives or
  /// a deferred registration requires OS Thread 0 flushing.
  package func setWakeHandler(_ handler: (@Sendable () -> Void)?) {
    storage.withLock { $0.wakeHandler = handler }
    driver.setWakeHandler(handler)
  }

  /// Checks whether `shortcut` conflicts with an OS-reserved system hotkey (e.g. macOS Spotlight).
  public func checkConflict(
    for shortcut: GlobalShortcut,
    id: String = ""
  ) -> GlobalShortcutConflict? {
    guard let reason = driver.checkConflict(for: shortcut) else { return nil }
    return GlobalShortcutConflict(id: id, shortcut: shortcut, reason: reason)
  }

  /// Registers a chord hotkey. Returns `true` if registered (or queued for Thread-0 registration).
  @discardableResult
  public func register(
    id: String,
    shortcut: GlobalShortcut,
    handler: @escaping @Sendable (GlobalShortcutEvent) -> Void = { _ in }
  ) -> Bool {
    guard !id.isEmpty else { return false }
    let plan = storage.withLock {
      current -> (old: UInt32?, assigned: UInt32, deferred: Bool, wake: (@Sendable () -> Void)?)? in
      guard !current.isShutDown else { return nil }
      let previous = current.chordsByID[id]?.nativeID
      let assigned = current.nextNativeID
      current.nextNativeID = assigned == .max ? 1 : assigned &+ 1
      if current.deferDriverCallsToPoll {
        if let old = previous {
          current.idByNativeID.removeValue(forKey: old)
          current.pendingDriverOps.append(.unregisterChord(nativeID: old))
        }
        current.chordsByID[id] = ChordRegistration(
          id: id, nativeID: assigned, shortcut: shortcut, handler: handler
        )
        current.idByNativeID[assigned] = id
        current.pendingDriverOps.append(.registerChord(nativeID: assigned, shortcut: shortcut))
        return (previous, assigned, true, current.wakeHandler)
      }
      return (previous, assigned, false, nil)
    }
    guard let plan else { return false }
    if plan.deferred {
      plan.wake?()
      return true
    }
    if let oldNativeID = plan.old {
      driver.unregisterChord(id: oldNativeID)
    }
    guard driver.registerChord(id: plan.assigned, shortcut: shortcut) else { return false }
    storage.withLock { current in
      if let old = plan.old { current.idByNativeID.removeValue(forKey: old) }
      current.chordsByID[id] = ChordRegistration(
        id: id, nativeID: plan.assigned, shortcut: shortcut, handler: handler
      )
      current.idByNativeID[plan.assigned] = id
    }
    return true
  }

  /// Registers a side-specific modifier trigger (`.hold`, `.doubleTap`, `.doubleTapAndHold`) and
  /// activates native modifier monitoring even when no chord hotkeys are registered.
  public func registerModifier(
    id: String,
    trigger: GlobalModifierTrigger,
    handler: @escaping @Sendable (GlobalShortcutEvent) -> Void = { _ in }
  ) {
    guard !id.isEmpty else { return }
    let (deferred, wake): (Bool, (@Sendable () -> Void)?) = storage.withLock { current in
      guard !current.isShutDown else { return (true, nil) }
      current.modifiersByID[id] = ModifierRegistration(
        id: id, trigger: trigger, handler: handler
      )
      if current.deferDriverCallsToPoll {
        current.pendingDriverOps.append(.activateModifiers)
        return (true, current.wakeHandler)
      }
      return (false, nil)
    }
    if deferred {
      wake?()
    } else {
      driver.activateModifierMonitoring()
    }
  }

  /// Unregisters either a chord shortcut or a modifier trigger by `id`.
  public func unregister(id: String) {
    let outcome = storage.withLock {
      current -> (nativeID: UInt32?, deferred: Bool, wake: (@Sendable () -> Void)?) in
      current.modifiersByID.removeValue(forKey: id)
      guard let removed = current.chordsByID.removeValue(forKey: id) else {
        return (nil, false, nil)
      }
      current.idByNativeID.removeValue(forKey: removed.nativeID)
      if current.deferDriverCallsToPoll {
        current.pendingDriverOps.append(.unregisterChord(nativeID: removed.nativeID))
        return (removed.nativeID, true, current.wakeHandler)
      }
      return (removed.nativeID, false, nil)
    }
    if outcome.deferred {
      outcome.wake?()
    } else if let removedNativeID = outcome.nativeID {
      driver.unregisterChord(id: removedNativeID)
    }
  }

  /// Flushes any Thread-0 marshalled registrations, drains native shortcut events, advances state
  /// machines, invokes handlers, and returns emitted `GlobalShortcutEvent`s.
  @discardableResult
  package func pollEvents(now: Double = 0.0, deliver: (() -> Void) -> Void = { $0() })
    -> [GlobalShortcutEvent]
  {
    flushPendingDriverOps()
    let nativeEvents = driver.drainNativeEvents()
    var dispatched: [(GlobalShortcutEvent, @Sendable (GlobalShortcutEvent) -> Void)] = []
    let drained = storage.withLock { current -> [GlobalShortcutEvent] in
      for native in nativeEvents {
        Self.processNativeEvent(native, in: &current, dispatched: &dispatched)
      }
      Self.expireModifierWindows(now: now, in: &current)
      let out = current.eventQueue
      current.eventQueue.removeAll(keepingCapacity: true)
      return out
    }
    for (event, handler) in dispatched {
      deliver { handler(event) }
    }
    return drained
  }

  /// Shuts down the backing OS shortcut driver and clears all registrations (idempotent).
  package func shutdown() {
    let nativeIDs: [UInt32]? = storage.withLock { current in
      guard !current.isShutDown else { return nil }
      current.isShutDown = true
      let ids = Array(current.idByNativeID.keys)
      current.chordsByID.removeAll(keepingCapacity: false)
      current.idByNativeID.removeAll(keepingCapacity: false)
      current.modifiersByID.removeAll(keepingCapacity: false)
      current.pendingDriverOps.removeAll(keepingCapacity: false)
      current.eventQueue.removeAll(keepingCapacity: false)
      current.wakeHandler = nil
      return ids
    }
    guard let nativeIDs else { return }
    for nativeID in nativeIDs {
      driver.unregisterChord(id: nativeID)
    }
    driver.setWakeHandler(nil)
    driver.shutdown()
  }

  private func flushPendingDriverOps() {
    let ops = storage.withLock { current -> [PendingDriverOp] in
      guard !current.isShutDown, !current.pendingDriverOps.isEmpty else { return [] }
      var drained: [PendingDriverOp] = []
      swap(&drained, &current.pendingDriverOps)
      return drained
    }
    for op in ops {
      switch op {
      case .registerChord(let nativeID, let shortcut):
        _ = driver.registerChord(id: nativeID, shortcut: shortcut)
      case .unregisterChord(let nativeID):
        driver.unregisterChord(id: nativeID)
      case .activateModifiers:
        driver.activateModifierMonitoring()
      }
    }
  }
}

extension GlobalShortcutCenter {
  private static func processNativeEvent(
    _ native: GlobalShortcutNativeEvent,
    in current: inout Storage,
    dispatched: inout [(GlobalShortcutEvent, @Sendable (GlobalShortcutEvent) -> Void)]
  ) {
    switch native {
    case .chordDown(let nativeID, let ts):
      guard let id = current.idByNativeID[nativeID], var reg = current.chordsByID[id] else {
        return
      }
      let effects = GlobalShortcutHoldMachine.step(
        state: &reg.machineState, sequence: &reg.sequence, event: .chordDown(id: id, timestamp: ts)
      )
      current.chordsByID[id] = reg
      collectEffects(
        effects, handler: reg.handler, queue: &current.eventQueue, dispatched: &dispatched
      )

    case .chordUp(let nativeID, let ts):
      guard let id = current.idByNativeID[nativeID], var reg = current.chordsByID[id] else {
        return
      }
      let effects = GlobalShortcutHoldMachine.step(
        state: &reg.machineState, sequence: &reg.sequence, event: .chordUp(id: id, timestamp: ts)
      )
      current.chordsByID[id] = reg
      collectEffects(
        effects, handler: reg.handler, queue: &current.eventQueue, dispatched: &dispatched
      )

    case .modifierChanged(let side, let isPressed, let ts):
      for id in current.modifiersByID.keys {
        guard var reg = current.modifiersByID[id], reg.trigger.side == side else { continue }
        let ev: GlobalShortcutHoldMachine.Event =
          isPressed
          ? .modifierDown(
            id: id, side: side, mode: reg.trigger.mode,
            window: reg.trigger.doubleTapWindowSeconds, timestamp: ts
          )
          : .modifierUp(id: id, side: side, timestamp: ts)
        let effects = GlobalShortcutHoldMachine.step(
          state: &reg.machineState, sequence: &reg.sequence, event: ev
        )
        applyModifierEffects(
          effects, reg: &reg, queue: &current.eventQueue, dispatched: &dispatched
        )
        current.modifiersByID[id] = reg
      }

    case .interveningKeyDown(let ts):
      for id in current.modifiersByID.keys {
        guard var reg = current.modifiersByID[id] else { continue }
        let effects = GlobalShortcutHoldMachine.step(
          state: &reg.machineState, sequence: &reg.sequence,
          event: .interveningKeyDown(timestamp: ts)
        )
        applyModifierEffects(
          effects, reg: &reg, queue: &current.eventQueue, dispatched: &dispatched
        )
        current.modifiersByID[id] = reg
      }
    }
  }

  private static func expireModifierWindows(now: Double, in current: inout Storage) {
    guard now.isFinite && now > 0.0 else { return }
    for id in current.modifiersByID.keys {
      guard var reg = current.modifiersByID[id], let pending = reg.pendingExpiry,
        now >= pending.due
      else {
        continue
      }
      _ = GlobalShortcutHoldMachine.step(
        state: &reg.machineState,
        sequence: &reg.sequence,
        event: .windowExpired(attempt: pending.attempt, now: now)
      )
      reg.pendingExpiry = nil
      current.modifiersByID[id] = reg
    }
  }

  private static func applyModifierEffects(
    _ effects: Effects<GlobalShortcutHoldMachine.Effect>,
    reg: inout ModifierRegistration,
    queue: inout [GlobalShortcutEvent],
    dispatched: inout [(GlobalShortcutEvent, @Sendable (GlobalShortcutEvent) -> Void)]
  ) {
    effects.forEachEffect { effect in
      switch effect {
      case .emitPressed(let id, let ts):
        let ev = GlobalShortcutEvent.pressed(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, reg.handler))
      case .emitReleased(let id, let ts):
        let ev = GlobalShortcutEvent.released(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, reg.handler))
      case .emitTriggered(let id, let ts):
        let ev = GlobalShortcutEvent.triggered(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, reg.handler))
      case .scheduleWindowExpiry(let attempt, let due):
        reg.pendingExpiry = (attempt, due)
      case .cancelWindowExpiry(let attempt):
        if reg.pendingExpiry?.attempt == attempt {
          reg.pendingExpiry = nil
        }
      }
    }
  }

  private static func collectEffects(
    _ effects: Effects<GlobalShortcutHoldMachine.Effect>,
    handler: @escaping @Sendable (GlobalShortcutEvent) -> Void,
    queue: inout [GlobalShortcutEvent],
    dispatched: inout [(GlobalShortcutEvent, @Sendable (GlobalShortcutEvent) -> Void)]
  ) {
    effects.forEachEffect { effect in
      switch effect {
      case .emitPressed(let id, let ts):
        let ev = GlobalShortcutEvent.pressed(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, handler))
      case .emitReleased(let id, let ts):
        let ev = GlobalShortcutEvent.released(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, handler))
      case .emitTriggered(let id, let ts):
        let ev = GlobalShortcutEvent.triggered(id: id, timestamp: ts)
        queue.append(ev)
        dispatched.append((ev, handler))
      case .scheduleWindowExpiry, .cancelWindowExpiry:
        break
      }
    }
  }
}
