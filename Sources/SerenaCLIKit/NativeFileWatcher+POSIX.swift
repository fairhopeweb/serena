#if canImport(Darwin) || os(Linux)
  private import SerenaCore
  private import Synchronization

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  extension WatcherCore {
    static func currentPOSIXThreadID() -> UInt64 {
      #if canImport(Darwin)
        var tid: UInt64 = 0
        unsafe pthread_threadid_np(nil, &tid)
        return tid
      #elseif canImport(Musl)
        return UInt64(UInt(bitPattern: unsafe pthread_self()))
      #else
        return UInt64(pthread_self())
      #endif
    }

    func makePOSIXWakePipe() -> Bool {
      var fds: [Int32] = [-1, -1]
      let rc = fds.withUnsafeMutableBufferPointer { buf in unsafe pipe(buf.baseAddress) }
      guard rc == 0 else { return false }
      for fd in fds {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      }
      wakeReadFD = fds[0]
      control.withLock { $0.wakeWriteFD = fds[1] }
      return true
    }

    func drainWakePipe() {
      guard wakeReadFD >= 0 else { return }
      var scratch = [UInt8](repeating: 0, count: 64)
      while true {
        let n = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(wakeReadFD, base, raw.count)
        }
        if n > 0 { continue }
        if n < 0 && errno == EINTR { continue }
        break
      }
    }

    func waitPOSIXFallback(timeoutMs: Int32) {
      if wakeReadFD >= 0 {
        var pfd = pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
        _ = withUnsafeMutablePointer(to: &pfd) { ptr in
          unsafe poll(ptr, 1, timeoutMs)
        }
        drainWakePipe()
      } else {
        var ts = timespec(
          tv_sec: Int(timeoutMs / 1_000),
          tv_nsec: Int((timeoutMs % 1_000) * 1_000_000)
        )
        _ = unsafe nanosleep(&ts, nil)
      }
    }

    func spawnPOSIXThread() {
      let rawCore = unsafe Unmanaged.passRetained(self).toOpaque()
      #if canImport(Darwin)
        var created: pthread_t?
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            let core = unsafe Unmanaged<WatcherCore>.fromOpaque(ctx).takeRetainedValue()
            core.runWorker()
            return nil
          },
          rawCore
        )
        if status == 0 {
          unsafe workerThread = created
          waitForWorkerReady()
          return
        }
      #elseif canImport(Musl)
        var created: pthread_t?
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            if let ctx = unsafe ctx {
              let core = unsafe Unmanaged<WatcherCore>.fromOpaque(ctx).takeRetainedValue()
              core.runWorker()
            }
            return nil
          },
          rawCore
        )
        if status == 0 {
          unsafe workerThread = created
          waitForWorkerReady()
          return
        }
      #else
        var created: pthread_t = 0
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            if let ctx = unsafe ctx {
              let core = unsafe Unmanaged<WatcherCore>.fromOpaque(ctx).takeRetainedValue()
              core.runWorker()
            }
            return nil
          },
          rawCore
        )
        if status == 0 {
          workerThread = created
          hasWorkerThread = true
          waitForWorkerReady()
          return
        }
      #endif
      unsafe Unmanaged<WatcherCore>.fromOpaque(rawCore).release()
      closeBackendResources()
      closeWakePipe()
      continuation.finish()
    }

    private func waitForWorkerReady() {
      startupLock.withLock {
        startupLock.wait(while: { !workerReady })
      }
    }

    private func markWorkerReady() {
      startupLock.withLock {
        workerReady = true
        startupLock.broadcast()
      }
    }

    func runWorker() {
      control.withLock { $0.workerThreadID = Self.currentPOSIXThreadID() }
      markWorkerReady()
      #if canImport(Darwin)
        runDarwinLoop()
      #elseif os(Linux)
        runLinuxLoop()
      #endif
      closeBackendResources()
      continuation.finish()
    }

    func joinPOSIXThreadAndClosePipe() {
      let callerTID = Self.currentPOSIXThreadID()
      let shouldJoin = control.withLock { state -> Bool in
        guard !state.joinClaimed, state.workerThreadID != callerTID else { return false }
        state.joinClaimed = true
        return true
      }
      if shouldJoin {
        #if canImport(Darwin) || canImport(Musl)
          if let thread = unsafe workerThread {
            unsafe workerThread = nil
            _ = unsafe pthread_join(thread, nil)
          }
        #else
          if hasWorkerThread {
            hasWorkerThread = false
            _ = pthread_join(workerThread, nil)
          }
        #endif
        closeWakePipe()
      }
    }

    func closeWakePipe() {
      control.withLock { state in
        if state.wakeWriteFD >= 0 {
          _ = close(state.wakeWriteFD)
          state.wakeWriteFD = -1
        }
      }
      if wakeReadFD >= 0 {
        _ = close(wakeReadFD)
        wakeReadFD = -1
      }
    }

    func closeBackendResources() {
      #if canImport(Darwin)
        closeDarwinWatches()
        if kqFD >= 0 {
          _ = close(kqFD)
          kqFD = -1
        }
      #elseif os(Linux)
        closeLinuxWatches()
        if inotifyFD >= 0 {
          _ = close(inotifyFD)
          inotifyFD = -1
        }
      #endif
    }
  }
#endif
