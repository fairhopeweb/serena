#if os(Windows)
  private import SerenaCore
  private import Synchronization
  private import WinSDK

  extension WatcherCore {
    private static var winNotifyFilter: DWORD {
      DWORD(
        FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME
          | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_SIZE
      )
    }

    func setupWindows() {
      let ev = unsafe CreateEventW(nil, true, false, nil)
      if let activeEv = unsafe ev {
        wakeEventBits = UInt(bitPattern: activeEv)
      } else {
        enablePollingFallback()
        return
      }
      let maxHandles = min(maxWatchedDescriptors, Int(MAXIMUM_WAIT_OBJECTS) - 1)
      var watchDirs: [(root: String, dir: String)] = []
      var seen: Set<String> = []
      for root in roots {
        let dir =
          WatchPath.isDirectory(at: root)
          ? root : WatchPath.parentDirectory(of: root)
        if WatchPath.isDirectory(at: dir), seen.insert(dir).inserted {
          watchDirs.append((root: root, dir: dir))
        }
      }
      if watchDirs.count > maxHandles {
        enablePollingFallback()
        return
      }
      for entry in watchDirs {
        let raw = entry.dir.withCString(encodedAs: UTF16.self) { wide in
          unsafe FindFirstChangeNotificationW(wide, true, Self.winNotifyFilter)
        }
        if let h = unsafe raw, unsafe h != INVALID_HANDLE_VALUE {
          dirHandles.append((root: entry.root, handleBits: UInt(bitPattern: h)))
        }
      }
      if !watchDirs.isEmpty && dirHandles.isEmpty {
        enablePollingFallback()
        return
      }
      let count = dirHandles.count
      control.withLock { state in
        if case .one(.activateBackend(.win32)) = state.step(.backendReady(.win32)) {
          state.watchedCount = count
        }
      }
    }

    func spawnWindowsThread() {
      let rawCore = unsafe Unmanaged.passRetained(self).toOpaque()
      var tid: DWORD = 0
      let handle = unsafe CreateThread(
        nil, 0,
        { ctx -> DWORD in
          if let ctx = unsafe ctx {
            let core = unsafe Unmanaged<WatcherCore>.fromOpaque(ctx).takeRetainedValue()
            core.runWindowsLoop()
          }
          return 0
        },
        rawCore, 0, &tid
      )
      if let active = unsafe handle {
        workerThreadBits = UInt(bitPattern: active)
      } else {
        unsafe Unmanaged<WatcherCore>.fromOpaque(rawCore).release()
        closeWindowsHandles()
        closeWakeEvent()
        continuation.finish()
      }
    }

    func runWindowsLoop() {
      control.withLock { $0.workerThreadID = UInt64(GetCurrentThreadId()) }
      while let active = activeBackend {
        if active == .polling {
          waitAndPoll()
          continue
        }
        let waitMs = debounceTimeoutMs.map { DWORD($0) } ?? INFINITE
        let rc = waitWindowsObjects(timeoutMs: waitMs)
        if isStopped || rc == WAIT_OBJECT_0 { break }
        if rc == WAIT_FAILED {
          enablePollingFallback()
          continue
        }
        let idx = Int(rc) - Int(WAIT_OBJECT_0)
        if idx >= 1 && idx <= dirHandles.count {
          let entry = dirHandles[idx - 1]
          let rearmed: Bool =
            if let h = unsafe HANDLE(bitPattern: entry.handleBits) {
              unsafe FindNextChangeNotification(h)
            } else {
              false
            }
          handleWindowsSignal(root: entry.root, rearmed: rearmed)
        }
        flushIfDue()
      }
      closeWindowsHandles()
      continuation.finish()
    }

    private func waitWindowsObjects(timeoutMs: DWORD) -> DWORD {
      var handleBits: [UInt] = [wakeEventBits]
      for entry in dirHandles { handleBits.append(entry.handleBits) }
      return handleBits.withUnsafeBufferPointer { buf in
        guard let base = buf.baseAddress else { return DWORD(WAIT_FAILED) }
        return unsafe base.withMemoryRebound(to: HANDLE?.self, capacity: buf.count) { ptr in
          unsafe WaitForMultipleObjects(DWORD(buf.count), ptr, false, timeoutMs)
        }
      }
    }

    func closeWindowsHandles() {
      for entry in dirHandles {
        if let h = unsafe HANDLE(bitPattern: entry.handleBits) {
          _ = unsafe FindCloseChangeNotification(h)
        }
      }
      dirHandles.removeAll(keepingCapacity: false)
      control.withLock { $0.watchedCount = 0 }
    }

    func closeWakeEvent() {
      control.withLock { _ in
        if wakeEventBits != 0, let ev = unsafe HANDLE(bitPattern: wakeEventBits) {
          wakeEventBits = 0
          _ = unsafe CloseHandle(ev)
        }
      }
    }

    func joinWindowsThreadAndCloseEvent() {
      let callerTID = UInt64(GetCurrentThreadId())
      if control.withLock({ $0.workerThreadID != callerTID }) {
        if workerThreadBits != 0, let active = unsafe HANDLE(bitPattern: workerThreadBits) {
          workerThreadBits = 0
          _ = unsafe WaitForSingleObject(active, INFINITE)
          _ = unsafe CloseHandle(active)
        }
        closeWakeEvent()
      }
    }
  }
#endif

extension WatcherCore {
  /// A failed rearm does not invalidate the edit that woke WaitForMultipleObjects.
  func handleWindowsSignal(root: String, rearmed: Bool) {
    recordChange(path: root, rootPath: root, kind: .modified)
    if !rearmed { enablePollingFallback() }
  }
}
