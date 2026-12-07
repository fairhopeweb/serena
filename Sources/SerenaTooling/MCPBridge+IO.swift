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
    if !bytes.isEmpty {
      storage.append(contentsOf: bytes)
    }

    var lines: [String] = []
    var cursor = scannedOffset
    while cursor < storage.count {
      if storage[cursor] == 0x0A {
        let line = try Self.decodeBoundedLine(
          from: storage,
          start: readHead,
          end: cursor,
          maxLineBytes: maxLineBytes
        )
        lines.append(line)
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
    guard readHead < storage.count else {
      storage.removeAll(keepingCapacity: false)
      readHead = 0
      scannedOffset = 0
      return nil
    }
    let line = try Self.decodeBoundedLine(
      from: storage,
      start: readHead,
      end: storage.count,
      maxLineBytes: maxLineBytes
    )
    storage.removeAll(keepingCapacity: false)
    readHead = 0
    scannedOffset = 0
    return line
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
    if lineEnd > start && storage[lineEnd - 1] == 0x0D {
      lineEnd -= 1
    }
    if (lineEnd - start) > maxLineBytes {
      throw .invalidConfiguration("MCP stdio input line exceeded \(maxLineBytes) bytes")
    }
    guard let decoded = String(validating: storage[start..<lineEnd], as: UTF8.self) else {
      throw .fileOperationFailed(operation: "read", path: "stdin", reason: "invalid UTF-8")
    }
    return decoded
  }
}

/// Off-pool dedicated OS-thread stdin reader pumping framed lines into an `AsyncThrowingStream`.
@safe
internal enum MCPStdioStream {
  private final class ReaderBox: @unchecked Sendable {
    let continuation: AsyncThrowingStream<String, any Error>.Continuation
    let maxLineBytes: Int
    let stopped = Mutex(false)

    init(continuation: AsyncThrowingStream<String, any Error>.Continuation, maxLineBytes: Int) {
      self.continuation = continuation
      self.maxLineBytes = maxLineBytes
    }

    var isStopped: Bool {
      stopped.withLock { $0 }
    }

    func markStopped() {
      stopped.withLock { $0 = true }
    }
  }

  internal static func makeLineStream(
    maxLineBytes: Int = MCPStdioLineBuffer.defaultMaxLineBytes
  ) -> AsyncThrowingStream<String, any Error> {
    AsyncThrowingStream { continuation in
      let box = ReaderBox(continuation: continuation, maxLineBytes: maxLineBytes)
      continuation.onTermination = { _ in
        box.markStopped()
      }
      if !Self.spawnReaderThread(box: box) {
        continuation.finish(
          throwing: PackageError.fileOperationFailed(
            operation: "spawn",
            path: "stdin",
            reason: "failed to start stdin reader thread"
          )
        )
      }
    }
  }

  private static func spawnReaderThread(box: ReaderBox) -> Bool {
    let rawBox = unsafe Unmanaged.passRetained(box).toOpaque()
    let started: Bool
    #if canImport(Darwin) || canImport(Musl)
      started = unsafe Self.spawnNullablePthread(rawBox: rawBox)
    #elseif canImport(Glibc) || canImport(Android)
      started = unsafe Self.spawnNumericPthread(rawBox: rawBox)
    #elseif os(Windows)
      started = unsafe Self.spawnWindowsThread(rawBox: rawBox)
    #else
      started = false
    #endif
    if !started {
      unsafe Unmanaged<ReaderBox>.fromOpaque(rawBox).release()
    }
    return started
  }

  #if canImport(Darwin) || canImport(Musl)
    private static func spawnNullablePthread(rawBox: UnsafeMutableRawPointer) -> Bool {
      var thread: pthread_t?
      #if canImport(Darwin)
        let status: Int32 = unsafe pthread_create(
          &thread,
          nil,
          { context in
            unsafe MCPStdioStream.runReader(context: context)
            return nil
          },
          rawBox
        )
      #else
        let status: Int32 = unsafe pthread_create(
          &thread,
          nil,
          { context in
            if let context = unsafe context {
              unsafe MCPStdioStream.runReader(context: context)
            }
            return nil
          },
          rawBox
        )
      #endif
      guard status == 0 else { return false }
      if let thread = unsafe thread {
        unsafe pthread_detach(thread)
      }
      return true
    }
  #elseif canImport(Glibc) || canImport(Android)
    private static func spawnNumericPthread(rawBox: UnsafeMutableRawPointer) -> Bool {
      var thread: pthread_t = 0
      let status: Int32 = unsafe pthread_create(
        &thread,
        nil,
        { context in
          if let context = unsafe context {
            unsafe MCPStdioStream.runReader(context: context)
          }
          return nil
        },
        rawBox
      )
      guard status == 0 else { return false }
      _ = pthread_detach(thread)
      return true
    }
  #elseif os(Windows)
    private static func spawnWindowsThread(rawBox: UnsafeMutableRawPointer) -> Bool {
      var threadID: DWORD = 0
      let handle: HANDLE? = unsafe CreateThread(
        nil,
        0,
        { context -> DWORD in
          if let context = unsafe context {
            unsafe MCPStdioStream.runReader(context: context)
          }
          return 0
        },
        rawBox,
        0,
        &threadID
      )
      guard let handle = unsafe handle else { return false }
      _ = unsafe CloseHandle(handle)
      return true
    }
  #endif

