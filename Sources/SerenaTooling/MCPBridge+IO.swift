private import NIOCore
private import NIOPosix
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// Amortized O(N) newline-delimited UTF-8 line framer with per-line length bounds and pipelining.
public struct MCPStdioLineBuffer: Sendable {
  /// Default per-line frame cap (4 MiB) matching `SerenaInspector`.
  public static let defaultMaxLineBytes: Int = 4_194_304

  public let maxLineBytes: Int
  private var storage: [UInt8] = []
  private var readHead: Int = 0
  private var scannedOffset: Int = 0

  public init(maxLineBytes: Int = defaultMaxLineBytes) {
    self.maxLineBytes = max(maxLineBytes, 1)
  }

  /// Appends incoming `bytes`, scanning only newly added bytes for `\n` and returning all
  /// completed UTF-8 lines (stripping a single trailing `\r`).
  public mutating func append(_ bytes: [UInt8]) throws(PackageError) -> [String] {
    if !bytes.isEmpty { storage.append(contentsOf: bytes) }
    var lines: [String] = []
    var cursor = scannedOffset
    while cursor < storage.count {
      if storage[cursor] == 0x0A {
        lines.append(
          try Self.decodeBoundedLine(
            from: storage,
            start: readHead,
            end: cursor,
            maxLineBytes: maxLineBytes
          )
        )
        readHead = cursor + 1
      }
      cursor += 1
    }
    scannedOffset = storage.count

    let pendingLength = storage.count - readHead
    let effectivePending =
      (pendingLength > 0 && storage[storage.count - 1] == 0x0D)
      ? (pendingLength - 1)
      : pendingLength
    if effectivePending > maxLineBytes {
      throw .invalidConfiguration("MCP stdio input line exceeded \(maxLineBytes) bytes")
    }
    compactIfNeeded()
    return lines
  }

  /// Flushes any trailing unterminated bytes at EOF as a final validated UTF-8 line.
  public mutating func finish() throws(PackageError) -> String? {
    defer {
      storage.removeAll(keepingCapacity: false)
      readHead = 0
      scannedOffset = 0
    }
    guard readHead < storage.count else { return nil }
    return try Self.decodeBoundedLine(
      from: storage,
      start: readHead,
      end: storage.count,
      maxLineBytes: maxLineBytes
    )
  }

  private mutating func compactIfNeeded() {
    if readHead == storage.count {
      storage.removeAll(keepingCapacity: true)
      readHead = 0
      scannedOffset = 0
    } else if readHead >= 4_096 && readHead * 2 >= storage.count {
      storage.removeFirst(readHead)
      scannedOffset -= readHead
      readHead = 0
    }
  }

  private static func decodeBoundedLine(
    from storage: [UInt8],
    start: Int,
    end: Int,
    maxLineBytes: Int
  ) throws(PackageError) -> String {
    var lineEnd = end
    if lineEnd > start && storage[lineEnd - 1] == 0x0D { lineEnd -= 1 }
    if (lineEnd - start) > maxLineBytes {
      throw .invalidConfiguration("MCP stdio input line exceeded \(maxLineBytes) bytes")
    }
    guard let decoded = String(validating: storage[start..<lineEnd], as: UTF8.self) else {
      throw .fileOperationFailed(operation: "read", path: "stdin", reason: "invalid UTF-8")
    }
    return decoded
  }
}

#if !os(Windows)
  private struct MCPLineFramingDecoder: ByteToMessageDecoder {
    typealias InboundOut = String
    private var framer: MCPStdioLineBuffer

    init(maxLineBytes: Int) {
      self.framer = MCPStdioLineBuffer(maxLineBytes: maxLineBytes)
    }

    mutating func decode(
      context: ChannelHandlerContext,
      buffer: inout ByteBuffer
    ) throws -> DecodingState {
      guard buffer.readableBytes > 0, let bytes = buffer.readBytes(length: buffer.readableBytes)
      else {
        return .needMoreData
      }
      for line in try framer.append(bytes) {
        context.fireChannelRead(wrapInboundOut(line))
      }
      return .needMoreData
    }

    mutating func decodeLast(
      context: ChannelHandlerContext,
      buffer: inout ByteBuffer,
      seenEOF: Bool
    ) throws -> DecodingState {
      if buffer.readableBytes > 0, let bytes = buffer.readBytes(length: buffer.readableBytes) {
        for line in try framer.append(bytes) {
          context.fireChannelRead(wrapInboundOut(line))
        }
      }
      if let tail = try framer.finish() {
        context.fireChannelRead(wrapInboundOut(tail))
      }
      return .needMoreData
    }
  }

  private struct MCPLineFramingEncoder: MessageToByteEncoder {
    typealias OutboundIn = String

    func encode(data: String, out: inout ByteBuffer) {
      out.reserveCapacity(minimumWritableBytes: data.utf8.count + 1)
      out.writeString(data)
      out.writeInteger(UInt8(0x0A))
    }
  }
