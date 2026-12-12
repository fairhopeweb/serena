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
      var watchDirs: [String] = []
      var seen: Set<String> = []
      for root in roots {
        let dir =
          WatchPath.isDirectory(at: root)
          ? root : WatchPath.parentDirectory(of: root)
        if WatchPath.isDirectory(at: dir), seen.insert(dir).inserted {
          watchDirs.append(dir)
        }
      }
      if watchDirs.count > maxHandles {
        enablePollingFallback()
        return
      }
      for dir in watchDirs {
        let raw = dir.withCString(encodedAs: UTF16.self) { wide in
          unsafe FindFirstChangeNotificationW(wide, true, Self.winNotifyFilter)
        }
        if let h = unsafe raw, unsafe h != INVALID_HANDLE_VALUE {
          dirHandles.append(UInt(bitPattern: h))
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

    func runWindowsLoop() {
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
          let bits = dirHandles[idx - 1]
          let rearmed: Bool =
            if let h = unsafe HANDLE(bitPattern: bits) {
              unsafe FindNextChangeNotification(h)
            } else {
              false
            }
          handleWindowsSignal(rearmed: rearmed)
        }
        flushIfDue()
      }
    }

    private func waitWindowsObjects(timeoutMs: DWORD) -> DWORD {
      let handleBits = [wakeEventBits] + dirHandles
      return handleBits.withUnsafeBufferPointer { buf in
        guard let base = buf.baseAddress else { return DWORD(WAIT_FAILED) }
        return unsafe base.withMemoryRebound(to: HANDLE?.self, capacity: buf.count) { ptr in
          unsafe WaitForMultipleObjects(DWORD(buf.count), ptr, false, timeoutMs)
        }
      }
    }

    func closeWindowsHandles() {
      for bits in dirHandles {
        if let h = unsafe HANDLE(bitPattern: bits) {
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
  }
#endif

extension WatcherCore {
  /// A failed rearm does not invalidate the edit that woke WaitForMultipleObjects.
  func handleWindowsSignal(rearmed: Bool) {
    recordChange()
    if !rearmed { enablePollingFallback() }
  }
}
