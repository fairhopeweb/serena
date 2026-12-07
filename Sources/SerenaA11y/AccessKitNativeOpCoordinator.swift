internal import CAccessKit

/// `@safe` re-entrancy-safe native-op coordinator backed by `serena_ak_condvar`.
///
/// Serializes cross-thread native `accesskit-c` FFI operations (`createAdapter`, `pushUpdate`,
/// `freeAdapter`) without ever holding the OS lock across C FFI calls, while allowing same-thread
/// re-entrant queries, `detachNativeAdapter()`, and `close()` to complete without deadlocking.
@safe
internal final class AccessKitNativeOpCoordinator: @unchecked Sendable {
  internal struct Slot: Sendable {
    var libraryBox: AccessKitLibraryBox?
    var nativeProcs: AccessKitNativeProcs?
    var nativeAdapter: AccessKitNativeAdapterBox?
    var nativeDeliveryCount: UInt64 = 0
    var isClosed = false
    var opOwnerThread: UInt64 = 0
    var opDepth: Int = 0
    var detachRequestedDuringOp = false
    var closeInProgress = false
    var pendingFreeAdapter: AccessKitNativeAdapterBox?
  }

  private let rawCondvar: OpaquePointer
  private var slot: Slot

  init(initialSlot: Slot) {
    guard let cv = unsafe serena_ak_condvar_create() else {
      preconditionFailure("Failed to initialize serena_ak_condvar")
    }
    unsafe self.rawCondvar = unsafe cv
    self.slot = initialSlot
  }

  deinit {
    unsafe serena_ak_condvar_destroy(rawCondvar)
  }

  static func currentThreadID() -> UInt64 {
    serena_ak_current_thread_id()
  }

  /// Acquires the coordinator mutex immediately for short non-FFI state reads or transitions.
  func withLock<R>(_ body: (inout Slot) -> R) -> R {
    unsafe serena_ak_condvar_lock(rawCondvar)
    defer { unsafe serena_ak_condvar_unlock(rawCondvar) }
    return body(&slot)
  }

  /// Acquires the mutex, sleeps until no other thread owns an in-flight native FFI operation,
  /// and executes `body` with whether the current thread already owns the active operation.
  func withExclusiveOrReentrantLock<R>(
    selfTID: UInt64 = AccessKitNativeOpCoordinator.currentThreadID(),
    _ body: (inout Slot, Bool) -> R
  ) -> R {
    unsafe serena_ak_condvar_lock(rawCondvar)
    defer { unsafe serena_ak_condvar_unlock(rawCondvar) }
    while slot.opDepth > 0 && slot.opOwnerThread != selfTID {
      unsafe serena_ak_condvar_wait(rawCondvar)
    }
    let isReentrant = slot.opDepth > 0 && slot.opOwnerThread == selfTID
    return body(&slot, isReentrant)
  }

  /// Advances or finalizes an active native operation on the owning thread.
  ///
  /// When a same-thread re-entrant `detachNativeAdapter()` or `close()` stashed an adapter in
  /// `pendingFreeAdapter`, op ownership stays held while returning that adapter to be freed
  /// outside the lock. Once no pending adapter remains, releases op ownership and wakes all
  /// cross-thread waiters.
  func finishOpStep(
    deliverySucceeded: Bool = false
  ) -> (deferredAdapter: AccessKitNativeAdapterBox?, boxToDrop: AccessKitLibraryBox?) {
    withLock { current in
      if deliverySucceeded {
        current.nativeDeliveryCount &+= 1
      }
      if let deferred = current.pendingFreeAdapter {
        current.pendingFreeAdapter = nil
        return (deferred, nil)
      }
      var boxToDrop: AccessKitLibraryBox?
      if current.closeInProgress {
        boxToDrop = current.libraryBox
        current.libraryBox = nil
        current.nativeProcs = nil
        current.closeInProgress = false
      }
      current.detachRequestedDuringOp = false
      current.opDepth = 0
      current.opOwnerThread = 0
      unsafe serena_ak_condvar_broadcast(rawCondvar)
      return (nil, boxToDrop)
    }
  }
}

