package import SerenaCore
package import SerenaHostSPI
package import SerenaLayout
private import Synchronization

/// `Mutex`-protected OS Thread-0 reconciler driving embedded native surfaces in
/// `DesktopWindowLoop`.
///
/// Tracks active `(driver, handle)` bindings keyed by `NativeSurfaceID`, applies
/// `[NativeSurfacePlacement]` diffs in `O(surfaces)` strictly when changed, drains optional
/// Thread-0 lifecycle commands, and destroys every remaining native surface cleanly on window
/// teardown without ever holding the mutex across driver FFI calls.
package final class NativeSurfaceReconciler: Sendable {
  private struct BindingEntry: Sendable {
    let driver: any NativeSurfaceDriver
    let handle: EmbeddedSurfaceHandle
    var lastPlacement: NativeSurfacePlacement? {
      didSet { driverVisible = false }
    }
    var driverVisible = false
    var focusEnabled: Bool?
    var focusEpoch: UInt64 = 0
    let lease = NativeSurfaceLease()

    func destroy() {
      driver.destroySurface(handle)
    }
  }

  private struct FocusRequest: Sendable {
    let id: NativeSurfaceID
    let attempt: Attempt
    let epoch: UInt64
    let focused: Bool
  }

  private struct State: Sendable {
    var focusRequests: [FocusRequest] = []

    var canDeliverFocus: Bool {
      focusRequests.contains { request in
        guard active[request.id] == request.attempt, let entry = bindings[request.id],
          entry.focusEpoch == request.epoch
        else { return false }
        return !request.focused || (entry.focusEnabled == true && entry.driverVisible)
      }
    }

    var bindings: [NativeSurfaceID: BindingEntry] = [:]
    var retiring: [ObjectIdentifier: Int] = [:]
    var waiting: [ObjectIdentifier: [@Sendable () -> Void]] = [:]
    var attempts = AttemptSequence()
    var active: [NativeSurfaceID: Attempt] = [:]
    var creating: [NativeSurfaceID: [@Sendable () -> Void]] = [:]
    var pendingCommands: [@Sendable () -> Void] = []
    var shortcuts: [KeyboardShortcut] = []
    var regions: [FrontChromeRegion] = []
    var regionsChanged = false
    var hasComposedRegions = false
    var isClosed: Bool = false
    var parentDescriptor: NativeSurfaceDescriptor?
  }

  private let state: Mutex<State>
  package let frontChromeLayer: NativeSurfaceHandle?
  package let monitor: (any MacScrollMonitorHandle)?
  private let wakeHandle: (any WindowWakeHandle)?

  package init(
    wakeHandle: (any WindowWakeHandle)? = nil, parentDescriptor: NativeSurfaceDescriptor? = nil,
    monitor: (any MacScrollMonitorHandle)? = nil
  ) {
    self.monitor = monitor
    self.frontChromeLayer = monitor?.frontChromeLayer
    self.wakeHandle = wakeHandle
    state = Mutex(State(parentDescriptor: parentDescriptor))
  }

  package func presentChrome(_ regions: [FrontChromeRegion]) {
    let changed = state.withLock {
      guard !$0.isClosed, $0.regions != regions else { return false }
      $0.regions = regions
      $0.regionsChanged = true
      $0.hasComposedRegions = true
      return true
    }
    if changed { wakeHandle?.wake() }
  }

  private func composeForeground(placementChanged: Bool) {
    typealias Batch = (regions: [FrontChromeRegion], entries: [BindingEntry])
    let batch = state.withLock { current -> Batch? in
      guard !current.isClosed, current.hasComposedRegions,
        current.regionsChanged || placementChanged
      else { return nil }
      current.regionsChanged = false
      return (current.regions, Array(current.bindings.values))
    }
    guard let batch else { return }
    for entry in batch.entries {
      guard let driver = entry.driver as? any NativeChildCompositor,
        let placement = entry.lastPlacement, placement.isEffectivelyVisible
      else { continue }
      entry.lease.use {
        driver.compose(batch.regions, over: placement, for: entry.handle)
      }
    }
  }

  internal func registerShortcuts(_ shortcuts: [KeyboardShortcut]) {
    guard let monitor else { return }
    let changed = state.withLock {
      guard !$0.isClosed, $0.shortcuts != shortcuts else { return false }
      $0.shortcuts = shortcuts
      return true
    }
    guard changed else { return }
    enqueueThread0Command {
      if shortcuts.isEmpty {
        monitor.matchShortcuts(nil)
      } else {
        monitor.matchShortcuts { event in shortcuts.contains { $0.matches(event) } }
      }
    }
  }

  /// Borrowed until window teardown. X11 requires the display and XID as a pair.
  /// Drivers must keep both on the window thread and release children before close.
  package var parentDescriptor: NativeSurfaceDescriptor? {
    state.withLock { $0.parentDescriptor }
  }

  package var parentWindow: NativeSurfaceHandle? {
    Self.resolveParentWindowHandle(from: parentDescriptor)
  }

  /// Number of currently bound embedded native surfaces.
  package var activeSurfaceCount: Int {
    state.withLock { $0.bindings.count }
  }

  /// Whether any deferred OS Thread-0 surface lifecycle commands await execution.
  package var hasPendingCommands: Bool {
    state.withLock {
      !$0.isClosed && (!$0.pendingCommands.isEmpty || $0.regionsChanged || $0.canDeliverFocus)
    }
  }

  internal var isClosed: Bool { state.withLock { $0.isClosed } }

  internal func beginMount(
    id: NativeSurfaceID, driver: any NativeSurfaceDriver, wake: @escaping @Sendable () -> Void
  ) -> Attempt? {
    state.withLock {
      guard !$0.isClosed, $0.creating[id] == nil else { return nil }
      let key = ObjectIdentifier(driver)
      if $0.retiring[key] != nil {
        $0.waiting[key, default: []].append(wake)
        return nil
      }
      let token = $0.attempts.next()
      $0.active[id] = token
      $0.creating[id] = []
      return token
    }
  }

  internal func isCurrent(id: NativeSurfaceID, attempt: Attempt) -> Bool {
    state.withLock { $0.active[id] == attempt && $0.bindings[id] != nil }
  }

  /// Stage creation operations until bind succeeds. Test the fence again on Thread 0,
  /// including when an earlier command in the same drain retired this handle.
  internal func enqueue(
    id: NativeSurfaceID, attempt: Attempt,
    _ body: @escaping @Sendable (any NativeSurfaceDriver, EmbeddedSurfaceHandle) -> Void
  ) {
    let command: @Sendable () -> Void = { [weak self] in
      guard
        let entry = self?.state.withLock({
          $0.active[id] == attempt ? $0.bindings[id] : nil
        })
      else { return }
      entry.lease.use { body(entry.driver, entry.handle) }
    }
    let ready = state.withLock {
      guard $0.active[id] == attempt else { return false }
      if $0.creating[id] != nil {
        $0.creating[id]?.append(command)
        return false
      }
      $0.pendingCommands.append(command)
      return true
    }
    if ready { wakeHandle?.wake() }
  }

  /// Binds `(driver, handle)` to `id`. Destroys any replaced handle or immediately destroys
  /// `handle` if this reconciler has already been closed during window teardown.
  package func bind(
    id: NativeSurfaceID,
    driver: any NativeSurfaceDriver,
    handle: EmbeddedSurfaceHandle
  ) {
    guard handle.isValid else { return }
    var shouldWake = false
    let stale = state.withLock { current -> BindingEntry? in
      let entry = BindingEntry(driver: driver, handle: handle)
      guard !current.isClosed else { return entry }
      let previous = current.bindings[id]
      if let commands = current.creating.removeValue(forKey: id) {
        current.pendingCommands.append(contentsOf: commands)
        shouldWake = !commands.isEmpty
      } else if previous?.handle != handle || previous?.driver !== driver {
        current.active[id] = nil
      }
      guard previous?.handle != handle || previous?.driver !== driver else { return nil }
      current.bindings[id] = entry
      guard let previous, previous.lease.retire(afterUse: previous.destroy) else { return nil }
      return previous
    }
    if shouldWake { wakeHandle?.wake() }
    stale?.destroy()
  }

  /// Drop discarded creation commands after unlocking. User captures may reenter
  /// this reconciler during deinitialization.
  @discardableResult
  package func unbind(id: NativeSurfaceID, destroy: Bool = false) -> Bool {
    var discarded: [@Sendable () -> Void]?
    var idle: BindingEntry?
    let removed = state.withLock { current in
      current.active[id] = nil
      current.focusRequests.removeAll { $0.id == id }
      discarded = current.creating.removeValue(forKey: id)
      guard let entry = current.bindings.removeValue(forKey: id) else { return false }
      if entry.lease.retire(afterUse: { if destroy { entry.destroy() } }) {
        idle = entry
      }
      return true
    }
    withExtendedLifetime(discarded) {}
    if destroy { idle?.destroy() }
    return removed
  }

  /// Enqueues an OS Thread-0 lifecycle command (such as macOS `WKWebView` creation or navigation)
  /// and wakes Thread 0 strictly outside the mutex.
  package func enqueueThread0Command(_ command: @escaping @Sendable () -> Void) {
    let shouldWake = state.withLock { current -> Bool in
      guard !current.isClosed else { return false }
      current.pendingCommands.append(command)
      return true
    }
    if shouldWake {
      wakeHandle?.wake()
    }
  }

  /// Executes all queued OS Thread-0 lifecycle commands outside the internal lock.
  package func drainPendingCommands() {
    drainLifecycleCommands()
    deliverFocus()
  }

  private func drainLifecycleCommands() {
    let commands: [@Sendable () -> Void] = state.withLock { current in
      guard !current.isClosed, !current.pendingCommands.isEmpty else { return [] }
      var drained: [@Sendable () -> Void] = []
      swap(&drained, &current.pendingCommands)
      return drained
    }
    for command in commands {
      command()
    }
  }

  /// Applies `[NativeSurfacePlacement]` diffs in `O(surfaces)` on OS Thread 0, calling
  /// `driver.updatePlacement(_:for:)` strictly when a surface's placement changed.
  package func reconcile(_ placements: [NativeSurfacePlacement]) {
    drainLifecycleCommands()
    let updates = state.withLock { current -> [(BindingEntry, NativeSurfacePlacement)] in
      guard !current.isClosed else { return [] }
      if placements.isEmpty && current.bindings.isEmpty {
        return []
      }
      var out: [(BindingEntry, NativeSurfacePlacement)] = []
      var seenIDs: Set<NativeSurfaceID> = []
      if !placements.isEmpty {
        seenIDs.reserveCapacity(placements.count)
      }
      for placement in placements {
        seenIDs.insert(placement.id)
        guard var entry = current.bindings[placement.id] else { continue }
        if entry.lastPlacement != placement {
          entry.lastPlacement = placement
          current.bindings[placement.id] = entry
          out.append((entry, placement))
        }
      }
      if !current.bindings.isEmpty {
        for id in Array(current.bindings.keys) where !seenIDs.contains(id) {
          guard var entry = current.bindings[id] else { continue }
          if let previous = entry.lastPlacement, !previous.isHidden {
            var hidden = previous
            hidden.isHidden = true
            entry.lastPlacement = hidden
            current.bindings[id] = entry
            out.append((entry, hidden))
          }
        }
      }
      return out
    }
    for (entry, placement) in updates { apply(placement, to: entry) }
    deliverFocus()
    monitor?.configureSurfaces(placements)
    composeForeground(placementChanged: !updates.isEmpty)
  }

  /// Marks this reconciler closed and destroys every bound native surface outside the lock.
  package func destroyAll() {
    var discarded = State(isClosed: true)
    var idle: [BindingEntry] = []
    state.withLock { current in
      swap(&current, &discarded)
      for entry in discarded.bindings.values where entry.lease.retire(afterUse: entry.destroy) {
        idle.append(entry)
      }
    }
    withExtendedLifetime(discarded) {}
    for entry in idle { entry.destroy() }
  }

  /// Extracts a parent-window `NativeSurfaceHandle` suitable for `NativeSurfaceDriver` from an
  /// optional swapchain `NativeSurfaceDescriptor`.
  ///
  /// Returns `nil` for `.metalLayer` (macOS expects an `NSWindow*` or `nil`, not a `CAMetalLayer*`)
  /// and X11 handle pairs.
  package static func resolveParentWindowHandle(
    from descriptor: NativeSurfaceDescriptor?
  ) -> NativeSurfaceHandle? {
    guard let descriptor else { return nil }
    switch descriptor {
    case .win32(_, let hwnd):
      return hwnd.isNull ? nil : hwnd
    case .wayland(_, let surface):
      return surface.isNull ? nil : surface
    case .androidNativeWindow(let window):
      return window.isNull ? nil : window
    case .metalLayer, .xlib, .xcb:
      return nil
    }
  }
}

