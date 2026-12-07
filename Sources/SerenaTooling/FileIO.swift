#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Typed errors thrown by `POSIXFileIO` on file open, read, write, path, or UTF-8 decode failures.
public enum FileIOError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidPath(path: String)
  case openFailed(path: String, errno: Int32)
  case readFailed(path: String, errno: Int32)
  case writeFailed(path: String, errno: Int32)
  case invalidUTF8(path: String)
  case unsupportedPlatform

  public var description: String {
    switch self {
    case .invalidPath(let path):
      return "Invalid file path '\(path)' (empty or contains embedded NUL byte)"
    case .openFailed(let path, let code):
      return "Failed to open '\(path)' (errno: \(code))"
    case .readFailed(let path, let code):
      return "Failed to read '\(path)' (errno: \(code))"
    case .writeFailed(let path, let code):
      return "Failed to write '\(path)' (errno: \(code))"
    case .invalidUTF8(let path):
      return "File '\(path)' is not valid UTF-8"
    case .unsupportedPlatform:
      return "POSIXFileIO is unavailable on this platform"
    }
  }
}

/// Snapshot of POSIX `stat` file metadata returned by `POSIXFileIO.fileStat(at:)`.
@frozen
public struct POSIXFileStat: BitwiseCopyable, Sendable, Equatable {
  public let modificationTime: Double
  public let size: Int64

  public init(modificationTime: Double, size: Int64) {
    self.modificationTime = modificationTime
    self.size = size
  }
}

/// Cross-platform `@safe` POSIX file I/O (`open`/`read`/`write`/`close`/`stat`/`unlink`) over
/// `Darwin`, `Glibc`, `Musl`, and `Android` with zero `Foundation` dependency.
@safe
public enum POSIXFileIO {
  /// Returns `true` when `path` is non-empty and free of embedded NUL bytes.
  public static func isValidPath(_ path: String) -> Bool {
    !path.isEmpty && !path.utf8.contains(0)
  }

