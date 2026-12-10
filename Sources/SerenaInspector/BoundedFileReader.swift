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

/// Typed errors thrown by `BoundedFileReader` when validating or reading local files safely.
package enum BoundedFileReadError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidPath
  case notFound
  case notRegularFile
  case fileTooLarge(limit: Int)
  case ioFailed(code: Int32)

  package var description: String {
    switch self {
    case .invalidPath:
      return "Invalid file path (empty or contains NUL byte)"
    case .notFound:
      return "File not found"
    case .notRegularFile:
      return
        "Path must refer to a regular file (FIFOs, directories, devices, and disallowed symlinks "
        + "are rejected)"
    case .fileTooLarge(let limit):
      return "File exceeds maximum allowed size (\(limit) bytes)"
    case .ioFailed(let code):
      return "File I/O failed (code: \(code))"
    }
  }
}

/// Isolated `@safe` non-blocking, fd/handle-based regular-file reader preventing TOCTOU swaps,
/// FIFO hangs, and unbounded OOM reads across POSIX and Windows.
@safe
package enum BoundedFileReader {
  private static let chunkBytes = 65_536

  /// Reads all bytes of a regular file at `path`, rejecting non-regular files and files exceeding
  /// `maxBytes` without buffering past `maxBytes`.
  package static func readAll(
    at path: String,
    maxBytes: Int,
    noFollow: Bool = false
  ) throws(BoundedFileReadError) -> [UInt8] {
    guard !path.isEmpty, !path.utf8.contains(0), maxBytes >= 0 else {
      throw .invalidPath
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = try Self.openPOSIX(path: path, noFollow: noFollow)
      defer { _ = close(fd) }
      let fileSize = try Self.statRegularPOSIX(fd: fd)
      if fileSize > Int64(maxBytes) {
        throw .fileTooLarge(limit: maxBytes)
      }
      return try Self.readBoundedChunksPOSIX(fd: fd, maxBytes: maxBytes, failOnOverflow: true).bytes
    #elseif os(Windows)
      let handle = try Self.openWindows(path: path, noFollow: noFollow)
      defer { _ = unsafe CloseHandle(handle) }
      let fileSize = try Self.statRegularWindows(handle: handle, noFollow: noFollow)
      if fileSize > Int64(maxBytes) {
        throw .fileTooLarge(limit: maxBytes)
      }
      return try Self.readBoundedChunksWindows(
        handle: handle, maxBytes: maxBytes, failOnOverflow: true
      ).bytes
    #else
      throw .ioFailed(code: -1)
    #endif
  }

  /// Seeks to the trailing `maxBytes` of a regular file at `path` and reads at most `maxBytes`
  /// without loading oversized files into memory.
  package static func readTail(
    at path: String,
    maxBytes: Int,
    noFollow: Bool = false
  ) throws(BoundedFileReadError) -> (bytes: [UInt8], fileSize: Int64, truncated: Bool) {
    guard !path.isEmpty, !path.utf8.contains(0), maxBytes >= 0 else {
      throw .invalidPath
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = try Self.openPOSIX(path: path, noFollow: noFollow)
      defer { _ = close(fd) }
      let fileSize = try Self.statRegularPOSIX(fd: fd)
      let seekOffset = max(Int64(0), fileSize - Int64(maxBytes))
      var truncated = fileSize > Int64(maxBytes)
      if seekOffset > 0 {
        guard lseek(fd, off_t(seekOffset), SEEK_SET) >= 0 else {
          throw .ioFailed(code: errno)
        }
      }
      let result = try Self.readBoundedChunksPOSIX(
        fd: fd, maxBytes: maxBytes, failOnOverflow: false
      )
      if result.sawMore { truncated = true }
      return (result.bytes, fileSize, truncated)
    #elseif os(Windows)
      let handle = try Self.openWindows(path: path, noFollow: noFollow)
      defer { _ = unsafe CloseHandle(handle) }
      let fileSize = try Self.statRegularWindows(handle: handle, noFollow: noFollow)
      let seekOffset = max(Int64(0), fileSize - Int64(maxBytes))
      var truncated = fileSize > Int64(maxBytes)
      if seekOffset > 0 {
        var offset = LARGE_INTEGER()
        offset.QuadPart = seekOffset
        guard unsafe SetFilePointerEx(handle, offset, nil, DWORD(FILE_BEGIN)) else {
          throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
        }
      }
      let result = try Self.readBoundedChunksWindows(
        handle: handle, maxBytes: maxBytes, failOnOverflow: false
      )
      if result.sawMore { truncated = true }
      return (result.bytes, fileSize, truncated)
    #else
      throw .ioFailed(code: -1)
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openPOSIX(path: String, noFollow: Bool) throws(BoundedFileReadError)
      -> Int32
    {
      var flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
      if noFollow {
        flags |= O_NOFOLLOW
      }
      let fd = path.withCString { pointer in
        unsafe open(pointer, flags)
      }
      guard fd >= 0 else {
        let code = errno
        if code == ENOENT { throw .notFound }
        if code == ELOOP || code == EISDIR || code == ENXIO { throw .notRegularFile }
        throw .ioFailed(code: code)
      }
      return fd
    }

    private static func statRegularPOSIX(fd: Int32) throws(BoundedFileReadError) -> Int64 {
      var st = stat()
      guard unsafe fstat(fd, &st) == 0 else {
        throw .ioFailed(code: errno)
      }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
        throw .notRegularFile
      }
      return max(Int64(st.st_size), 0)
    }

    private static func readBoundedChunksPOSIX(
      fd: Int32,
      maxBytes: Int,
      failOnOverflow: Bool
    ) throws(BoundedFileReadError) -> (bytes: [UInt8], sawMore: Bool) {
      var out: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: Self.chunkBytes)
      while true {
        let remaining = maxBytes - out.count
        let toRead = min(Self.chunkBytes, remaining + 1)
        let n: Int = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(fd, base, toRead)
        }
        if n > 0 {
          if n > remaining {
            if failOnOverflow { throw .fileTooLarge(limit: maxBytes) }
            if remaining > 0 {
              out.append(contentsOf: scratch[0..<remaining])
            }
            return (out, true)
          }
          out.append(contentsOf: scratch[0..<n])
        } else if n == 0 {
          return (out, false)
        } else {
          let code = errno
          if code == EINTR { continue }
          throw .ioFailed(code: code)
        }
      }
    }
  #elseif os(Windows)
    private static func openWindows(
      path: String,
      noFollow: Bool
    ) throws(BoundedFileReadError) -> HANDLE {
      let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
      let flags = noFollow ? DWORD(FILE_FLAG_OPEN_REPARSE_POINT) : DWORD(FILE_ATTRIBUTE_NORMAL)
      let raw = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe CreateFileW(
          wide, DWORD(GENERIC_READ), share, nil, DWORD(OPEN_EXISTING), flags, nil
        )
      }
      guard let handle = unsafe raw, unsafe handle != INVALID_HANDLE_VALUE else {
        let code = GetLastError()
        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) {
          throw .notFound
        }
        throw .ioFailed(code: Int32(truncatingIfNeeded: code))
      }
      return handle
    }

    private static func statRegularWindows(
      handle: HANDLE,
      noFollow: Bool
    ) throws(BoundedFileReadError) -> Int64 {
      guard unsafe GetFileType(handle) == DWORD(FILE_TYPE_DISK) else {
        throw .notRegularFile
      }
      var info = BY_HANDLE_FILE_INFORMATION()
      guard unsafe GetFileInformationByHandle(handle, &info) else {
        throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
      }
      if (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
        throw .notRegularFile
      }
      if noFollow && (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0 {
        throw .notRegularFile
      }
      var size = LARGE_INTEGER()
      guard unsafe GetFileSizeEx(handle, &size) else {
        throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
      }
      return max(size.QuadPart, 0)
    }

    private static func readBoundedChunksWindows(
      handle: HANDLE,
      maxBytes: Int,
      failOnOverflow: Bool
    ) throws(BoundedFileReadError) -> (bytes: [UInt8], sawMore: Bool) {
      var out: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: Self.chunkBytes)
      while true {
        let remaining = maxBytes - out.count
        let toRead = DWORD(min(Self.chunkBytes, remaining + 1))
        var bytesRead: DWORD = 0
        let ok: Bool = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return false }
          return unsafe ReadFile(handle, base, toRead, &bytesRead, nil)
        }
        guard ok else {
          throw .ioFailed(code: Int32(truncatingIfNeeded: GetLastError()))
        }
        let n = Int(bytesRead)
        if n == 0 { return (out, false) }
        if n > remaining {
          if failOnOverflow { throw .fileTooLarge(limit: maxBytes) }
          if remaining > 0 {
            out.append(contentsOf: scratch[0..<remaining])
          }
          return (out, true)
        }
        out.append(contentsOf: scratch[0..<n])
      }
    }
  #endif
}
