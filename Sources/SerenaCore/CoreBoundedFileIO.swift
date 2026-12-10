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

/// Result of a single-handle non-blocking bounded regular-file read.
package enum CoreBoundedFileReadResult: Sendable, Equatable {
  case ok([UInt8])
  case missing
  case oversized(Int64)
  case unreadable(String)
}

/// Isolated `@safe` single-FD/handle non-blocking regular-file reader preventing TOCTOU swaps,
/// FIFO hangs, and unbounded OOM reads across POSIX and Windows while following symlinks to
/// regular files.
@safe
package enum CoreBoundedFileIO {
  private static let chunkBytes = 65_536

  /// Opens `path` once in non-blocking mode, verifies it resolves to a regular file whose size
  /// does not exceed `maxBytes`, and reads its contents in bounded 64 KiB chunks.
  package static func readRegularFile(
    at path: String,
    maxBytes: Int
  ) -> CoreBoundedFileReadResult {
    guard !path.isEmpty, !path.utf8.contains(0), maxBytes >= 0 else {
      return .unreadable("invalid file path")
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return Self.readPOSIX(at: path, maxBytes: maxBytes)
    #elseif os(Windows)
      return Self.readWindows(at: path, maxBytes: maxBytes)
    #else
      return .unreadable("unsupported platform")
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func readPOSIX(at path: String, maxBytes: Int) -> CoreBoundedFileReadResult {
      let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
      let fd: Int32 = path.withCString { cPath in
        unsafe open(cPath, flags)
      }
      guard fd >= 0 else {
        let code = errno
        if code == ENOENT || code == ENOTDIR {
          return .missing
        }
        if code == EISDIR || code == ENXIO || code == ELOOP {
          return .unreadable("target is not a regular file")
        }
        return .unreadable("open errno \(code)")
      }
      defer { _ = close(fd) }

      var st = stat()
      guard unsafe fstat(fd, &st) == 0 else {
        return .unreadable("fstat errno \(errno)")
      }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
        return .unreadable("target is not a regular file")
      }
      let fileSize = max(Int64(st.st_size), 0)
      if fileSize > Int64(maxBytes) {
        return .oversized(fileSize)
      }
      return Self.readChunksPOSIX(fd: fd, expectedSize: Int(fileSize), maxBytes: maxBytes)
    }

    private static func readChunksPOSIX(
      fd: Int32,
      expectedSize: Int,
      maxBytes: Int
    ) -> CoreBoundedFileReadResult {
      var out: [UInt8] = []
      out.reserveCapacity(min(max(expectedSize, 0), 1_048_576))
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
            return .oversized(Int64(out.count + n))
          }
          out.append(contentsOf: scratch[0..<n])
        } else if n == 0 {
          return .ok(out)
        } else {
          let code = errno
          if code == EINTR { continue }
          return .unreadable("read errno \(code)")
        }
      }
    }
  #elseif os(Windows)
    private static func readWindows(at path: String, maxBytes: Int) -> CoreBoundedFileReadResult {
      let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
      let raw = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe CreateFileW(
          wide,
          DWORD(GENERIC_READ),
          share,
          nil,
          DWORD(OPEN_EXISTING),
          DWORD(FILE_ATTRIBUTE_NORMAL),
          nil
        )
      }
      guard let handle = unsafe raw, unsafe handle != INVALID_HANDLE_VALUE else {
        let code = GetLastError()
        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) {
          return .missing
        }
        return .unreadable("CreateFileW error \(code)")
      }
      defer { _ = unsafe CloseHandle(handle) }

      guard unsafe GetFileType(handle) == DWORD(FILE_TYPE_DISK) else {
        return .unreadable("target is not a regular file")
      }
      var info = BY_HANDLE_FILE_INFORMATION()
      guard unsafe GetFileInformationByHandle(handle, &info) else {
        return .unreadable("GetFileInformationByHandle error \(GetLastError())")
      }
      if (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
        return .unreadable("target is not a regular file")
      }
      var size = LARGE_INTEGER()
      guard unsafe GetFileSizeEx(handle, &size) else {
        return .unreadable("GetFileSizeEx error \(GetLastError())")
      }
      let fileSize = max(size.QuadPart, 0)
      if fileSize > Int64(maxBytes) {
        return .oversized(fileSize)
      }
      return Self.readChunksWindows(
        handle: handle, expectedSize: Int(fileSize), maxBytes: maxBytes
      )
    }

    private static func readChunksWindows(
      handle: HANDLE,
      expectedSize: Int,
      maxBytes: Int
    ) -> CoreBoundedFileReadResult {
      var out: [UInt8] = []
      out.reserveCapacity(min(max(expectedSize, 0), 1_048_576))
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
          return .unreadable("ReadFile error \(GetLastError())")
        }
        let n = Int(bytesRead)
        if n == 0 {
          return .ok(out)
        }
        if n > remaining {
          return .oversized(Int64(out.count + n))
        }
        out.append(contentsOf: scratch[0..<n])
      }
    }
  #endif
}