extension NativeSurfaceReconciler {
  /// The child starts hidden until its asynchronous setup completes. Replay the latest
  /// geometry on the window thread even if the parent has no further layout changes.
  package func replayPlacement(id: NativeSurfaceID, driver: any NativeSurfaceDriver) {
    let current = state.withLock { $0.bindings[id] }
    guard let current, current.driver === driver, let placement = current.lastPlacement else {
      return
    }
    enqueueThread0Command { [weak self, weak lease = current.lease] in
      guard let self, let lease, let active = self.state.withLock({ $0.bindings[id] }),
        active.lease === lease, active.lastPlacement == placement
      else { return }
      apply(placement, to: active)
    }
  }

  /// A detached child can return to exactly the same location. Its driver still needs
  /// the first placement of that mount to make the child visible.
  package func forgetPlacement(id: NativeSurfaceID, driver: any NativeSurfaceDriver) {
    state.withLock { current in
      if current.bindings[id]?.driver === driver { current.bindings[id]?.lastPlacement = nil }
    }
  }

  /// Placement batches are recorded before the driver is called. Only an applied
  /// placement can authorize focus, including during reentrant command drains.
  private func apply(_ placement: NativeSurfacePlacement, to entry: BindingEntry) {
    entry.lease.use {
      entry.driver.updatePlacement(placement, for: entry.handle)
      guard placement.isEffectivelyVisible else { return }
      state.withLock { current in
        guard current.bindings[placement.id]?.lease === entry.lease,
          current.bindings[placement.id]?.lastPlacement == placement
        else { return }
        current.bindings[placement.id]?.driverVisible = true
      }
    }
  }

