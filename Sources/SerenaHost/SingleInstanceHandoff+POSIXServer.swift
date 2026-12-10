#if canImport(Darwin) || os(Linux)
  private import Synchronization

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  @safe
  internal final class SingleInstancePOSIXCore: @unchecked Sendable {
    private struct Control: Sendable {
      var stopped: Bool = false
      var running: Bool = true
      var workerFinished: Bool = false
      var joinClaimed: Bool = false
      var selfStopped: Bool = false
      var workerThreadID: UInt64 = 0
      var listenFD: Int32
      var wakeReadFD: Int32
      var wakeWriteFD: Int32
      var unlinked: Bool = false
    }

    private let path: String
    private let allowedSchemes: [String]
    private let allowHTTP: Bool
    private let onURLs: @Sendable ([String]) -> Void
    private let wake: @Sendable () -> Void
    private let control: Mutex<Control>
    private let teardownMutex: UnsafeMutablePointer<pthread_mutex_t>
    private let teardownCond: UnsafeMutablePointer<pthread_cond_t>
    private var teardownComplete: Bool = false
    #if canImport(Darwin) || canImport(Musl)
      private var workerThread: pthread_t?
    #else
      private var workerThread: pthread_t = 0
      private var hasWorkerThread: Bool = false
    #endif

    internal var isRunning: Bool { control.withLock { $0.running && !$0.stopped } }

    internal var hasOpenDescriptors: Bool {
      control.withLock { $0.listenFD >= 0 || $0.wakeReadFD >= 0 || $0.wakeWriteFD >= 0 }
    }

    private init(
      path: String,
      listenFD: Int32,
      wakeReadFD: Int32,
      wakeWriteFD: Int32,
      allowedSchemes: [String],
      allowHTTP: Bool,
      onURLs: @escaping @Sendable ([String]) -> Void,
      wake: @escaping @Sendable () -> Void
    ) {
      self.path = path
      self.allowedSchemes = allowedSchemes
      self.allowHTTP = allowHTTP
      self.onURLs = onURLs
      self.wake = wake
      self.control = Mutex(
        Control(listenFD: listenFD, wakeReadFD: wakeReadFD, wakeWriteFD: wakeWriteFD)
      )
      let m = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
      let c = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
      unsafe m.initialize(to: pthread_mutex_t())
      unsafe c.initialize(to: pthread_cond_t())
      _ = unsafe pthread_mutex_init(m, nil)
      _ = unsafe pthread_cond_init(c, nil)
      unsafe self.teardownMutex = m
      unsafe self.teardownCond = c
    }

    deinit {
      _ = unsafe pthread_cond_destroy(teardownCond)
      _ = unsafe pthread_mutex_destroy(teardownMutex)
      unsafe teardownCond.deallocate()
      unsafe teardownMutex.deallocate()
    }

    internal static func start(
      path: String,
      allowedSchemes: [String],
      allowHTTP: Bool,
      onURLs: @escaping @Sendable ([String]) -> Void,
      wake: @escaping @Sendable () -> Void
    ) -> SingleInstancePOSIXCore? {
      guard SingleInstanceHandoff.ensureOwnedSocketDirectoryIfNeeded(forSocketPath: path) else {
        return nil
      }
      let listenFD = SingleInstanceHandoff.openNonBlockingUnixSocket()
      guard listenFD >= 0 else { return nil }
      guard SingleInstanceHandoff.bindSocketAtPath(listenFD, path: path) else {
        _ = close(listenFD)
        return nil
      }
      _ = path.withCString { unsafe chmod($0, 0o600) }
      guard listen(listenFD, 16) == 0 else {
        _ = close(listenFD)
        _ = path.withCString { unsafe unlink($0) }
        return nil
      }
      guard let wakePipe = makeWakePipe() else {
        _ = close(listenFD)
        _ = path.withCString { unsafe unlink($0) }
        return nil
      }
      let core = SingleInstancePOSIXCore(
        path: path,
        listenFD: listenFD,
        wakeReadFD: wakePipe.readFD,
        wakeWriteFD: wakePipe.writeFD,
        allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP,
        onURLs: onURLs,
        wake: wake
      )
      guard core.spawnThread() else {
        core.closeResourcesAndUnlink()
        core.signalTeardownComplete()
        return nil
      }
      return core
    }

    internal func stop() {
      enum StopAction {
        case joinAndClose
        case selfDetach
        case waitUntilClosed
        case alreadyOnWorker
      }
      let caller = Self.currentThreadID()
      let action = control.withLock { state -> StopAction in
        state.stopped = true
        state.running = false
        if state.wakeWriteFD >= 0 && !state.workerFinished {
          var byte: UInt8 = 1
          _ = withUnsafePointer(to: &byte) { ptr in
            unsafe write(state.wakeWriteFD, ptr, 1)
          }
        }
        if state.workerThreadID != 0 && state.workerThreadID == caller {
          state.selfStopped = true
          if !state.joinClaimed {
            state.joinClaimed = true
            return .selfDetach
          }
          return .alreadyOnWorker
        }
        if !state.joinClaimed {
          state.joinClaimed = true
          return .joinAndClose
        }
        return .waitUntilClosed
      }
      switch action {
      case .joinAndClose:
        joinWorkerHandle()
        closeResourcesAndUnlink()
        signalTeardownComplete()
      case .selfDetach:
        detachWorkerHandle()
      case .waitUntilClosed:
        waitForTeardownComplete()
      case .alreadyOnWorker:
        break
      }
    }

    private func spawnThread() -> Bool {
      let rawCore = unsafe Unmanaged.passRetained(self).toOpaque()
      #if canImport(Darwin)
        var created: pthread_t?
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            let core = unsafe Unmanaged<SingleInstancePOSIXCore>.fromOpaque(ctx).takeRetainedValue()
            core.runLoop()
            return nil
          },
          rawCore
        )
        if status == 0 {
          unsafe workerThread = created
          return true
        }
      #elseif canImport(Musl)
        var created: pthread_t?
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            if let ctx = unsafe ctx {
              let core = unsafe Unmanaged<SingleInstancePOSIXCore>.fromOpaque(ctx)
                .takeRetainedValue()
              core.runLoop()
            }
            return nil
          },
          rawCore
        )
        if status == 0 {
          unsafe workerThread = created
          return true
        }
      #else
        var created: pthread_t = 0
        let status = unsafe pthread_create(
          &created, nil,
          { ctx in
            if let ctx = unsafe ctx {
              let core = unsafe Unmanaged<SingleInstancePOSIXCore>.fromOpaque(ctx)
                .takeRetainedValue()
              core.runLoop()
            }
            return nil
          },
          rawCore
        )
        if status == 0 {
          workerThread = created
          hasWorkerThread = true
          return true
        }
      #endif
      unsafe Unmanaged<SingleInstancePOSIXCore>.fromOpaque(rawCore).release()
      return false
    }

    private func runLoop() {
      control.withLock { $0.workerThreadID = Self.currentThreadID() }
      let (listenFD, wakeReadFD) = control.withLock { ($0.listenFD, $0.wakeReadFD) }
      var pfds: [pollfd] = [
        pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
        pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
      ]
      let wakeBreakMask = Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)
      let listenErrMask = Int16(POLLERR | POLLNVAL)
      while !control.withLock({ $0.stopped }) {
        pfds[0].revents = 0
        pfds[1].revents = 0
        let rc = pfds.withUnsafeMutableBufferPointer { buf in
          unsafe poll(buf.baseAddress, nfds_t(buf.count), -1)
        }
        if rc < 0 {
          if errno == EINTR { continue }
          break
        }
        if (pfds[1].revents & wakeBreakMask) != 0
          || (pfds[0].revents & listenErrMask) != 0
          || control.withLock({ $0.stopped })
        {
          break
        }
        if (pfds[0].revents & Int16(POLLIN)) != 0 {
          acceptPendingClients(listenFD: listenFD, wakeReadFD: wakeReadFD)
        }
      }
      let shouldSelfClose = control.withLock { state -> Bool in
        state.running = false
        state.workerFinished = true
        return state.selfStopped
      }
      if shouldSelfClose {
        closeResourcesAndUnlink()
        signalTeardownComplete()
      }
    }
  }

  extension SingleInstancePOSIXCore {
    private func acceptPendingClients(listenFD: Int32, wakeReadFD: Int32) {
      while !control.withLock({ $0.stopped }) {
        let clientFD = accept(listenFD, nil, nil)
        if clientFD < 0 {
          if errno == EINTR { continue }
          break
        }
        SingleInstanceHandoff.configureSocketFlags(clientFD)
        guard SingleInstanceHandoff.verifySameUserPeer(clientFD) else {
          _ = close(clientFD)
          continue
        }
        let deadline = ContinuousClock.now + .milliseconds(500)
        let isStopped: () -> Bool = { self.control.withLock { $0.stopped } }
        let (bytes, completedEOF) = SingleInstanceHandoff.readBoundedPOSIX(
          fd: clientFD,
          maxBytes: SingleInstanceHandoff.maxPayloadBytes,
          deadline: deadline,
          wakeFD: wakeReadFD,
          isStopped: isStopped
        )
        if completedEOF && !isStopped() {
          let urls = SingleInstanceHandoff.parseForwardedPayload(
            bytes, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP
          )
          _ = SingleInstanceHandoff.writeAllPOSIX(
            fd: clientFD,
            bytes: [0x4F, 0x4B, 0x0A],
            deadline: deadline,
            wakeFD: wakeReadFD,
            isStopped: isStopped
          )
          _ = close(clientFD)
          if !urls.isEmpty {
            onURLs(urls)
            wake()
          }
        } else {
          _ = close(clientFD)
        }
      }
    }

    private func joinWorkerHandle() {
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
    }

    private func detachWorkerHandle() {
      #if canImport(Darwin) || canImport(Musl)
        if let thread = unsafe workerThread {
          unsafe workerThread = nil
          _ = unsafe pthread_detach(thread)
        }
      #else
        if hasWorkerThread {
          hasWorkerThread = false
          _ = pthread_detach(workerThread)
        }
      #endif
    }

    private func signalTeardownComplete() {
      _ = unsafe pthread_mutex_lock(teardownMutex)
      teardownComplete = true
      _ = unsafe pthread_cond_broadcast(teardownCond)
      _ = unsafe pthread_mutex_unlock(teardownMutex)
    }

    private func waitForTeardownComplete() {
      _ = unsafe pthread_mutex_lock(teardownMutex)
      while !teardownComplete {
        _ = unsafe pthread_cond_wait(teardownCond, teardownMutex)
      }
      _ = unsafe pthread_mutex_unlock(teardownMutex)
    }

    private func closeResourcesAndUnlink() {
      let taken = control.withLock { state -> (Int32, Int32, Int32, Bool) in
        let l = state.listenFD
        let r = state.wakeReadFD
        let w = state.wakeWriteFD
        let shouldUnlink = !state.unlinked
        state.listenFD = -1
        state.wakeReadFD = -1
        state.wakeWriteFD = -1
        state.unlinked = true
        state.running = false
        return (l, r, w, shouldUnlink)
      }
      if taken.0 >= 0 { _ = close(taken.0) }
      if taken.1 >= 0 { _ = close(taken.1) }
      if taken.2 >= 0 { _ = close(taken.2) }
      if taken.3 { _ = path.withCString { unsafe unlink($0) } }
    }

    private static func makeWakePipe() -> (readFD: Int32, writeFD: Int32)? {
      var fds: [Int32] = [-1, -1]
      let rc = fds.withUnsafeMutableBufferPointer { buf in unsafe pipe(buf.baseAddress) }
      guard rc == 0 else { return nil }
      for fd in fds {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      }
      #if canImport(Darwin)
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
      #endif
      return (fds[0], fds[1])
    }

    private static func currentThreadID() -> UInt64 {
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
  }
#endif