#endif

/// Cross-platform async stdio driver for `MCPServerBridge` backed by `NIOPipeBootstrap` on POSIX
/// and `CancelSynchronousIo`-managed pipe I/O on Windows.
@safe
internal enum MCPStdioSession {
  internal static func run(
    maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes,
    handleLine: @Sendable (String) async -> String?
  ) async throws {
    #if !os(Windows)
      try await Self.run(
        inputFD: STDIN_FILENO,
        outputFD: STDOUT_FILENO,
        maxLineBytes: maxLineBytes,
        handleLine: handleLine
      )
    #else
      try await Self.runWindows(maxLineBytes: maxLineBytes, handleLine: handleLine)
    #endif
  }

  #if !os(Windows)
    /// Runs an async MCP stdio session over duplicated copies of `inputFD` and `outputFD` so
    /// closing the channel never closes the caller's original descriptors.
    internal static func run(
      inputFD: Int32,
      outputFD: Int32,
      maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      let dupIn = dup(inputFD)
      guard dupIn >= 0 else {
        let code = errno
        throw PackageError.fileOperationFailed(
          operation: "dup", path: "stdin", reason: "errno \(code)"
        )
      }
      let dupOut = dup(outputFD)
      guard dupOut >= 0 else {
        let code = errno
        _ = close(dupIn)
        throw PackageError.fileOperationFailed(
          operation: "dup", path: "stdout", reason: "errno \(code)"
        )
      }
      if Self.isPipeCompatibleDescriptor(dupIn) && Self.isPipeCompatibleDescriptor(dupOut) {
        try await Self.runNIOPipe(
          inputFD: dupIn,
          outputFD: dupOut,
          maxLineBytes: maxLineBytes,
          handleLine: handleLine
        )
      } else {
        defer {
          _ = close(dupIn)
          _ = close(dupOut)
        }
        try await Self.runRegularFileFallback(
          inputFD: dupIn,
          outputFD: dupOut,
          maxLineBytes: maxLineBytes,
          handleLine: handleLine
        )
      }
    }

    internal static func isPipeCompatibleDescriptor(_ fd: Int32) -> Bool {
      var info = stat()
      guard unsafe fstat(fd, &info) == 0 else { return false }
      switch info.st_mode & S_IFMT {
      case S_IFIFO, S_IFSOCK: return true
      case S_IFCHR: return isatty(fd) != 0
      default: return false
      }
    }

    private static func runNIOPipe(
      inputFD: Int32,
      outputFD: Int32,
      maxLineBytes: Int,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      typealias PipeChannel = NIOAsyncChannel<String, String>
      let lineCap = max(maxLineBytes, 1)
      let nioTookOwnership = Mutex(false)
      let channel: PipeChannel
      do {
        channel = try await NIOPipeBootstrap(group: MultiThreadedEventLoopGroup.singleton)
          .channelOption(.allowRemoteHalfClosure, value: true)
          .takingOwnershipOfDescriptors(input: inputFD, output: outputFD) { raw in
            nioTookOwnership.withLock { $0 = true }
            return raw.eventLoop.makeCompletedFuture {
              try raw.pipeline.syncOperations.addHandler(
                ByteToMessageHandler(MCPLineFramingDecoder(maxLineBytes: lineCap))
              )
              try raw.pipeline.syncOperations.addHandler(
                MessageToByteHandler(MCPLineFramingEncoder())
              )
              return try PipeChannel(wrappingChannelSynchronously: raw)
            }
          }
      } catch {
        if !nioTookOwnership.withLock({ $0 }) {
          _ = close(inputFD)
          _ = close(outputFD)
        }
        throw error
      }

      let rawChannel = channel.channel
      do {
        try await withTaskCancellationHandler {
          try await channel.executeThenClose { inbound, outbound in
            for try await line in inbound {
              if Task.isCancelled { break }
              if let responseLine = await handleLine(line) {
                try await outbound.write(responseLine)
              }
            }
          }
        } onCancel: {
          rawChannel.close(promise: nil)
        }
      } catch let error as ChannelError
        where error == .ioOnClosedChannel || error == .eof || error == .alreadyClosed
      {
        return
      } catch let error as IOError where error.errnoCode == EPIPE {
        return
      }
    }