  /// Fence focus at the AppActor commit, before Thread 0 drains its command queue.
  /// An intervening hide invalidates requests even if the page is already visible again.
  internal func updateFocusVisibility(_ placements: [NativeSurfacePlacement]) {
    let (resign, wake) = state.withLock { current -> ([(NativeSurfaceID, Attempt)], Bool) in
      var resign: [(NativeSurfaceID, Attempt)] = []
      for placement in placements {
        let id = placement.id
        guard let active = current.active[id], var entry = current.bindings[id],
          entry.focusEnabled != placement.isEffectivelyVisible
        else { continue }
        if !placement.isEffectivelyVisible {
          entry.focusEpoch &+= 1
          current.focusRequests.removeAll { $0.id == id }
          if entry.focusEnabled == true { resign.append((id, active)) }
        }
        entry.focusEnabled = placement.isEffectivelyVisible
        current.bindings[id] = entry
      }
      return (resign, current.canDeliverFocus)
    }
    if wake { wakeHandle?.wake() }
    for (id, attempt) in resign {
      enqueue(id: id, attempt: attempt) { driver, handle in driver.setFocused(false, for: handle) }
    }
  }

  internal func requestFocus(id: NativeSurfaceID, attempt: Attempt, focused: Bool) {
    let generation = state.withLock { current -> UInt64? in
      guard current.active[id] == attempt,
        !focused || current.bindings[id]?.focusEnabled != false
      else { return nil }
      // A parked request may become deliverable before the resignation command runs.
      if !focused { current.focusRequests.removeAll { $0.id == id && $0.attempt == attempt } }
      return current.bindings[id]?.focusEpoch ?? 0
    }
    guard let epoch = generation else { return }
    let request = FocusRequest(id: id, attempt: attempt, epoch: epoch, focused: focused)
    enqueue(id: id, attempt: attempt) { [weak self] _, _ in
      self?.state.withLock { $0.focusRequests.append(request) }
    }
  }

