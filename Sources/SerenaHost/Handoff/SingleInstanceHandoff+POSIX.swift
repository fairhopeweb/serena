#if canImport(Darwin) || os(Linux)
  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  #if os(Linux)
    private struct LinuxPeerCred {
      var pid: pid_t = 0
      var uid: uid_t = 0
      var gid: gid_t = 0
    }
  #endif

  extension SingleInstanceHandoff {
    #if canImport(Glibc)
      internal static let streamSocketType: Int32 = Int32(SOCK_STREAM.rawValue)
      internal static let sendFlags: Int32 = Int32(MSG_NOSIGNAL)
    #elseif canImport(Musl)
      internal static let streamSocketType: Int32 = Int32(SOCK_STREAM)
      internal static let sendFlags: Int32 = Int32(MSG_NOSIGNAL)
    #else
      internal static let streamSocketType: Int32 = Int32(SOCK_STREAM)
      internal static let sendFlags: Int32 = 0
    #endif

    internal static func openNonBlockingUnixSocket() -> Int32 {
      let fd = socket(AF_UNIX, streamSocketType, 0)
      guard fd >= 0 else { return -1 }
      configureSocketFlags(fd)
      return fd
    }

    internal static func configureSocketFlags(_ fd: Int32) {
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      #if canImport(Darwin)
        var one: Int32 = 1
        _ = withUnsafePointer(to: &one) { ptr in
          unsafe setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, ptr, socklen_t(MemoryLayout<Int32>.size))
        }
      #endif
    }

    internal static func ensureOwnedSocketDirectoryIfNeeded(forSocketPath path: String) -> Bool {
      let parent = parentDirectory(of: path)
      guard parent == uidScopedTmpDirectory() else { return true }
      let mkRC = parent.withCString { cDir in unsafe mkdir(cDir, 0o700) }
      if mkRC != 0 && errno != EEXIST {
        return false
      }
      var st = stat()
      let stRC = parent.withCString { cDir in unsafe lstat(cDir, &st) }
      guard stRC == 0 else { return false }
      let isRealDir = (st.st_mode & S_IFMT) == S_IFDIR
      let ownedByUser = st.st_uid == getuid()
      let privatePerms = (st.st_mode & 0o077) == 0
      return isRealDir && ownedByUser && privatePerms
    }

    internal static func verifySameUserPeer(_ fd: Int32) -> Bool {
      #if canImport(Darwin)
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        let rc = unsafe getpeereid(fd, &peerUID, &peerGID)
        return rc == 0 && peerUID == geteuid()
      #elseif os(Linux)
        var cred = LinuxPeerCred()
        var len = socklen_t(MemoryLayout<LinuxPeerCred>.size)
        let rc = withUnsafeMutablePointer(to: &cred) { ptr in
          unsafe getsockopt(fd, SOL_SOCKET, Int32(SO_PEERCRED), ptr, &len)
        }
        return rc == 0 && len == socklen_t(MemoryLayout<LinuxPeerCred>.size)
          && cred.uid == geteuid()
      #endif
    }

    internal static func bindSocketAtPath(_ listenFD: Int32, path: String) -> Bool {
      guard var addr = makeUnixAddress(path: path) else { return false }
      if bindUnixSocket(listenFD, addr: &addr) == 0 {
        return true
      }
      guard errno == EADDRINUSE, isStaleOwnedUnixSocket(path: path, addr: &addr) else {
        return false
      }
      _ = path.withCString { unsafe unlink($0) }
      return bindUnixSocket(listenFD, addr: &addr) == 0
    }

    private static func makeUnixAddress(path: String) -> sockaddr_un? {
      let utf8 = Array(path.utf8)
      guard !utf8.isEmpty, utf8.count <= maxSocketPathBytes, !utf8.contains(0) else { return nil }
      var addr = sockaddr_un()
      let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path)
      guard utf8.count < maxSunPath else { return nil }
      addr.sun_family = sa_family_t(AF_UNIX)
      #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      #endif
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for idx in utf8.indices {
          unsafe raw[idx] = utf8[idx]
        }
        unsafe raw[utf8.count] = 0
      }
      return addr
    }

    private static func bindUnixSocket(_ fd: Int32, addr: inout sockaddr_un) -> Int32 {
      let size = socklen_t(MemoryLayout<sockaddr_un>.size)
      return withUnsafePointer(to: &addr) { ptr in
        unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe bind(fd, sa, size)
        }
      }
    }

    private static func connectUnixSocket(_ fd: Int32, addr: inout sockaddr_un) -> Int32 {
      let size = socklen_t(MemoryLayout<sockaddr_un>.size)
      return withUnsafePointer(to: &addr) { ptr in
        unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe connect(fd, sa, size)
        }
      }
    }

    private static func isStaleOwnedUnixSocket(path: String, addr: inout sockaddr_un) -> Bool {
      var st = stat()
      let statRC = path.withCString { cPath in unsafe lstat(cPath, &st) }
      guard statRC == 0,
        (st.st_mode & S_IFMT) == S_IFSOCK,
        st.st_uid == getuid()
      else {
        return false
      }
      let probe = openNonBlockingUnixSocket()
      guard probe >= 0 else { return false }
      defer { _ = close(probe) }
      let rc = connectUnixSocket(probe, addr: &addr)
      return rc != 0 && errno == ECONNREFUSED
    }

    internal static func waitPoll(
      fd: Int32,
      events: Int16,
      deadline: ContinuousClock.Instant,
      wakeFD: Int32 = -1,
      isStopped: () -> Bool = { false }
    ) -> Bool {
      let wakeAbortMask = Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)
      while true {
        if isStopped() { return false }
        let rem = remainingMilliseconds(until: deadline)
        if rem <= 0 { return false }
        if wakeFD >= 0 {
          var pfds: [pollfd] = [
            pollfd(fd: fd, events: events, revents: 0),
            pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
          ]
          let rc = pfds.withUnsafeMutableBufferPointer { buf in
            unsafe poll(buf.baseAddress, nfds_t(buf.count), rem)
          }
          if rc > 0 {
            if (pfds[1].revents & wakeAbortMask) != 0 || isStopped() { return false }
            if (pfds[0].revents & Int16(POLLERR | POLLNVAL)) != 0 { return false }
            return (pfds[0].revents & (events | Int16(POLLHUP))) != 0
          }
          if rc < 0 && errno == EINTR { continue }
          return false
        }
        var pfd = pollfd(fd: fd, events: events, revents: 0)
        let rc = withUnsafeMutablePointer(to: &pfd) { ptr in
          unsafe poll(ptr, 1, rem)
        }
        if rc > 0 {
          if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 { return false }
          return (pfd.revents & (events | Int16(POLLHUP))) != 0
        }
        if rc < 0 && errno == EINTR { continue }
        return false
      }
    }

    internal static func writeAllPOSIX(
      fd: Int32,
      bytes: [UInt8],
      deadline: ContinuousClock.Instant,
      wakeFD: Int32 = -1,
      isStopped: () -> Bool = { false }
    ) -> Bool {
      var offset = 0
      while offset < bytes.count {
        if isStopped() || remainingMilliseconds(until: deadline) <= 0 { return false }
        let sent = bytes.withUnsafeBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe send(fd, base.advanced(by: offset), bytes.count - offset, sendFlags)
        }
        if sent > 0 {
          offset += sent
          continue
        }
        if sent < 0 && errno == EINTR { continue }
        if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
          guard
            waitPoll(
              fd: fd, events: Int16(POLLOUT), deadline: deadline,
              wakeFD: wakeFD, isStopped: isStopped
            )
          else { return false }
          continue
        }
        return false
      }
      return true
    }

    internal static func readBoundedPOSIX(
      fd: Int32,
      maxBytes: Int,
      deadline: ContinuousClock.Instant,
      wakeFD: Int32 = -1,
      isStopped: () -> Bool = { false }
    ) -> (bytes: [UInt8], completedEOF: Bool) {
      var out: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: 1024)
      while out.count < maxBytes {
        if isStopped() || remainingMilliseconds(until: deadline) <= 0 {
          return (out, false)
        }
        let toRead = min(scratch.count, maxBytes - out.count)
        let n = scratch.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe recv(fd, base, toRead, 0)
        }
        if n > 0 {
          out.append(contentsOf: scratch[0..<n])
          continue
        }
        if n == 0 { return (out, true) }
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK {
          guard
            waitPoll(
              fd: fd, events: Int16(POLLIN), deadline: deadline,
              wakeFD: wakeFD, isStopped: isStopped
            )
          else { return (out, false) }
          continue
        }
        return (out, false)
      }
      return (out, true)
    }

    internal static func tryForwardPOSIX(
      payload: [UInt8],
      path: String,
      timeoutMs: Int32
    ) -> Bool {
      guard var addr = makeUnixAddress(path: path) else { return false }
      let deadline = ContinuousClock.now + .milliseconds(Int(timeoutMs))
      let fd = openNonBlockingUnixSocket()
      guard fd >= 0 else { return false }
      defer { _ = close(fd) }
      let rc = connectUnixSocket(fd, addr: &addr)
      if rc != 0 {
        guard errno == EINPROGRESS || errno == EAGAIN || errno == EINTR else { return false }
        guard waitPoll(fd: fd, events: Int16(POLLOUT), deadline: deadline) else { return false }
        var soError: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        let optRC = withUnsafeMutablePointer(to: &soError) { ptr in
          unsafe getsockopt(fd, SOL_SOCKET, SO_ERROR, ptr, &errLen)
        }
        guard optRC == 0 && soError == 0 else { return false }
      }
      guard verifySameUserPeer(fd) else { return false }
      guard writeAllPOSIX(fd: fd, bytes: payload, deadline: deadline) else { return false }
      _ = shutdown(fd, Int32(SHUT_WR))
      let (ack, _) = readBoundedPOSIX(fd: fd, maxBytes: 16, deadline: deadline)
      return ack == [0x4F, 0x4B, 0x0A]
    }
  }
#endif