    private static func runRegularFileFallback(
      inputFD: Int32,
      outputFD: Int32,
      maxLineBytes: Int,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      var framer = MCPStdioLineBuffer(maxLineBytes: maxLineBytes)
      while !Task.isCancelled {
        let chunk: [UInt8] = try await NIOThreadPool.singleton.runIfActive {
          try Self.readPOSIXChunk(fd: inputFD)
        }
        if chunk.isEmpty { break }
        for line in try framer.append(chunk) {
          if Task.isCancelled { return }
          if let responseLine = await handleLine(line) {
            try await Self.writePOSIXLineAsync(responseLine, to: outputFD)
          }
        }
      }
      if !Task.isCancelled, let tail = try framer.finish(),
        let responseLine = await handleLine(tail)
      {
        try await Self.writePOSIXLineAsync(responseLine, to: outputFD)
      }
    }

    private static func readPOSIXChunk(fd: Int32) throws(PackageError) -> [UInt8] {
      var scratch = [UInt8](repeating: 0, count: 4_096)
      while true {
        let count: Int = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(fd, base, raw.count)
        }
        if count > 0 { return Array(scratch[0..<count]) }
        if count == 0 { return [] }
        if errno == EINTR { continue }
        throw .fileOperationFailed(operation: "read", path: "stdin", reason: "errno \(errno)")
      }
    }

    private static func writePOSIXLineAsync(_ line: String, to fd: Int32) async throws {
      let bytes = Array((line + "\n").utf8)
      try await NIOThreadPool.singleton.runIfActive {
        var offset = 0
        while offset < bytes.count {
          let written: Int = bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return 0 }
            return unsafe write(fd, base.advanced(by: offset), bytes.count - offset)
          }
          if written > 0 {
            offset += written
          } else if written < 0 && errno == EINTR {
            continue
          } else if written < 0 && errno == EPIPE {
            return
          } else {
            throw PackageError.fileOperationFailed(
              operation: "write",
              path: "stdout",
              reason: "errno \(errno)"
            )
          }
        }
      }
    }
  #else
    @safe
    private final class WindowsReaderState: Sendable {
      private struct State: Sendable {
        var stopped: Bool = false
        var exited: Bool = false
        var threadHandleBits: UInt = 0
      }

      let continuation: AsyncThrowingStream<String, any Error>.Continuation
      let maxLineBytes: Int
      private let state = Mutex(State())

      init(continuation: AsyncThrowingStream<String, any Error>.Continuation, maxLineBytes: Int) {
        self.continuation = continuation
        self.maxLineBytes = maxLineBytes
      }

      deinit {
        let remainingBits: UInt = state.withLock { current in
          let bits = current.threadHandleBits
          current.threadHandleBits = 0
          return bits
        }
        if remainingBits != 0, let handle = unsafe HANDLE(bitPattern: remainingBits) {
          _ = unsafe CloseHandle(handle)
        }
      }

      var isStopped: Bool { state.withLock { $0.stopped } }

      func attachThreadHandleBits(_ bits: UInt) {
        let closeImmediately: Bool = state.withLock { current in
          if current.exited { return true }
          current.threadHandleBits = bits
          if current.stopped, let handle = unsafe HANDLE(bitPattern: bits) {
            _ = unsafe CancelSynchronousIo(handle)
          }
          return false
        }
        if closeImmediately, let handle = unsafe HANDLE(bitPattern: bits) {
          _ = unsafe CloseHandle(handle)
        }
      }

      func stopAndCancelIO() {
        state.withLock { current in
          current.stopped = true
          if current.threadHandleBits != 0,
            let handle = unsafe HANDLE(bitPattern: current.threadHandleBits)
          {
            _ = unsafe CancelSynchronousIo(handle)
          }
        }
      }

      func markExitedAndCloseThreadHandle() {
        let bitsToClose: UInt = state.withLock { current in
          current.exited = true
          let bits = current.threadHandleBits
          current.threadHandleBits = 0
          return bits
        }
        if bitsToClose != 0, let handle = unsafe HANDLE(bitPattern: bitsToClose) {
          _ = unsafe CloseHandle(handle)
        }
      }
    }

    private static func runWindows(
      maxLineBytes: Int,
      handleLine: @Sendable (String) async -> String?
    ) async throws {
      for try await line in Self.makeWindowsLineStream(maxLineBytes: maxLineBytes) {
        if Task.isCancelled { break }
        if let responseLine = await handleLine(line) { try Self.writeWindowsLine(responseLine) }
      }
    }

    private static func makeWindowsLineStream(
      maxLineBytes: Int
    ) -> AsyncThrowingStream<String, any Error> {
      AsyncThrowingStream { continuation in
        let box = WindowsReaderState(continuation: continuation, maxLineBytes: maxLineBytes)
        continuation.onTermination = { _ in box.stopAndCancelIO() }
        let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
        var threadID: DWORD = 0
        let handle: HANDLE? = unsafe CreateThread(
          nil,
          0,
          { context -> DWORD in
            if let context = unsafe context {
              unsafe MCPStdioSession.runWindowsReader(context: context)
            }
            return 0
          },
          rawBox,
          0,
          &threadID
        )
        guard let handle = unsafe handle else {
          unsafe Unmanaged<WindowsReaderState>.fromOpaque(rawBox).release()
          continuation.finish(
            throwing: PackageError.fileOperationFailed(
              operation: "spawn",
              path: "stdin",
              reason: "failed to start Windows stdin reader thread"
            )
          )
          return
        }
        box.attachThreadHandleBits(unsafe UInt(bitPattern: handle))
      }
    }

    private static func runWindowsReader(context: UnsafeMutableRawPointer) {
      let box = unsafe Unmanaged<WindowsReaderState>.fromOpaque(context).takeRetainedValue()
      defer { box.markExitedAndCloseThreadHandle() }
      var framer = MCPStdioLineBuffer(maxLineBytes: box.maxLineBytes)
      do {
        try Self.pumpWindowsStdin(box: box, framer: &framer)
        if !box.isStopped, let tail = try framer.finish() { box.continuation.yield(tail) }
        box.continuation.finish()
      } catch {
        box.continuation.finish(throwing: error)
      }
    }

    private static func pumpWindowsStdin(
      box: WindowsReaderState,
      framer: inout MCPStdioLineBuffer
    ) throws(PackageError) {
      let rawHandle = unsafe GetStdHandle(STD_INPUT_HANDLE)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else { return }
      var scratch = [UInt8](repeating: 0, count: 4_096)
      while !box.isStopped {
        var bytesRead: DWORD = 0
        let ok: Bool = scratch.withUnsafeMutableBytes { raw in
          unsafe ReadFile(handle, raw.baseAddress, DWORD(raw.count), &bytesRead, nil)
        }
        if !ok {
          let err = GetLastError()
          if err == DWORD(ERROR_BROKEN_PIPE) || err == DWORD(ERROR_HANDLE_EOF)
            || err == DWORD(ERROR_OPERATION_ABORTED)
          {
            return
          }
          throw .fileOperationFailed(operation: "read", path: "stdin", reason: "win32 \(err)")
        }
        if bytesRead == 0 { return }
        for line in try framer.append(Array(scratch[0..<Int(bytesRead)])) {
          if box.isStopped { return }
          box.continuation.yield(line)
        }
      }
    }

    private static func writeWindowsLine(_ line: String) throws(PackageError) {
      let bytes = Array((line + "\n").utf8)
      let rawHandle = unsafe GetStdHandle(STD_OUTPUT_HANDLE)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        throw .fileOperationFailed(operation: "write", path: "stdout", reason: "invalid handle")
      }
      var offset = 0
      while offset < bytes.count {
        var stepWritten: DWORD = 0
        let ok: Bool = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return false }
          return unsafe WriteFile(
            handle,
            base.advanced(by: offset),
            DWORD(bytes.count - offset),
            &stepWritten,
            nil
          )
        }
        guard ok && stepWritten > 0 else {
          let err = GetLastError()
          if err == DWORD(ERROR_BROKEN_PIPE) || err == DWORD(ERROR_NO_DATA) { return }
          throw .fileOperationFailed(operation: "write", path: "stdout", reason: "win32 \(err)")
        }
        offset += Int(stepWritten)
      }
    }
  #endif
}