  /// Reads all bytes from the file at `path`.
  public static func readBytes(at path: String) throws(FileIOError) -> [UInt8] {
    guard Self.isValidPath(path) else {
      throw .invalidPath(path: path)
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = try Self.openForRead(path: path)
      defer {
        _ = close(fd)
      }
      return try Self.readAll(fd: fd, path: path)
    #elseif os(Windows)
      return try Self.windowsReadBytes(at: path)
    #else
      throw .unsupportedPlatform
    #endif
  }

  /// Reads and validates a UTF-8 text file at `path`.
  public static func readUTF8(at path: String) throws(FileIOError) -> String {
    let bytes = try Self.readBytes(at: path)
    guard let text = String(validating: bytes, as: UTF8.self) else {
      throw .invalidUTF8(path: path)
    }
    return text
  }

  /// Writes `bytes` to `path`, creating or truncating the file with mode `0o644`.
  public static func writeBytes(_ bytes: [UInt8], to path: String) throws(FileIOError) {
    guard Self.isValidPath(path) else {
      throw .invalidPath(path: path)
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let fd = try Self.openForWrite(path: path)
      defer {
        _ = close(fd)
      }
      try Self.writeAll(bytes, to: fd, path: path)
    #elseif os(Windows)
      try Self.windowsWriteBytes(bytes, to: path)
    #else
      throw .unsupportedPlatform
    #endif
  }

  /// Writes UTF-8 `text` to `path`, creating or truncating the file.
  public static func writeUTF8(_ text: String, to path: String) throws(FileIOError) {
    try Self.writeBytes(Array(text.utf8), to: path)
  }

  /// Copies all bytes from `source` to `destination`.
  public static func copyFile(from source: String, to destination: String) throws(FileIOError) {
    let bytes = try Self.readBytes(at: source)
    try Self.writeBytes(bytes, to: destination)
  }

  /// Returns `true` if a filesystem entry exists at `path`.
  public static func fileExists(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return path.withCString { cPath in
        unsafe access(cPath, F_OK) == 0
      }
    #elseif os(Windows)
      return Self.windowsFileExists(at: path)
    #else
      return false
    #endif
  }

  /// Returns `true` if `path` resolves to an existing executable regular file.
  public static func isExecutableFile(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var info = stat()
      let status = path.withCString { cPath in
        unsafe stat(cPath, &info)
      }
      guard status == 0 && (info.st_mode & S_IFMT) == S_IFREG else {
        return false
      }
      return path.withCString { cPath in
        unsafe access(cPath, X_OK) == 0
      }
    #elseif os(Windows)
      return Self.windowsIsExecutableFile(at: path)
    #else
      return false
    #endif
  }

  /// Returns high-resolution modification time (seconds since Unix epoch) and byte size via `stat`.
  public static func fileStat(at path: String) -> POSIXFileStat? {
    guard Self.isValidPath(path) else {
      return nil
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var info = stat()
      let status = path.withCString { cPath in
        unsafe stat(cPath, &info)
      }
      guard status == 0 else {
        return nil
      }
      let mtime: Double
      #if canImport(Darwin)
        mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) * 1e-9
      #else
        mtime = Double(info.st_mtim.tv_sec) + Double(info.st_mtim.tv_nsec) * 1e-9
      #endif
      return POSIXFileStat(modificationTime: mtime, size: Int64(info.st_size))
    #elseif os(Windows)
      return Self.windowsFileStat(at: path)
    #else
      return nil
    #endif
  }

  /// Returns the file's modification timestamp in seconds since Unix epoch, or `nil` if absent.
  public static func modificationTime(at path: String) -> Double? {
    Self.fileStat(at: path)?.modificationTime
  }

  /// Unlinks the file at `path` if it exists; returns `true` when an entry was removed.
  @discardableResult
  public static func removeIfExists(at path: String) -> Bool {
    guard Self.isValidPath(path) else {
      return false
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return path.withCString { cPath in
        unsafe unlink(cPath) == 0
      }
    #elseif os(Windows)
      return Self.windowsRemoveIfExists(at: path)
    #else
      return false
    #endif
  }

  /// Reads a process environment variable by `name`, returning `nil` if unset or invalid.
  public static func environmentVariable(_ name: String) -> String? {
    guard Self.isValidPath(name) else {
      return nil
    }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #elseif os(Windows)
      return Self.windowsEnvironmentVariable(name)
    #else
      return nil
    #endif
  }

  /// Returns the platform temporary directory path without a trailing separator (except drive roots).
  public static var temporaryDirectory: String {
    #if os(Windows)
      return Self.windowsTemporaryDirectory()
    #else
      return "/tmp"
    #endif
  }

  /// Returns the current process ID (or `0` on unsupported targets).
  internal static func currentProcessID() -> Int32 {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return Int32(getpid())
    #elseif os(Windows)
      return Self.windowsCurrentProcessID()
    #else
      return 0
    #endif
  }
}

extension POSIXFileIO {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func currentErrno() -> Int32 {
      errno
    }

    private static func openForRead(path: String) throws(FileIOError) -> Int32 {
      let flags = O_RDONLY | O_CLOEXEC
      while true {
        let fd = path.withCString { cPath in
          unsafe open(cPath, flags)
        }
        if fd >= 0 {
          return fd
        }
        let err = Self.currentErrno()
        if err == EINTR {
          continue
        }
        throw .openFailed(path: path, errno: err)
      }
    }

    private static func openForWrite(path: String) throws(FileIOError) -> Int32 {
      let flags = O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
      while true {
        let fd = path.withCString { cPath in
          unsafe open(cPath, flags, mode_t(0o644))
        }
        if fd >= 0 {
          return fd
        }
        let err = Self.currentErrno()
        if err == EINTR {
          continue
        }
        throw .openFailed(path: path, errno: err)
      }
    }

    private static func readAll(fd: Int32, path: String) throws(FileIOError) -> [UInt8] {
      var result: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: 16_384)
      while true {
        let count: Int = scratch.withUnsafeMutableBytes { rawBuffer in
          guard let base = rawBuffer.baseAddress else { return 0 }
          return unsafe read(fd, base, rawBuffer.count)
        }
        if count > 0 {
          result.append(contentsOf: scratch[0..<count])
        } else if count == 0 {
          return result
        } else {
          let err = Self.currentErrno()
          if err == EINTR {
            continue
          }
          throw .readFailed(path: path, errno: err)
        }
      }
    }

    private static func writeAll(
      _ bytes: [UInt8],
      to fd: Int32,
      path: String
    ) throws(FileIOError) {
      guard !bytes.isEmpty else { return }
      var written = 0
      while written < bytes.count {
        let step: Int = bytes.withUnsafeBytes { rawBuffer in
          guard let base = rawBuffer.baseAddress else { return 0 }
          let ptr = unsafe base.advanced(by: written)
          return unsafe write(fd, ptr, bytes.count - written)
        }
        if step > 0 {
          written += step
        } else if step == 0 {
          throw .writeFailed(path: path, errno: EIO)
        } else {
          let err = Self.currentErrno()
          if err == EINTR {
            continue
          }
          throw .writeFailed(path: path, errno: err)
        }
      }
    }
  #endif
}
