#if !os(WASI) && canImport(SystemPackage)
  private import SystemPackage
#endif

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

/// Isolated `@safe` single-FD/handle non-blocking regular-file reader backed by `SystemPackage` on
/// POSIX and Win32 handles on Windows, preventing TOCTOU swaps, FIFO hangs, and unbounded OOM
/// reads while following symlinks to regular files.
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
    #if os(Windows)
      return Self.readWindows(at: path, maxBytes: maxBytes)
    #elseif !os(WASI) && canImport(SystemPackage)
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        return Self.readPOSIX(at: path, maxBytes: maxBytes)
      #else
        return .unreadable("unsupported platform")
      #endif
    #else
      return .unreadable("unsupported platform")
    #endif
  }

  #if os(Windows)
    private static func readWindows(
      at path: String,
      maxBytes: Int
    ) -> CoreBoundedFileReadResult {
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
      return unsafe Self.readChunksWindows(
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
        let toRead = DWORD(remaining >= Self.chunkBytes ? Self.chunkBytes : (remaining + 1))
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
  #elseif !os(WASI) && canImport(SystemPackage)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      private static func readPOSIX(
        at path: String,
        maxBytes: Int
      ) -> CoreBoundedFileReadResult {
        let fd: FileDescriptor
        do {
          fd = try FileDescriptor.open(
            FilePath(path),
            .readOnly,
            options: [.nonBlocking, .closeOnExec]
          )
        } catch let err as Errno {
          if err == .noSuchFileOrDirectory || err == .notDirectory {
            return .missing
          }
          if err == .isDirectory || err == .noSuchAddressOrDevice
            || err == .tooManySymbolicLinkLevels
          {
            return .unreadable("target is not a regular file")
          }
          return .unreadable("open errno \(err.rawValue)")
        } catch {
          return .unreadable("open error \(error)")
        }

        defer { try? fd.close() }

        var st = stat()
        guard unsafe fstat(fd.rawValue, &st) == 0 else {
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
        fd: FileDescriptor,
        expectedSize: Int,
        maxBytes: Int
      ) -> CoreBoundedFileReadResult {
        var out: [UInt8] = []
        out.reserveCapacity(min(max(expectedSize, 0), 1_048_576))
        var scratch = [UInt8](repeating: 0, count: Self.chunkBytes)
        while true {
          let remaining = maxBytes - out.count
          let toRead = remaining >= Self.chunkBytes ? Self.chunkBytes : (remaining + 1)
          let n: Int
          do {
            n = try scratch.withUnsafeMutableBytes { raw in
              let slice = unsafe UnsafeMutableRawBufferPointer(
                start: raw.baseAddress,
                count: toRead
              )
              return try unsafe fd.read(into: slice)
            }
          } catch let err as Errno {
            return .unreadable("read errno \(err.rawValue)")
          } catch {
            return .unreadable("read error \(error)")
          }
          if n > 0 {
            if n > remaining {
              return .oversized(Int64(out.count + n))
            }
            out.append(contentsOf: scratch[0..<n])
          } else {
            return .ok(out)
          }
        }
      }
    #endif
  #endif
}
