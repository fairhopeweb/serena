#if canImport(Darwin) || os(Linux)
  private import SerenaCore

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
      var lifecycle: SingleInstanceServerMachine.State = .starting
      var sequence = AttemptSequence()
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
    private let gate = OSConditionLock()
    private var control: Control
    private var workerThread: NativeWorker?

    internal var isRunning: Bool {
      gate.withLock { control.lifecycle == .running }
    }

    internal var hasOpenDescriptors: Bool {
      gate.withLock {
        control.listenFD >= 0 || control.wakeReadFD >= 0 || control.wakeWriteFD >= 0
      }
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
      self.control = Control(listenFD: listenFD, wakeReadFD: wakeReadFD, wakeWriteFD: wakeWriteFD)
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
      guard let wakePipe = POSIXWakePipe.make() else {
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
      guard core.spawnAndStart() else {
        return nil
      }
      return core
    }

    internal func stop() {
      let caller = NativeWorker.currentThreadID
      var workerToJoin: NativeWorker?

      gate.withLock {
        let fromWorker = control.workerThreadID != 0 && control.workerThreadID == caller
        let effects = stepLifecycleLocked(.stopRequested(fromWorker: fromWorker))
        var shouldWait = false
        effects.forEachEffect { effect in
          switch effect {
          case .wakeWorker:
            POSIXWakePipe.signal(control.wakeWriteFD)
          case .joinAndTeardown:
            workerToJoin = workerThread.take()
          case .detachWorker:
            workerThread.take()?.detach()
          case .waitForStopped:
            shouldWait = true
          case .closeResources, .broadcastStopped:
            break
          }
        }
        if shouldWait {
          gate.wait { self.control.lifecycle != .stopped }
        }
      }

      if let workerToJoin {
        workerToJoin.join()
        closeResourcesAndUnlink()
        completeTeardown()
      }
    }

    private func spawnAndStart() -> Bool {
      var shouldClose = false
      var shouldBroadcast = false
      let started = gate.withLock { () -> Bool in
        if let worker = NativeWorker(name: "serena.handoff", body: { self.runLoop() }) {
          workerThread = worker
          _ = stepLifecycleLocked(.started)
          return true
        }
        let effects = stepLifecycleLocked(.startFailed)
        effects.forEachEffect { effect in
          switch effect {
          case .closeResources:
            shouldClose = true
          case .broadcastStopped:
            shouldBroadcast = true
          case .wakeWorker, .joinAndTeardown, .detachWorker, .waitForStopped:
            break
          }
        }
        return false
      }
      if !started {
        if shouldClose { closeResourcesAndUnlink() }
        if shouldBroadcast { gate.withLock { gate.broadcast() } }
      }
      return started
    }

    private func runLoop() {
      let (listenFD, wakeReadFD) = gate.withLock { () -> (Int32, Int32) in
        control.workerThreadID = NativeWorker.currentThreadID
        return (control.listenFD, control.wakeReadFD)
      }
      var pfds: [pollfd] = [
        pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
        pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
      ]
      let wakeBreakMask = Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)
      let listenErrMask = Int16(POLLERR | POLLNVAL)
      while isRunning {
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
          || !isRunning
        {
          break
        }
        if (pfds[0].revents & Int16(POLLIN)) != 0 {
          acceptPendingClients(listenFD: listenFD, wakeReadFD: wakeReadFD)
        }
      }
      var shouldTeardown = false
      gate.withLock {
        control.workerThreadID = 0
        let effects = stepLifecycleLocked(.workerExited)
        effects.forEachEffect { effect in
          switch effect {
          case .detachWorker:
            workerThread.take()?.detach()
          case .closeResources:
            shouldTeardown = true
          case .wakeWorker, .joinAndTeardown, .waitForStopped, .broadcastStopped:
            break
          }
        }
      }
      if shouldTeardown {
        closeResourcesAndUnlink()
        completeTeardown()
      }
    }
  }

  extension SingleInstancePOSIXCore {
    private func acceptPendingClients(listenFD: Int32, wakeReadFD: Int32) {
      while isRunning {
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
        let isStopped: () -> Bool = { !self.isRunning }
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

    private func stepLifecycleLocked(
      _ event: SingleInstanceServerMachine.Event
    ) -> Effects<SingleInstanceServerMachine.Effect> {
      var lifecycle = control.lifecycle
      var sequence = control.sequence
      let effects = SingleInstanceServerMachine.step(
        state: &lifecycle,
        sequence: &sequence,
        event: event
      )
      control.lifecycle = lifecycle
      control.sequence = sequence
      return effects
    }

    private func completeTeardown() {
      gate.withLock {
        let effects = stepLifecycleLocked(.teardownCompleted)
        effects.forEachEffect { effect in
          if effect == .broadcastStopped {
            gate.broadcast()
          }
        }
      }
    }

    private func closeResourcesAndUnlink() {
      let taken = gate.withLock { () -> (Int32, Int32, Int32, Bool) in
        let l = control.listenFD
        let r = control.wakeReadFD
        let w = control.wakeWriteFD
        let shouldUnlink = !control.unlinked
        control.listenFD = -1
        control.wakeReadFD = -1
        control.wakeWriteFD = -1
        control.unlinked = true
        return (l, r, w, shouldUnlink)
      }
      if taken.0 >= 0 { _ = close(taken.0) }
      if taken.1 >= 0 { _ = close(taken.1) }
      if taken.2 >= 0 { _ = close(taken.2) }
      if taken.3 { _ = path.withCString { unsafe unlink($0) } }
    }
  }
#endif