  /// An initial wake can precede both the app commit and the native placement.
  /// Park an unapplied request without continuously waking the window. A later
  /// resignation supersedes it. Recheck the mount and visibility after each callback.
  private func deliverFocus() {
    let requests = state.withLock { current in
      var drained: [FocusRequest] = []
      swap(&drained, &current.focusRequests)
      return drained
    }
    for request in requests {
      let entry = state.withLock { current -> BindingEntry? in
        let id = request.id
        guard current.active[id] == request.attempt, let entry = current.bindings[id],
          entry.focusEpoch == request.epoch
        else { return nil }
        current.focusRequests.removeAll { $0.id == id }
        if request.focused && (entry.focusEnabled != true || !entry.driverVisible) {
          if entry.focusEnabled != false { current.focusRequests.append(request) }
          return nil
        }
        return entry
      }
      guard let entry else { continue }
      entry.lease.use { entry.driver.setFocused(request.focused, for: entry.handle) }
    }
  }

  /// Do not recycle a driver's handles while an old operation still holds one.
  /// Idle mounts dismantle on the current actor as usual. A busy one schedules
  /// dismantle back on AppActor from its last user, then wakes any blocked remounts.
  @AppActor
  internal func dismantle(
    id: NativeSurfaceID, action: @escaping @AppActor @Sendable () -> Void
  ) {
    let idle = state.withLock { current in
      current.active[id] = nil
      current.focusRequests.removeAll { $0.id == id }
      guard let entry = current.bindings.removeValue(forKey: id) else { return false }
      let key = ObjectIdentifier(entry.driver)
      let immediate = entry.lease.retire { [self] in
        Task { @AppActor in
          action()
          finishDismantle(key)
        }
      }
      if !immediate { current.retiring[key, default: 0] += 1 }
      return immediate
    }
    if idle { action() }
  }

  private func finishDismantle(_ key: ObjectIdentifier) {
    let callbacks = state.withLock { current -> [@Sendable () -> Void] in
      guard let count = current.retiring[key] else { return [] }
      guard count == 1 else {
        current.retiring[key] = count - 1
        return []
      }
      current.retiring[key] = nil
      return current.waiting.removeValue(forKey: key) ?? []
    }
    for wake in callbacks { wake() }
  }
}
