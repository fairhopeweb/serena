package import SerenaHostSPI
import Synchronization

/// Reads never enter platform code on AppActor. Thread 0 services pending writes and batches
/// fresh reads on wake. Platform calls, wake callbacks and resumes all happen outside the lock.
package final class SDL3Clipboard: ClipboardStore, Sendable {
  private typealias Reader = CheckedContinuation<ClipboardPayload, Never>
  private struct Storage: Sendable {
    var isOpen = true
    var snapshot: ClipboardSnapshot
    var changeCount: UInt64 = 0
    var pending: ClipboardPayload?
    var readers: [Reader] = []
    var native: (any NativeClipboardDriver)?
  }

  private let storage: Mutex<Storage>
  private let onWake: @Sendable () -> Void

  package init(initial: ClipboardPayload = .init(), onWake: @escaping @Sendable () -> Void) {
    self.storage = Mutex(Storage(snapshot: .init(payload: initial)))
    self.onWake = onWake
  }

  internal func install(_ driver: any NativeClipboardDriver) {
    storage.withLock { $0.native = driver }
    refreshFromOS { driver.snapshot(after: nil, includeData: false) }
  }

  internal func invalidate() {
    let readers = storage.withLock { current in
      let readers = current.readers
      current = Storage(
        isOpen: false, snapshot: .init(payload: .init()),
        changeCount: current.changeCount)
      return readers
    }
    for reader in readers { reader.resume(returning: .init()) }
  }

  package var changeCount: UInt64 { storage.withLock { $0.changeCount } }

  package func read() -> ClipboardPayload { storage.withLock { $0.snapshot.payload } }

  package func readFresh() async -> ClipboardPayload {
    await withCheckedContinuation { reader in
      let open = storage.withLock { current in
        guard current.isOpen else { return false }
        current.readers.append(reader)
        return true
      }
      if open { onWake() } else { reader.resume(returning: .init()) }
    }
  }

  package func write(_ payload: ClipboardPayload) {
    let shouldWake = storage.withLock { current -> Bool in
      guard current.isOpen else { return false }
      current.snapshot = .init(payload: payload)
      current.changeCount &+= 1
      current.pending = payload
      return true
    }
    if shouldWake { onWake() }
  }

  package func availableTypes() -> [ClipboardMIME] {
    storage.withLock { $0.snapshot.types }
  }

  package func clear() { write(ClipboardPayload()) }

  internal func flushPendingWritesOnMainThread(driver: SDL3Driver) {
    let (native, readers) = storage.withLock { current in
      let readers = current.readers
      current.readers = []
      return (current.native, readers)
    }
    flushPendingWrites { payload in
      if let native {
        let revision = native.write(payload)
        storage.withLock { current in
          if current.pending == nil { current.snapshot.revision = revision }
        }
        return revision != nil
      }
      return driver.videoDriverName != "cocoa" && driver.offerClipboard(payload)
    }
    if native != nil || !readers.isEmpty {
      refreshFromOSOnMainThread(driver: driver, includeData: !readers.isEmpty)
    }
    if !readers.isEmpty {
      let value = read()
      for reader in readers { reader.resume(returning: value) }
    }
  }

  internal func refreshFromOSOnMainThread(
    driver: SDL3Driver, includeData: Bool = false, offerChanged: Bool = false
  ) {
    let (native, revision) = storage.withLock { ($0.native, $0.snapshot.revision) }
    refreshFromOS(offerChanged: offerChanged) {
      if let native {
        return native.snapshot(after: revision, includeData: includeData)
      }
      guard driver.videoDriverName != "cocoa" else { return nil }
      return driver.readClipboard(includeData: includeData)
    }
  }

  internal func syncOnMainThread(driver: SDL3Driver) {
    flushPendingWritesOnMainThread(driver: driver)
    refreshFromOSOnMainThread(driver: driver)
  }

  @discardableResult
  internal func flushPendingWrites(_ write: (ClipboardPayload) -> Bool) -> Bool {
    let pending = storage.withLock { current in
      defer { current.pending = nil }
      return current.pending
    }
    guard let pending else { return false }
    return write(pending)
  }

  internal func refreshFromOS(
    offerChanged: Bool = false, _ read: () -> ClipboardSnapshot?
  ) {
    guard let snapshot = read() else { return }
    storage.withLock { current in
      guard current.isOpen, current.pending == nil else { return }
      // SDL only reports a change event. Identical type lists and text cannot prove that
      // deferred image bytes still belong to this offer.
      if offerChanged && snapshot.revision == nil {
        current.snapshot = snapshot
        current.changeCount &+= 1
        return
      }
      guard current.snapshot != snapshot else { return }
      let cached = current.snapshot
      if cached.types == snapshot.types && cached.payload.plainText == snapshot.payload.plainText
        && cached.revision == snapshot.revision
      {
        // A metadata refresh must not discard rich representations from the same offer.
        if snapshot.payload.representations.count < cached.payload.representations.count { return }
        if snapshot.revision != nil {
          current.snapshot = snapshot
          return
        }
      }
      current.snapshot = snapshot
      current.changeCount &+= 1
    }
  }
}

extension SDL3WindowHost {
  package func installNativeClipboard(_ driver: any NativeClipboardDriver) {
    sdlClipboard.install(driver)
  }
}