extension AccessKitLiveDriver {
  /// Attaches a live platform OS accessibility adapter (`accesskit-c`) bound to `windowHandle`
  /// (native window pointer address on macOS/Windows, or `0` on Linux AT-SPI) with an optional
  /// initial tree update and C-ABI action callback routing into `dispatchIncomingAction(_:)`.
  @discardableResult
  public func attachNativeAdapter(
    windowHandle: UInt = 0,
    initialUpdate: AccessKitEncodedUpdate? = nil
  ) -> Bool {
    let selfTID = AccessKitNativeOpCoordinator.currentThreadID()
    let prep:
      (
        box: AccessKitLibraryBox,
        procs: AccessKitNativeProcs,
        previous: AccessKitNativeAdapterBox?
      )? = nativeOpLock.withExclusiveOrReentrantLock(selfTID: selfTID) { slot, isReentrant in
        guard !isReentrant,
          !slot.isClosed,
          !slot.closeInProgress,
          let box = slot.libraryBox,
          let procs = slot.nativeProcs
        else {
          return nil
        }
        let previous = slot.nativeAdapter
        slot.nativeAdapter = nil
        slot.opOwnerThread = selfTID
        slot.opDepth = 1
        slot.detachRequestedDuringOp = false
        return (box, procs, previous)
      }
    guard let prep else { return false }
    if let previous = prep.previous {
      AccessKitNativeDelivery.freeAdapter(previous, libraryBox: prep.box, procs: prep.procs)
    }
    let cancelled = nativeOpLock.withLock {
      $0.isClosed || $0.closeInProgress || $0.detachRequestedDuringOp
    }
    if cancelled {
      completeNativeOp(box: prep.box, procs: prep.procs)
      return false
    }
    let created = AccessKitNativeDelivery.createAdapter(
      driver: self,
      windowHandle: windowHandle,
      initialUpdate: initialUpdate,
      libraryBox: prep.box,
      procs: prep.procs
    )
    let attached = nativeOpLock.withLock { slot -> Bool in
      guard let created else { return false }
      if slot.isClosed || slot.closeInProgress || slot.detachRequestedDuringOp {
        slot.pendingFreeAdapter = created
        return false
      }
      slot.nativeAdapter = created
      return true
    }
    completeNativeOp(box: prep.box, procs: prep.procs)
    return attached
  }

  /// Detaches and frees any attached native OS accessibility adapter without unloading the library.
  public func detachNativeAdapter() {
    let selfTID = AccessKitNativeOpCoordinator.currentThreadID()
    let detached:
      (
        box: AccessKitLibraryBox,
        procs: AccessKitNativeProcs,
        adapter: AccessKitNativeAdapterBox
      )? = nativeOpLock.withExclusiveOrReentrantLock(selfTID: selfTID) { slot, isReentrant in
        if isReentrant {
          slot.detachRequestedDuringOp = true
          if let adapter = slot.nativeAdapter {
            slot.nativeAdapter = nil
            slot.pendingFreeAdapter = adapter
          }
          return nil
        }
        guard let box = slot.libraryBox,
          let procs = slot.nativeProcs,
          let adapter = slot.nativeAdapter
        else {
          return nil
        }
        slot.nativeAdapter = nil
        slot.opOwnerThread = selfTID
        slot.opDepth = 1
        slot.detachRequestedDuringOp = false
        return (box, procs, adapter)
      }
    guard let detached else { return }
    AccessKitNativeDelivery.freeAdapter(
      detached.adapter,
      libraryBox: detached.box,
      procs: detached.procs
    )
    completeNativeOp(box: detached.box, procs: detached.procs)
  }

  /// Serializes delivery of an encoded accessibility update through an attached native OS adapter.
  ///
  /// Returns `true` ONLY when a live native OS adapter is attached and executes the C-ABI tree
  /// update factory successfully; increments `nativeDeliveryCount` atomically on completion.
  @discardableResult
  public func deliverUpdate(_ update: AccessKitEncodedUpdate) -> Bool {
    let selfTID = AccessKitNativeOpCoordinator.currentThreadID()
    let work:
      (
        box: AccessKitLibraryBox,
        procs: AccessKitNativeProcs,
        adapter: AccessKitNativeAdapterBox
      )? = nativeOpLock.withExclusiveOrReentrantLock(selfTID: selfTID) { slot, isReentrant in
        guard !isReentrant,
          !slot.isClosed,
          !slot.closeInProgress,
          let box = slot.libraryBox,
          let procs = slot.nativeProcs,
          let adapter = slot.nativeAdapter
        else {
          return nil
        }
        slot.opOwnerThread = selfTID
        slot.opDepth = 1
        slot.detachRequestedDuringOp = false
        return (box, procs, adapter)
      }
    guard let work else { return false }
    let delivered = AccessKitNativeDelivery.pushUpdate(
      update,
      libraryBox: work.box,
      procs: work.procs,
      adapter: work.adapter
    )
    completeNativeOp(box: work.box, procs: work.procs, deliverySucceeded: delivered)
    return delivered
  }

  internal func completeNativeOp(
    box: AccessKitLibraryBox,
    procs: AccessKitNativeProcs,
    deliverySucceeded: Bool = false
  ) {
    var countDelivery = deliverySucceeded
    while true {
      let step = nativeOpLock.finishOpStep(deliverySucceeded: countDelivery)
      countDelivery = false
      if let deferred = step.deferredAdapter {
        AccessKitNativeDelivery.freeAdapter(deferred, libraryBox: box, procs: procs)
        continue
      }
      _ = step.boxToDrop
      return
    }
  }
}
