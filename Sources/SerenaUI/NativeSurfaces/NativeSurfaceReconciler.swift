package import SerenaCore
package import SerenaHostSPI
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
    var lastPlacement: NativeSurfacePlacement?
  }

  private struct State: Sendable {
    var bindings: [NativeSurfaceID: BindingEntry] = [:]
    var pendingCommands: [@Sendable () -> Void] = []
    var isClosed: Bool = false
    var parentDescriptor: NativeSurfaceDescriptor?
  }

  private let state: Mutex<State>
  private let wakeHandle: (any WindowWakeHandle)?

  package init(
    wakeHandle: (any WindowWakeHandle)? = nil, parentDescriptor: NativeSurfaceDescriptor? = nil
  ) {
    self.wakeHandle = wakeHandle
    state = Mutex(State(parentDescriptor: parentDescriptor))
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
    state.withLock { !$0.isClosed && !$0.pendingCommands.isEmpty }
  }

  /// Binds `(driver, handle)` to `id`. Destroys any replaced handle or immediately destroys
  /// `handle` if this reconciler has already been closed during window teardown.
  package func bind(
    id: NativeSurfaceID,
    driver: any NativeSurfaceDriver,
    handle: EmbeddedSurfaceHandle
  ) {
    guard handle.isValid else { return }
    let staleToDestroy: (driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle)? =
      state.withLock { current in
        if current.isClosed {
          return (driver, handle)
        }
        let previous = current.bindings[id]
        current.bindings[id] = BindingEntry(driver: driver, handle: handle, lastPlacement: nil)
        if let previous, previous.handle != handle || previous.driver !== driver {
          return (previous.driver, previous.handle)
        }
        return nil
      }
    if let staleToDestroy {
      staleToDestroy.driver.destroySurface(staleToDestroy.handle)
    }
  }

  /// Removes `id` from active reconciliation, optionally destroying its driver handle outside
  /// the internal lock.
  package func unbind(id: NativeSurfaceID, destroy: Bool = false) {
    let removed = state.withLock { current in
      current.bindings.removeValue(forKey: id)
    }
    if destroy, let removed {
      removed.driver.destroySurface(removed.handle)
    }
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
    drainPendingCommands()
    let updates:
      [(driver: any NativeSurfaceDriver, handle: EmbeddedSurfaceHandle, NativeSurfacePlacement)] =
        state.withLock { current in
          guard !current.isClosed else { return [] }
          if placements.isEmpty && current.bindings.isEmpty {
            return []
          }
          var out:
            [(
              driver: any NativeSurfaceDriver,
              handle: EmbeddedSurfaceHandle,
              NativeSurfacePlacement
            )] = []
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
              out.append((entry.driver, entry.handle, placement))
            }
          }
          if seenIDs.count < current.bindings.count {
            for id in Array(current.bindings.keys) where !seenIDs.contains(id) {
              guard var entry = current.bindings[id] else { continue }
              if let previous = entry.lastPlacement, !previous.isHidden {
                var hidden = previous
                hidden.isHidden = true
                entry.lastPlacement = hidden
                current.bindings[id] = entry
                out.append((entry.driver, entry.handle, hidden))
              }
            }
          }
          return out
        }
    for (driver, handle, placement) in updates {
      driver.updatePlacement(placement, for: handle)
    }
  }

  /// Marks this reconciler closed and destroys every bound native surface outside the lock.
  package func destroyAll() {
    let remaining: [BindingEntry] = state.withLock { current in
      current.isClosed = true
      current.parentDescriptor = nil
      current.pendingCommands.removeAll(keepingCapacity: false)
      let values = Array(current.bindings.values)
      current.bindings.removeAll(keepingCapacity: false)
      return values
    }
    for entry in remaining {
      entry.driver.destroySurface(entry.handle)
    }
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
