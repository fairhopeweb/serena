#if os(Windows)
  private import Synchronization
  private import WinSDK

  extension SingleInstanceHandoff {
    // Keep the original OVERLAPPED and all I/O storage borrowed until completion, even on cancel.
    fileprivate static func waitOverlapped(
      pipe: HANDLE,
      ov: UnsafeMutablePointer<OVERLAPPED>,
      ioEventBits: UInt,
      stopEventBits: UInt,
      deadline: ContinuousClock.Instant?
    ) -> DWORD? {
      let timeout = deadline.map { DWORD(remainingMilliseconds(until: $0)) } ?? INFINITE
      let handleBits: [UInt] = stopEventBits != 0 ? [ioEventBits, stopEventBits] : [ioEventBits]
      let waitRC = handleBits.withUnsafeBufferPointer { buf -> DWORD in
        guard timeout > 0, let base = buf.baseAddress else { return DWORD(WAIT_FAILED) }
        return unsafe base.withMemoryRebound(to: HANDLE?.self, capacity: buf.count) { ptr in
          unsafe WaitForMultipleObjects(DWORD(buf.count), ptr, false, timeout)
        }
      }
      var transferred: DWORD = 0
      if waitRC == WAIT_OBJECT_0 {
        guard unsafe GetOverlappedResult(pipe, ov, &transferred, false) else { return nil }
        return transferred
      }
      _ = unsafe CancelIo(pipe)
      _ = unsafe GetOverlappedResult(pipe, ov, &transferred, true)
      return nil
    }

    fileprivate static func writeOverlapped(
      pipe: HANDLE,
      bytes: [UInt8],
      ioEventBits: UInt,
      stopEventBits: UInt,
      deadline: ContinuousClock.Instant
    ) -> Bool {
      guard let ioEvent = unsafe HANDLE(bitPattern: ioEventBits) else { return false }
      var offset = 0
      while offset < bytes.count {
        guard remainingMilliseconds(until: deadline) > 0 else { return false }
        var ov = unsafe OVERLAPPED()
        unsafe ov.hEvent = ioEvent
        _ = unsafe ResetEvent(ioEvent)
        var written: DWORD = 0
        let count = bytes.count - offset
        let completed = bytes.withUnsafeBytes { raw -> DWORD? in
          guard let base = raw.baseAddress else { return nil }
          return withUnsafeMutablePointer(to: &ov) { operation in
            withUnsafeMutablePointer(to: &written) { result in
              if unsafe WriteFile(pipe, base.advanced(by: offset), DWORD(count), result, operation)
              {
                return unsafe result.pointee
              }
              guard GetLastError() == DWORD(ERROR_IO_PENDING) else { return nil }
              return unsafe waitOverlapped(
                pipe: pipe, ov: operation, ioEventBits: ioEventBits,
                stopEventBits: stopEventBits, deadline: deadline
              )
            }
          }
        }
        guard let completed, completed > 0 else { return false }
        offset += Int(completed)
      }
      return true
    }

    fileprivate static func readOverlappedChunk(
      pipe: HANDLE,
      buffer: inout [UInt8],
      maxCount: Int,
      ioEventBits: UInt,
      stopEventBits: UInt,
      deadline: ContinuousClock.Instant
    ) -> (count: Int, eof: Bool, ok: Bool) {
      guard let ioEvent = unsafe HANDLE(bitPattern: ioEventBits) else { return (0, false, false) }
      var ov = unsafe OVERLAPPED()
      unsafe ov.hEvent = ioEvent
      _ = unsafe ResetEvent(ioEvent)
      var readCount: DWORD = 0
      return buffer.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return (0, false, false) }
        return withUnsafeMutablePointer(to: &ov) { operation in
          withUnsafeMutablePointer(to: &readCount) { result in
            if unsafe ReadFile(pipe, base, DWORD(maxCount), result, operation) {
              let count = unsafe result.pointee
              return (Int(count), count == 0, true)
            }
            let err = GetLastError()
            if err == DWORD(ERROR_BROKEN_PIPE) { return (0, true, true) }
            guard err == DWORD(ERROR_IO_PENDING) else { return (0, false, false) }
            guard
              let completed = unsafe waitOverlapped(
                pipe: pipe, ov: operation, ioEventBits: ioEventBits,
                stopEventBits: stopEventBits, deadline: deadline
              )
            else {
              return (0, GetLastError() == DWORD(ERROR_BROKEN_PIPE), false)
            }
            return (Int(completed), completed == 0, true)
          }
        }
      }
    }

    internal static func tryForwardWindows(
      payload: [UInt8],
      pipeName: String,
      timeoutMs: Int32
    ) -> Bool {
      withWindowsReply(payload: payload, pipeName: pipeName, timeoutMs: timeoutMs) { read in
        var ack: [UInt8] = []
        while ack.count < 3 {
          let chunk = read(16 - ack.count)
          guard !chunk.isEmpty else { return false }
          ack.append(contentsOf: chunk)
        }
        return ack == [0x4F, 0x4B, 0x0A]
      }
    }

    // Scope the reply reader to the live pipe and share one deadline across the exchange.
    internal static func withWindowsReply(
      payload: [UInt8],
      pipeName: String,
      timeoutMs: Int32,
      _ body: (_ read: (Int) -> ArraySlice<UInt8>) -> Bool
    ) -> Bool {
      let deadline = ContinuousClock.now + .milliseconds(Int(timeoutMs))
      let pipeBits = openWindowsPipeClient(pipeName: pipeName, deadline: deadline)
      guard pipeBits != 0, let pipe = unsafe HANDLE(bitPattern: pipeBits) else { return false }
      defer { _ = unsafe CloseHandle(pipe) }
      guard let ioEvent = unsafe CreateEventW(nil, true, false, nil) else { return false }
      let ioEventBits = UInt(bitPattern: ioEvent)
      defer { _ = unsafe CloseHandle(ioEvent) }

      // Append trailing empty line as batch frame terminator alongside newline-delimited URLs.
      var framed = payload
      framed.append(0x0A)
      guard
        unsafe writeOverlapped(
          pipe: pipe, bytes: framed, ioEventBits: ioEventBits,
          stopEventBits: 0, deadline: deadline
        )
      else { return false }
      var scratch = [UInt8](repeating: 0, count: 16)
      return body { count in
        guard count > 0, count <= scratch.count else { return [] }
        let step = unsafe readOverlappedChunk(
          pipe: pipe, buffer: &scratch, maxCount: count,
          ioEventBits: ioEventBits, stopEventBits: 0, deadline: deadline
        )
        return scratch.prefix(step.count)
      }
    }

    private static func openWindowsPipeClient(
      pipeName: String,
      deadline: ContinuousClock.Instant
    ) -> UInt {
      let wide = Array(pipeName.utf16) + [0]
      while true {
        let rem = remainingMilliseconds(until: deadline)
        guard rem > 0 else { return 0 }
        let handle = wide.withUnsafeBufferPointer { buf in
          unsafe CreateFileW(
            buf.baseAddress,
            DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
            0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OVERLAPPED), nil
          )
        }
        if let active = unsafe handle, unsafe active != INVALID_HANDLE_VALUE {
          return UInt(bitPattern: active)
        }
        let err = GetLastError()
        guard err == DWORD(ERROR_PIPE_BUSY) else { return 0 }
        let waited = wide.withUnsafeBufferPointer { buf in
          unsafe WaitNamedPipeW(buf.baseAddress, DWORD(rem))
        }
        if !waited { return 0 }
      }
    }
  }

  @safe
  internal final class SingleInstanceWindowsCore: Sendable {
    private struct Control: Sendable {
      var stopped: Bool = false
      var running: Bool = true
      var joinClaimed: Bool = false
      var selfStopped: Bool = false
      var workerThreadID: UInt64 = 0
      var workerThreadBits: UInt = 0
      var stopEventBits: UInt
      var doneEventBits: UInt
      var initialPipeBits: UInt
    }

    private let pipeName: String
    private let allowedSchemes: [String]
    private let allowHTTP: Bool
    private let onURLs: @Sendable ([String]) -> Void
    private let wake: @Sendable () -> Void
    private let control: Mutex<Control>

    internal var isRunning: Bool { control.withLock { $0.running && !$0.stopped } }

    internal var hasOpenDescriptors: Bool {
      control.withLock { $0.initialPipeBits != 0 || $0.workerThreadBits != 0 }
    }

    private init(
      pipeName: String,
      initialPipeBits: UInt,
      stopEventBits: UInt,
      doneEventBits: UInt,
      allowedSchemes: [String],
      allowHTTP: Bool,
      onURLs: @escaping @Sendable ([String]) -> Void,
      wake: @escaping @Sendable () -> Void
    ) {
      self.pipeName = pipeName
      self.allowedSchemes = allowedSchemes
      self.allowHTTP = allowHTTP
      self.onURLs = onURLs
      self.wake = wake
      self.control = Mutex(
        Control(
          stopEventBits: stopEventBits,
          doneEventBits: doneEventBits,
          initialPipeBits: initialPipeBits
        )
      )
    }

    deinit {
      let threadBits = control.withLock { state -> UInt in
        let t = state.workerThreadBits
        state.workerThreadBits = 0
        return t
      }
      if threadBits != 0, let thread = unsafe HANDLE(bitPattern: threadBits) {
        _ = unsafe CloseHandle(thread)
      }
      closeEventHandles()
    }

    internal static func start(
      pipeName: String,
      allowedSchemes: [String],
      allowHTTP: Bool,
      onURLs: @escaping @Sendable ([String]) -> Void,
      wake: @escaping @Sendable () -> Void
    ) -> SingleInstanceWindowsCore? {
      guard let stopEv = unsafe CreateEventW(nil, true, false, nil) else { return nil }
      guard let doneEv = unsafe CreateEventW(nil, true, false, nil) else {
        _ = unsafe CloseHandle(stopEv)
        return nil
      }
      let firstPipeBits = makePipeInstanceBits(pipeName: pipeName, first: true)
      guard firstPipeBits != 0 else {
        _ = unsafe CloseHandle(doneEv)
        _ = unsafe CloseHandle(stopEv)
        return nil
      }
      let core = SingleInstanceWindowsCore(
        pipeName: pipeName,
        initialPipeBits: firstPipeBits,
        stopEventBits: UInt(bitPattern: stopEv),
        doneEventBits: UInt(bitPattern: doneEv),
        allowedSchemes: allowedSchemes,
        allowHTTP: allowHTTP,
        onURLs: onURLs,
        wake: wake
      )
      let rawCore = unsafe Unmanaged.passRetained(core).toOpaque()
      var tid: DWORD = 0
      let thread = unsafe CreateThread(
        nil, 0,
        { param -> DWORD in
          if let param = unsafe param {
            let obj = unsafe Unmanaged<SingleInstanceWindowsCore>.fromOpaque(param)
              .takeRetainedValue()
            obj.runLoop()
          }
          return 0
        },
        rawCore, 0, &tid
      )
      guard let activeThread = unsafe thread else {
        unsafe Unmanaged<SingleInstanceWindowsCore>.fromOpaque(rawCore).release()
        core.closeInitialPipeIfUnused()
        core.signalDoneEvent()
        return nil
      }
      core.control.withLock { $0.workerThreadBits = UInt(bitPattern: activeThread) }
      return core
    }

    internal func stop() {
      enum Action {
        case joinAndSignal(UInt)
        case waitDone(UInt)
        case selfStop(UInt)
        case noop
      }
      let caller = UInt64(GetCurrentThreadId())
      let action = control.withLock { state -> Action in
        state.stopped = true
        state.running = false
        if state.stopEventBits != 0, let ev = unsafe HANDLE(bitPattern: state.stopEventBits) {
          _ = unsafe SetEvent(ev)
        }
        if state.workerThreadID != 0 && state.workerThreadID == caller {
          state.selfStopped = true
          if !state.joinClaimed {
            state.joinClaimed = true
            let tBits = state.workerThreadBits
            state.workerThreadBits = 0
            return .selfStop(tBits)
          }
          return .noop
        }
        if !state.joinClaimed {
          state.joinClaimed = true
          let tBits = state.workerThreadBits
          state.workerThreadBits = 0
          return .joinAndSignal(tBits)
        }
        return .waitDone(state.doneEventBits)
      }
      switch action {
      case .joinAndSignal(let threadBits):
        if threadBits != 0, let thread = unsafe HANDLE(bitPattern: threadBits) {
          _ = unsafe WaitForSingleObject(thread, INFINITE)
          _ = unsafe CloseHandle(thread)
        }
        signalDoneEvent()
      case .waitDone(let doneBits):
        if doneBits != 0, let doneEv = unsafe HANDLE(bitPattern: doneBits) {
          _ = unsafe WaitForSingleObject(doneEv, INFINITE)
        }
      case .selfStop(let threadBits):
        if threadBits != 0, let thread = unsafe HANDLE(bitPattern: threadBits) {
          _ = unsafe CloseHandle(thread)
        }
      case .noop:
        break
      }
    }

    private static func makePipeInstanceBits(pipeName: String, first: Bool) -> UInt {
      let wide = Array(pipeName.utf16) + [0]
      let openMode =
        DWORD(PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED)
        | (first ? DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) : 0)
      let pipeMode = DWORD(
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS
      )
      let raw = wide.withUnsafeBufferPointer { buf in
        unsafe CreateNamedPipeW(
          buf.baseAddress, openMode, pipeMode,
          DWORD(PIPE_UNLIMITED_INSTANCES), 8_192, 8_192, 250, nil
        )
      }
      guard let active = unsafe raw, unsafe active != INVALID_HANDLE_VALUE else { return 0 }
      return UInt(bitPattern: active)
    }

    private func runLoop() {
      control.withLock { $0.workerThreadID = UInt64(GetCurrentThreadId()) }
      guard let ioEvent = unsafe CreateEventW(nil, true, false, nil) else {
        closeInitialPipeIfUnused()
        finishWorker()
        return
      }
      let ioEventBits = UInt(bitPattern: ioEvent)
      defer { _ = unsafe CloseHandle(ioEvent) }
      let stopEventBits = control.withLock { $0.stopEventBits }

      while !control.withLock({ $0.stopped }) {
        let pipeBits = takeNextPipeBits()
        guard pipeBits != 0, let activePipe = unsafe HANDLE(bitPattern: pipeBits) else { break }
        if unsafe waitForClient(
          pipe: activePipe, ioEventBits: ioEventBits, stopEventBits: stopEventBits)
        {
          unsafe handleClient(
            pipe: activePipe, ioEventBits: ioEventBits, stopEventBits: stopEventBits)
          _ = unsafe DisconnectNamedPipe(activePipe)
        }
        _ = unsafe CloseHandle(activePipe)
      }
      closeInitialPipeIfUnused()
      finishWorker()
    }

    private func takeNextPipeBits() -> UInt {
      let existing = control.withLock { state -> UInt in
        let first = state.initialPipeBits
        state.initialPipeBits = 0
        return first
      }
      if existing != 0 { return existing }
      return Self.makePipeInstanceBits(pipeName: pipeName, first: false)
    }

    private func waitForClient(pipe: HANDLE, ioEventBits: UInt, stopEventBits: UInt) -> Bool {
      guard let ioEvent = unsafe HANDLE(bitPattern: ioEventBits) else { return false }
      var ov = unsafe OVERLAPPED()
      unsafe ov.hEvent = ioEvent
      _ = unsafe ResetEvent(ioEvent)
      return withUnsafeMutablePointer(to: &ov) { operation in
        if unsafe ConnectNamedPipe(pipe, operation) { return true }
        let err = GetLastError()
        if err == DWORD(ERROR_PIPE_CONNECTED) { return true }
        guard err == DWORD(ERROR_IO_PENDING) else { return false }
        return unsafe SingleInstanceHandoff.waitOverlapped(
          pipe: pipe, ov: operation, ioEventBits: ioEventBits,
          stopEventBits: stopEventBits, deadline: nil
        ) != nil
      }
    }

    private func handleClient(pipe: HANDLE, ioEventBits: UInt, stopEventBits: UInt) {
      let deadline = ContinuousClock.now + .milliseconds(500)
      var scratch = [UInt8](repeating: 0, count: 4_096)
      var collected: [UInt8] = []
      var complete = false
      while collected.count < SingleInstanceHandoff.maxPayloadBytes {
        if control.withLock({ $0.stopped }) { return }
        let limit = min(scratch.count, SingleInstanceHandoff.maxPayloadBytes - collected.count)
        let step = unsafe SingleInstanceHandoff.readOverlappedChunk(
          pipe: pipe, buffer: &scratch, maxCount: limit,
          ioEventBits: ioEventBits, stopEventBits: stopEventBits, deadline: deadline
        )
        if step.count > 0 {
          collected.append(contentsOf: scratch[0..<step.count])
          if collected.count >= 2
            && collected[collected.count - 2] == 0x0A
            && collected[collected.count - 1] == 0x0A
          {
            complete = true
            break
          }
        }
        if step.eof {
          complete = true
          break
        }
        if !step.ok { return }
      }
      guard complete && !control.withLock({ $0.stopped }) else { return }
      let urls = SingleInstanceHandoff.parseForwardedPayload(
        collected, allowedSchemes: allowedSchemes, allowHTTP: allowHTTP
      )
      if unsafe SingleInstanceHandoff.writeOverlapped(
        pipe: pipe, bytes: [0x4F, 0x4B, 0x0A],
        ioEventBits: ioEventBits, stopEventBits: stopEventBits, deadline: deadline
      ) {
        // Disconnect discards unread bytes. The client closes after reading the ACK, so wait
        // for EOF within this request's deadline. Any extra input also ends the exchange.
        _ = unsafe SingleInstanceHandoff.readOverlappedChunk(
          pipe: pipe, buffer: &scratch, maxCount: 1,
          ioEventBits: ioEventBits, stopEventBits: stopEventBits, deadline: deadline
        )
      }
      if !urls.isEmpty {
        onURLs(urls)
        wake()
      }
    }

    private func finishWorker() {
      let shouldSignal = control.withLock { state -> Bool in
        state.running = false
        // A thread ID can be reused after exit. Only this live worker can self-stop.
        state.workerThreadID = 0
        return state.selfStopped
      }
      if shouldSignal {
        signalDoneEvent()
      }
    }

    private func signalDoneEvent() {
      let doneBits = control.withLock { $0.doneEventBits }
      if doneBits != 0, let ev = unsafe HANDLE(bitPattern: doneBits) {
        _ = unsafe SetEvent(ev)
      }
    }

    private func closeInitialPipeIfUnused() {
      let pipeBits = control.withLock { state -> UInt in
        let b = state.initialPipeBits
        state.initialPipeBits = 0
        return b
      }
      if pipeBits != 0, let p = unsafe HANDLE(bitPattern: pipeBits) {
        _ = unsafe CloseHandle(p)
      }
    }

    private func closeEventHandles() {
      let (stopBits, doneBits) = control.withLock { state -> (UInt, UInt) in
        let s = state.stopEventBits
        let d = state.doneEventBits
        state.stopEventBits = 0
        state.doneEventBits = 0
        return (s, d)
      }
      if stopBits != 0, let ev = unsafe HANDLE(bitPattern: stopBits) { _ = unsafe CloseHandle(ev) }
      if doneBits != 0, let ev = unsafe HANDLE(bitPattern: doneBits) { _ = unsafe CloseHandle(ev) }
    }
  }
#endif