  private static func runReader(context: UnsafeMutableRawPointer) {
    let box = unsafe Unmanaged<ReaderBox>.fromOpaque(context).takeRetainedValue()
    var framer = MCPStdioLineBuffer(maxLineBytes: box.maxLineBytes)

    do {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        try Self.pumpPOSIXStdin(box: box, framer: &framer)
      #elseif os(Windows)
        try Self.pumpWindowsStdin(box: box, framer: &framer)
      #endif
      if !box.isStopped, let tail = try framer.finish() {
        box.continuation.yield(tail)
      }
      box.continuation.finish()
    } catch {
      box.continuation.finish(throwing: error)
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func pumpPOSIXStdin(
      box: ReaderBox,
      framer: inout MCPStdioLineBuffer
    ) throws(PackageError) {
      var scratch = [UInt8](repeating: 0, count: 4_096)
      while !box.isStopped {
        var pfd = pollfd(fd: STDIN_FILENO, events: Int16(truncatingIfNeeded: POLLIN), revents: 0)
        let ready = unsafe poll(&pfd, 1, 100)
        if ready == 0 {
          continue
        }
        if ready < 0 {
          if errno == EINTR {
            continue
          }
          throw .fileOperationFailed(operation: "poll", path: "stdin", reason: "errno \(errno)")
        }
        let count: Int = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(STDIN_FILENO, base, raw.count)
        }
        if count > 0 {
          let lines = try framer.append(Array(scratch[0..<count]))
          for line in lines {
            if box.isStopped { return }
            box.continuation.yield(line)
          }
        } else if count == 0 {
          return
        } else if errno == EINTR {
          continue
        } else {
          throw .fileOperationFailed(operation: "read", path: "stdin", reason: "errno \(errno)")
        }
      }
    }
  #elseif os(Windows)
    private static func pumpWindowsStdin(
      box: ReaderBox,
      framer: inout MCPStdioLineBuffer
    ) throws(PackageError) {
      let rawHandle = unsafe GetStdHandle(STD_INPUT_HANDLE)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        return
      }
      var scratch = [UInt8](repeating: 0, count: 4_096)
      while !box.isStopped {
        var bytesRead: DWORD = 0
        let ok: Bool = scratch.withUnsafeMutableBytes { raw in
          unsafe ReadFile(handle, raw.baseAddress, DWORD(raw.count), &bytesRead, nil)
        }
        if !ok {
          let err = GetLastError()
          if err == DWORD(ERROR_BROKEN_PIPE) || err == DWORD(ERROR_HANDLE_EOF) {
            return
          }
          throw .fileOperationFailed(operation: "read", path: "stdin", reason: "win32 \(err)")
        }
        if bytesRead == 0 {
          return
        }
        let lines = try framer.append(Array(scratch[0..<Int(bytesRead)]))
        for line in lines {
          if box.isStopped { return }
          box.continuation.yield(line)
        }
      }
    }
  #endif
}

/// Unbuffered cross-platform UTF-8 line writer for MCP stdio responses.
@safe
internal enum MCPStdioWriter {
  internal static func writeLine(_ line: String) throws(PackageError) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let bytes = Array((line + "\n").utf8)
      var offset = 0
      while offset < bytes.count {
        let written: Int = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe write(STDOUT_FILENO, base.advanced(by: offset), bytes.count - offset)
        }
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          throw .fileOperationFailed(operation: "write", path: "stdout", reason: "errno \(errno)")
        }
      }
    #elseif os(Windows)
      let bytes = Array((line + "\n").utf8)
      let rawHandle = unsafe GetStdHandle(STD_OUTPUT_HANDLE)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        throw .fileOperationFailed(operation: "write", path: "stdout", reason: "invalid handle")
      }
      var offset = 0
      while offset < bytes.count {
        var stepWritten: DWORD = 0
        let remaining = bytes.count - offset
        let ok: Bool = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return false }
          let ptr = unsafe base.advanced(by: offset)
          return unsafe WriteFile(handle, ptr, DWORD(remaining), &stepWritten, nil)
        }
        guard ok && stepWritten > 0 else {
          throw .fileOperationFailed(
            operation: "write",
            path: "stdout",
            reason: "win32 \(GetLastError())"
          )
        }
        offset += Int(stepWritten)
      }
    #else
      print(line)
    #endif
  }
}
