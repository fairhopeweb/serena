import NIOCore

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

@safe
enum TestSocketPaths {
  static func uniqueUnixSocketPath() -> String {
    let suffix = UInt32.random(in: 100_000...999_999)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let pid = Int32(getpid())
      return "/tmp/serena-insp-\(pid)-\(suffix).sock"
    #elseif os(Windows)
      let pid = Int32(truncatingIfNeeded: GetCurrentProcessId())
      return "\(PerfTestSocketPath.windowsTempDir())\\serena-insp-\(pid)-\(suffix).sock"
    #else
      return "/tmp/serena-insp-0-\(suffix).sock"
    #endif
  }

  static func exists(_ path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      path.withCString { pointer in
        unsafe access(pointer, F_OK) == 0
      }
    #elseif os(Windows)
      path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide) != INVALID_FILE_ATTRIBUTES
      }
    #else
      return false
    #endif
  }

  static func createStaleUnixSocket(at path: String) throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let address = try SocketAddress(unixDomainSocketPath: path)
      #if os(Linux) && !canImport(Musl)
        let streamType = Int32(SOCK_STREAM.rawValue)
      #else
        let streamType = SOCK_STREAM
      #endif
      let fd = socket(AF_UNIX, streamType, 0)
      guard fd >= 0 else {
        throw StaleSocketError.socketCreationFailed(errno: errno)
      }
      defer { _ = close(fd) }
      let status = unsafe address.withSockAddr { ptr, size in
        unsafe bind(fd, ptr, socklen_t(size))
      }
      guard status == 0 else {
        throw StaleSocketError.bindFailed(errno: errno)
      }
    #endif
  }
}

private enum StaleSocketError: Error {
  case socketCreationFailed(errno: Int32)
  case bindFailed(errno: Int32)
}
