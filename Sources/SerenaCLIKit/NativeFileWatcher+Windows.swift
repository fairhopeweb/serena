#if os(Windows)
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
          PackageFileSystem.isDirectory(at: root)
          ? root : PackageFileSystem.parentDirectory(of: root)
        if PackageFileSystem.isDirectory(at: dir), seen.insert(dir).inserted {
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
        fallbackFromWindows()
        return
      }
      let count = dirHandles.count
      control.withLock { state in
        state.backend = .win32
        state.watchedCount = count
      }
    }

    func fallbackFromWindows() {
      closeWindowsHandles()
      enablePollingFallback()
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
      let clock = ContinuousClock()
      var pending = PendingWatchBatch()
      while !isStopped {
        let isFallback = isPollingFallbackActive
        if wakeEventBits == 0 {
          Sleep(DWORD(fallbackPollIntervalMs))
          if !isStopped { pollFallbackAndEmitIfChanged() }
          continue
        }
        let waitMs: DWORD =
          if isFallback {
            DWORD(fallbackPollIntervalMs)
          } else if let rem = pending.remainingMilliseconds(clock: clock) {
            DWORD(rem)
          } else {
            INFINITE
          }
        let rc = waitWindowsObjects(isFallback: isFallback, timeoutMs: waitMs)
        if isStopped || rc == WAIT_OBJECT_0 { break }
        if isFallback {
          pollFallbackAndEmitIfChanged()
          continue
        }
        if rc == WAIT_FAILED {
          fallbackFromWindows()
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
          guard rearmed else {
            fallbackFromWindows()
            continue
          }
          pending.record(
            path: entry.root, rootPath: entry.root, kind: .modified,
            debounceMs: debounceMs, clock: clock
          )
        }
        if let rem = pending.remainingMilliseconds(clock: clock), rem == 0,
          let event = pending.takeEvent(usedPollingFallback: false)
        {
          continuation.yield(event)
        }
      }
      closeWindowsHandles()
      continuation.finish()
    }

    private func waitWindowsObjects(isFallback: Bool, timeoutMs: DWORD) -> DWORD {
      var handleBits: [UInt] = [wakeEventBits]
      if !isFallback {
        for entry in dirHandles { handleBits.append(entry.handleBits) }
      }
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
      let shouldJoin = control.withLock { state -> Bool in
        guard !state.joinClaimed, state.workerThreadID != callerTID else { return false }
        state.joinClaimed = true
        return true
      }
      if shouldJoin {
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
