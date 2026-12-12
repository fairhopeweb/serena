#if os(Windows)
  private import NIOPosix
  private import Synchronization
  private import WinSDK

  extension MCPStdioSession {
    static func runWindows(
      maxLineBytes: Int,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      let input = unsafe GetStdHandle(STD_INPUT_HANDLE)
      let output = unsafe GetStdHandle(STD_OUTPUT_HANDLE)
      try await runWindows(
        inputBits: UInt(bitPattern: input), outputBits: UInt(bitPattern: output),
        maxLineBytes: maxLineBytes, handleLine: handleLine
      )
    }

    /// Borrows both handles through worker shutdown. No stream buffer: the next 4 KiB read
    /// is issued only when every response from the current chunk has reached the peer.
    static func runWindows(
      inputBits: UInt,
      outputBits: UInt,
      maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      let worker = WindowsStdioWorker()
      try await NIOThreadPool.singleton.runIfActive { worker.pool.start() }
      do {
        try await withTaskCancellationHandler {
          try await pumpChunks(maxLineBytes: maxLineBytes) {
            try await worker.perform { try WindowsStdioWorker.readChunk(inputBits) }
          } process: { line in
            guard let reply = await handleLine(line), !Task.isCancelled else { return }
            try await worker.perform { try WindowsStdioWorker.writeLine(reply, outputBits) }
          }
        } onCancel: {
          worker.cancel()
        }
      } catch WindowsStdioWorker.PeerClosed.output {
        // An MCP client may close its read end before it closes stdin.
      } catch {
        try? await worker.pool.shutdownGracefully()
        throw error
      }
      try await worker.pool.shutdownGracefully()
    }
  }

  /// A dedicated worker keeps idle stdin off both the cooperative executor and the shared
  /// file pool. The worker publishes a real thread handle only during a blocking operation.
  @safe
  private final class WindowsStdioWorker: Sendable {
    enum PeerClosed: Error { case output }

    private enum State: Sendable {
      case idle
      case active(UInt)
      case cancelled
    }

    let pool = NIOThreadPool(numberOfThreads: 1)
    private let state = Mutex(State.idle)

    func perform<T: Sendable>(
      _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
      try Task.checkCancellation()
      let result = try await pool.runIfActive { [self] in
        guard let thread = unsafe OpenThread(DWORD(THREAD_TERMINATE), false, GetCurrentThreadId())
        else {
          throw PackageError.fileOperationFailed(
            operation: "OpenThread", path: "stdio", reason: "win32 \(GetLastError())"
          )
        }
        defer { _ = unsafe CloseHandle(thread) }
        let bits = UInt(bitPattern: thread)
        try state.withLock { phase in
          guard case .idle = phase else { throw CancellationError() }
          phase = .active(bits)
        }
        // Unpublish under the same lock as CancelSynchronousIo before closing the handle.
        defer { state.withLock { $0 = .idle } }
        return try operation()
      }
      try Task.checkCancellation()
      return result
    }

    func cancel() {
      guard interrupt() else { return }
      // Cancellation can land after registration but just before ReadFile/WriteFile. In that
      // window Windows finds no pending I/O; retry until the worker has left the operation.
      Task.detached { [self] in
        repeat {
          try? await Task.sleep(for: .milliseconds(10))
        } while interrupt()
      }
    }

    private func interrupt() -> Bool {
      state.withLock { phase in
        guard case .active(let bits) = phase, let handle = unsafe HANDLE(bitPattern: bits) else {
          phase = .cancelled
          return false
        }
        _ = unsafe CancelSynchronousIo(handle)
        return true
      }
    }

    static func readChunk(_ bits: UInt) throws -> [UInt8] {
      guard let handle = unsafe HANDLE(bitPattern: bits), unsafe handle != INVALID_HANDLE_VALUE
      else { return [] }
      var scratch = [UInt8](repeating: 0, count: 4_096)
      var count: DWORD = 0
      let ok = scratch.withUnsafeMutableBytes { raw in
        unsafe ReadFile(handle, raw.baseAddress, DWORD(raw.count), &count, nil)
      }
      if !ok {
        let code = GetLastError()
        if code == DWORD(ERROR_BROKEN_PIPE) || code == DWORD(ERROR_HANDLE_EOF) { return [] }
        if code == DWORD(ERROR_OPERATION_ABORTED) { throw CancellationError() }
        throw PackageError.fileOperationFailed(
          operation: "read", path: "stdin", reason: "win32 \(code)"
        )
      }
      return Array(scratch.prefix(Int(count)))
    }

    static func writeLine(_ line: String, _ bits: UInt) throws {
      guard let handle = unsafe HANDLE(bitPattern: bits), unsafe handle != INVALID_HANDLE_VALUE
      else {
        throw PackageError.fileOperationFailed(
          operation: "write", path: "stdout", reason: "invalid handle"
        )
      }
      let bytes = Array((line + "\n").utf8)
      var offset = 0
      while offset < bytes.count {
        var count: DWORD = 0
        let ok = bytes.withUnsafeBytes { raw in
          unsafe WriteFile(
            handle, raw.baseAddress?.advanced(by: offset), DWORD(clamping: raw.count - offset),
            &count, nil
          )
        }
        guard ok && count > 0 else {
          let code = GetLastError()
          if code == DWORD(ERROR_BROKEN_PIPE) || code == DWORD(ERROR_NO_DATA) {
            throw PeerClosed.output
          }
          if code == DWORD(ERROR_OPERATION_ABORTED) { throw CancellationError() }
          throw PackageError.fileOperationFailed(
            operation: "write", path: "stdout", reason: "win32 \(code)"
          )
        }
        offset += Int(count)
      }
    }
  }
#endif
