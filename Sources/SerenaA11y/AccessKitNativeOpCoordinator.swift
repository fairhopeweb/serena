internal import CAccessKit
private import SerenaCore
package import SerenaLayout

/// The condition lock protects every access to `slot` after initialization. Waits release
/// the mutex without an outstanding `inout` access to `slot`.
/// Only the phase owner uses the native handle outside the lock, retaining the library and
/// adapter through FFI. Reentrant detach or close leaves teardown to that same owner.
@safe
internal final class AccessKitNativeOpCoordinator: @unchecked Sendable {
  struct Library: Sendable {
    let box: AccessKitLibraryBox
    let procs: AccessKitNativeProcs
  }

  enum Phase {
    case idle(AccessKitNativeAdapterBox?)
    case attaching(UInt64)
    case delivering(UInt64, AccessKitNativeAdapterBox)
    case detaching(UInt64)
    case closing(UInt64)
    case closed

    var owner: UInt64? {
      switch self {
      case .idle, .closed: nil
      case .attaching(let id), .delivering(let id, _), .detaching(let id), .closing(let id): id
      }
    }

    var adapter: AccessKitNativeAdapterBox? {
      switch self {
      case .idle(let adapter): adapter
      case .delivering(_, let adapter): adapter
      default: nil
      }
    }

    var isClosed: Bool {
      switch self {
      case .closing, .closed: true
      default: false
      }
    }
  }

  struct Slot {
    var phase: Phase = .idle(nil)
    var library: Library?
    var actionCallback: AccessKitActionCallback?
    var nativeDeliveryCount: UInt64 = 0

    var libraryBox: AccessKitLibraryBox? { library?.box }
    var nativeProcs: AccessKitNativeProcs? { library?.procs }
  }

  private let condition = OSConditionLock()
  private var slot: Slot

  init(loaded: AccessKitLibraryLoader.LoadedLibrary, onAction: AccessKitActionCallback?) {
    self.slot = Slot(actionCallback: onAction)
    if let box = loaded.libraryBox, let procs = loaded.nativeProcs {
      slot.library = Library(box: box, procs: procs)
    }
  }

  func withLock<R>(_ body: (inout Slot) -> R) -> R {
    condition.withLock { body(&slot) }
  }

  /// Reentrant calls see the active phase; only an idle caller can start a new operation.
  func withTurn<R>(_ body: (inout Slot, UInt64) -> R) -> R {
    let thread = NativeWorker.currentThreadID
    return condition.withLock {
      while let owner = slot.phase.owner, owner != thread, !slot.phase.isClosed {
        condition.wait()
      }
      return body(&slot, thread)
    }
  }

  /// Close fences new operations and callbacks together, even when another thread owns the FFI.
  /// Only that owner may finish the teardown; a reentrant close must never wait for itself.
  func close() {
    let thread = NativeWorker.currentThreadID
    var callback: AccessKitActionCallback?
    let work = withLock { slot -> (Library, AccessKitNativeAdapterBox?)? in
      guard !slot.phase.isClosed else { return nil }
      swap(&callback, &slot.actionCallback)
      if let owner = slot.phase.owner {
        slot.phase = .closing(owner)
        return nil
      }
      guard let library = slot.library else {
        slot.phase = .closed
        return nil
      }
      let adapter = slot.phase.adapter
      slot.phase = .closing(thread)
      return (library, adapter)
    }
    // A callback capture's deinitializer can reenter the driver.
    withExtendedLifetime(callback) {}
    if let (library, adapter) = work {
      finish(library, retaining: adapter)
      return
    }
    condition.withLock {
      while case .closing(let owner) = slot.phase, owner != thread {
        condition.wait()
      }
    }
  }

  /// Atomically publish the candidate or keep ownership through a deferred free. No other
  /// thread can observe the adapter once teardown starts, even if `freeAdapter` calls back.
  @discardableResult
  func finish(
    _ library: Library,
    retaining adapter: AccessKitNativeAdapterBox?,
    delivered: Bool = false
  ) -> Bool {
    let accepted = withLock { slot in
      if delivered { slot.nativeDeliveryCount &+= 1 }
      switch slot.phase {
      case .attaching, .delivering:
        slot.phase = .idle(adapter)
        condition.broadcast()
        return true
      case .detaching, .closing:
        return false
      case .idle, .closed:
        preconditionFailure("No native operation in progress")
      }
    }
    if accepted { return adapter != nil }
    if let adapter {
      AccessKitNativeDelivery.freeAdapter(adapter, libraryBox: library.box, procs: library.procs)
    }
    withExtendedLifetime(library) {
      withLock { slot in
        if case .closing = slot.phase {
          slot.library = nil
          slot.phase = .closed
        } else {
          slot.phase = .idle(nil)
        }
        condition.broadcast()
      }
    }
    return false
  }
}

extension AccessKitLiveDriver {
  /// Attaches a live platform OS accessibility adapter and routes its actions to the driver.
  @discardableResult
  package func attachNativeAdapter(
    windowHandle: UInt = 0,
    initialUpdate: AccessKitEncodedUpdate? = nil
  ) -> Bool {
    let work = nativeOpLock.withTurn {
      slot, thread -> (AccessKitNativeOpCoordinator.Library, AccessKitNativeAdapterBox?)? in
      guard case .idle(let previous) = slot.phase, let library = slot.library else { return nil }
      slot.phase = .attaching(thread)
      return (library, previous)
    }
    guard let (library, previous) = work else { return false }
    if let previous {
      AccessKitNativeDelivery.freeAdapter(previous, libraryBox: library.box, procs: library.procs)
    }
    guard case .attaching = nativeOpLock.withLock({ $0.phase }) else {
      return nativeOpLock.finish(library, retaining: nil)
    }
    let created = AccessKitNativeDelivery.createAdapter(
      driver: self,
      windowHandle: windowHandle,
      initialUpdate: initialUpdate,
      libraryBox: library.box,
      procs: library.procs
    )
    return nativeOpLock.finish(library, retaining: created)
  }

  /// Detaches any attached native OS accessibility adapter without unloading the library.
  package func detachNativeAdapter() {
    let work = nativeOpLock.withTurn {
      slot, thread -> (AccessKitNativeOpCoordinator.Library, AccessKitNativeAdapterBox)? in
      switch slot.phase {
      case .idle(let adapter?):
        guard let library = slot.library else { return nil }
        slot.phase = .detaching(thread)
        return (library, adapter)
      case .attaching, .delivering:
        slot.phase = .detaching(thread)
      case .idle(nil), .detaching, .closing, .closed:
        break
      }
      return nil
    }
    if let (library, adapter) = work {
      nativeOpLock.finish(library, retaining: adapter)
    }
  }

  /// Counts a delivery only when the native OS adapter executes the tree update factory.
  @discardableResult
  package func deliverUpdate(
    _ update: AccessKitEncodedUpdate, tree: SemanticTree? = nil
  ) -> Bool {
    withAttachedAdapter { library, adapter in
      adapter.callbacks.publish(update, tree: tree)
      return AccessKitNativeDelivery.pushUpdate(
        update, libraryBox: library.box, procs: library.procs, adapter: adapter
      )
    }
  }

  /// The macOS adapter returns owned events. Unix uses a void function; Windows handles
  /// window focus inside its window procedure, not through the subclassing API.
  package func updateWindowState(focused: Bool?, bounds: LayoutRect?) {
    _ = withAttachedAdapter { library, adapter in
      #if os(Linux)
        if let bounds, let setBounds = unsafe library.procs.setBounds {
          let rect = serena_accesskit_rect(
            x0: Double(bounds.x), y0: Double(bounds.y),
            x1: Double(bounds.x) + Double(bounds.width),
            y1: Double(bounds.y) + Double(bounds.height)
          )
          unsafe setBounds(adapter.pointer, rect, rect)
        }
        if let focused { unsafe library.procs.focus?(adapter.pointer, focused) }
      #elseif os(macOS)
        if let focused, let focus = unsafe library.procs.focus,
          let events = unsafe focus(adapter.pointer, focused)
        {
          unsafe library.procs.platformQueuedEventsRaise?(events)
        }
      #endif
      return false
    }
  }

  private func withAttachedAdapter(
    _ deliver: (AccessKitNativeOpCoordinator.Library, AccessKitNativeAdapterBox) -> Bool
  ) -> Bool {
    let work = nativeOpLock.withTurn {
      slot, thread -> (AccessKitNativeOpCoordinator.Library, AccessKitNativeAdapterBox)? in
      guard case .idle(let adapter?) = slot.phase, let library = slot.library else { return nil }
      slot.phase = .delivering(thread, adapter)
      return (library, adapter)
    }
    guard let (library, adapter) = work else { return false }
    let delivered = deliver(library, adapter)
    nativeOpLock.finish(library, retaining: adapter, delivered: delivered)
    return delivered
  }
}
