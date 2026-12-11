internal import SerenaRender

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
  #if canImport(FoundationEssentials)
    private import FoundationEssentials
  #else
    private import Foundation
  #endif

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif
#endif

@safe
internal enum POSIXFFmpegRunner {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    private static let sigpipeIgnored: Void = {
      _ = signal(SIGPIPE, SIG_IGN)
    }()

    static func run(
      executablePath: String,
      arguments: [String],
      frames: [RGBA8Framebuffer],
      maxStderrBytes: Int
    ) throws(VideoRecorderError) -> VideoRecorder.ProcessOutcome {
      _ = Self.sigpipeIgnored
      if Task.isCancelled {
        throw .encodingFailed(status: "cancelled", stderr: "Task was cancelled before launch")
      }
      let (stdinPipe, stderrPipe, devNullFD) = try Self.openProcessDescriptors()
      let pid: pid_t
      do {
        pid = try Self.spawnChild(
          executablePath: executablePath,
          arguments: arguments,
          stdinRead: stdinPipe.read,
          stdinWrite: stdinPipe.write,
          stderrRead: stderrPipe.read,
          stderrWrite: stderrPipe.write,
          devNullFD: devNullFD
        )
      } catch {
        _ = close(stdinPipe.read)
        _ = close(stdinPipe.write)
        _ = close(stderrPipe.read)
        _ = close(stderrPipe.write)
        _ = close(devNullFD)
        throw error
      }
      _ = close(stdinPipe.read)
      _ = close(stderrPipe.write)
      _ = close(devNullFD)

      let pumped = Self.pumpPipes(
        stdinWriteFD: stdinPipe.write,
        stderrReadFD: stderrPipe.read,
        frames: frames,
        maxStderrBytes: maxStderrBytes
      )
      if pumped.terminateChild {
        _ = kill(pid, SIGKILL)
      }
      let (exitCode, termSig) = Self.reapChild(pid: pid)
      let stderrText = String(decoding: pumped.stderr, as: UTF8.self)
      if pumped.wasCancelled {
        throw .encodingFailed(
          status: "cancelled",
          stderr: stderrText.isEmpty ? "Task was cancelled" : stderrText
        )
      }
      return VideoRecorder.ProcessOutcome(
        exitCode: exitCode,
        terminatingSignal: termSig,
        stderr: stderrText,
        writeError: pumped.writeError
      )
    }

    private static func openProcessDescriptors() throws(VideoRecorderError) -> (
      stdin: (read: Int32, write: Int32),
      stderr: (read: Int32, write: Int32),
      devNullFD: Int32
    ) {
      let inPipe = try Self.makePipeAboveStdio()
      let errPipe: (read: Int32, write: Int32)
      do {
        errPipe = try Self.makePipeAboveStdio()
      } catch {
        _ = close(inPipe.read)
        _ = close(inPipe.write)
        throw error
      }
      let rawNull = "/dev/null".withCString { cPath in unsafe open(cPath, O_WRONLY | O_CLOEXEC) }
      guard rawNull >= 0 else {
        let code = errno
        _ = close(inPipe.read)
        _ = close(inPipe.write)
        _ = close(errPipe.read)
        _ = close(errPipe.write)
        throw .launchFailed("open(/dev/null) failed with errno \(code)")
      }
      let devNull: Int32
      do {
        devNull = try Self.ensureAboveStdio(rawNull)
      } catch {
        _ = close(inPipe.read)
        _ = close(inPipe.write)
        _ = close(errPipe.read)
        _ = close(errPipe.write)
        throw error
      }
      Self.setNonBlocking(inPipe.write)
      Self.setNonBlocking(errPipe.read)
      return (inPipe, errPipe, devNull)
    }

    private static func makePipeAboveStdio() throws(VideoRecorderError) -> (
      read: Int32, write: Int32
    ) {
      var fds: [Int32] = [-1, -1]
      let rc = fds.withUnsafeMutableBufferPointer { buf in unsafe pipe(buf.baseAddress) }
      guard rc == 0 else {
        throw .launchFailed("pipe() failed with errno \(errno)")
      }
      _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
      _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
      let safeRead: Int32
      do {
        safeRead = try Self.ensureAboveStdio(fds[0])
      } catch {
        _ = close(fds[1])
        throw error
      }
      let safeWrite: Int32
      do {
        safeWrite = try Self.ensureAboveStdio(fds[1])
      } catch {
        _ = close(safeRead)
        throw error
      }
      return (safeRead, safeWrite)
    }

    private static func ensureAboveStdio(_ fd: Int32) throws(VideoRecorderError) -> Int32 {
      guard fd <= STDERR_FILENO else { return fd }
      let relocated = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
      let code = errno
      _ = close(fd)
      guard relocated > STDERR_FILENO else {
        throw .launchFailed("fcntl(F_DUPFD_CLOEXEC) failed with errno \(code)")
      }
      return relocated
    }

    private static func setNonBlocking(_ fd: Int32) {
      let flags = fcntl(fd, F_GETFL, 0)
      if flags >= 0 {
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
      }
    }

    private static func allocateCStringArray(
      _ strings: [String]
    ) throws(VideoRecorderError) -> [UnsafeMutablePointer<CChar>?] {
      var result: [UnsafeMutablePointer<CChar>?] = unsafe []
      unsafe result.reserveCapacity(strings.count + 1)
      for value in strings {
        guard let copy = unsafe strdup(value) else {
          for index in unsafe result.indices {
            unsafe free(result[index])
          }
          throw .launchFailed("strdup failed allocating process argument/environment string")
        }
        unsafe result.append(copy)
      }
      unsafe result.append(nil)
      return unsafe result
    }

    private static func spawnChild(
      executablePath: String,
      arguments: [String],
      stdinRead: Int32,
      stdinWrite: Int32,
      stderrRead: Int32,
      stderrWrite: Int32,
      devNullFD: Int32
    ) throws(VideoRecorderError) -> pid_t {
      #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
      #else
        var actions = unsafe posix_spawn_file_actions_t()
      #endif
      guard unsafe posix_spawn_file_actions_init(&actions) == 0 else {
        throw .launchFailed("posix_spawn_file_actions_init failed")
      }
      defer { _ = unsafe posix_spawn_file_actions_destroy(&actions) }

      let dupSteps: [(Int32, Int32)] = [
        (stdinRead, STDIN_FILENO),
        (devNullFD, STDOUT_FILENO),
        (stderrWrite, STDERR_FILENO),
      ]
      for (source, target) in dupSteps {
        let rc = unsafe posix_spawn_file_actions_adddup2(&actions, source, target)
        guard rc == 0 else {
          throw .launchFailed("posix_spawn_file_actions_adddup2 failed with errno \(rc)")
        }
      }
      for fd in [stdinRead, stdinWrite, stderrRead, stderrWrite, devNullFD] where fd > STDERR_FILENO
      {
        let rc = unsafe posix_spawn_file_actions_addclose(&actions, fd)
        guard rc == 0 else {
          throw .launchFailed("posix_spawn_file_actions_addclose failed with errno \(rc)")
        }
      }

      var argvPtrs = try unsafe Self.allocateCStringArray([executablePath] + arguments)
      defer {
        for index in unsafe argvPtrs.indices {
          unsafe free(argvPtrs[index])
        }
      }
      let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
      var envPtrs = try unsafe Self.allocateCStringArray(envStrings)
      defer {
        for index in unsafe envPtrs.indices {
          unsafe free(envPtrs[index])
        }
      }

      var pid: pid_t = 0
      let rc: Int32 = executablePath.withCString { cPath in
        argvPtrs.withUnsafeMutableBufferPointer { argvBuf in
          envPtrs.withUnsafeMutableBufferPointer { envBuf in
            guard let argvBase = argvBuf.baseAddress, let envBase = envBuf.baseAddress else {
              return EINVAL
            }
            return unsafe posix_spawn(&pid, cPath, &actions, nil, argvBase, envBase)
          }
        }
      }
      guard rc == 0 else {
        throw .launchFailed("posix_spawn failed with errno \(rc)")
      }
      return pid
    }

    private struct PumpResult {
      var stderr: [UInt8]
      var writeError: String?
      var terminateChild: Bool
      var wasCancelled: Bool
    }

    private static func pumpPipes(
      stdinWriteFD: Int32,
      stderrReadFD: Int32,
      frames: [RGBA8Framebuffer],
      maxStderrBytes: Int
    ) -> PumpResult {
      var inFD = stdinWriteFD
      var errFD = stderrReadFD
      var frameIdx = 0
      var byteOffset = 0
      var stderrBytes: [UInt8] = []
      var writeError: String?
      var terminateChild = false
      var wasCancelled = false
      var scratch = [UInt8](repeating: 0, count: 4_096)
      let errEvents = Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)
      let inEvents = Int16(POLLOUT | POLLHUP | POLLERR | POLLNVAL)

      while inFD >= 0 || errFD >= 0 {
        if Task.isCancelled {
          wasCancelled = true
          terminateChild = true
          break
        }
        var pfds: [pollfd] = []
        if errFD >= 0 { pfds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }
        if inFD >= 0 { pfds.append(pollfd(fd: inFD, events: Int16(POLLOUT), revents: 0)) }
        let ready = pfds.withUnsafeMutableBufferPointer { buf in
          unsafe poll(buf.baseAddress, nfds_t(buf.count), 100)
        }
        if ready == 0 { continue }
        if ready < 0 {
          let code = errno
          if code == EINTR { continue }
          writeError = "poll() failed while streaming video frames (errno \(code))"
          terminateChild = true
          break
        }
        for pfd in pfds {
          if pfd.fd == errFD && (pfd.revents & errEvents) != 0 {
            if (pfd.revents & Int16(POLLNVAL)) != 0
              || !Self.drainStderr(
                fd: errFD, scratch: &scratch, into: &stderrBytes, limit: maxStderrBytes
              )
            {
              _ = close(errFD)
              errFD = -1
            }
          } else if pfd.fd == inFD && (pfd.revents & inEvents) != 0 {
            if (pfd.revents & Int16(POLLNVAL)) != 0 {
              writeError = "stdin pipe descriptor invalid (POLLNVAL)"
              _ = close(inFD)
              inFD = -1
              continue
            }
            let status = Self.writeNextChunk(
              fd: inFD, frames: frames, frameIdx: &frameIdx, byteOffset: &byteOffset
            )
            if let errorMsg = status.error {
              writeError = errorMsg
              _ = close(inFD)
              inFD = -1
            } else if status.done {
              _ = close(inFD)
              inFD = -1
            }
          }
        }
      }
      if inFD >= 0 { _ = close(inFD) }
      if errFD >= 0 { _ = close(errFD) }
      return PumpResult(
        stderr: stderrBytes,
        writeError: writeError,
        terminateChild: terminateChild,
        wasCancelled: wasCancelled
      )
    }

    private static func drainStderr(
      fd: Int32,
      scratch: inout [UInt8],
      into output: inout [UInt8],
      limit: Int
    ) -> Bool {
      while true {
        let n = scratch.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(fd, base, raw.count)
        }
        if n > 0 {
          if output.count < limit {
            let take = min(n, limit - output.count)
            output.append(contentsOf: scratch[0..<take])
          }
          continue
        }
        if n == 0 { return false }
        let code = errno
        if code == EINTR { continue }
        return code == EAGAIN || code == EWOULDBLOCK
      }
    }

    private static func writeNextChunk(
      fd: Int32,
      frames: [RGBA8Framebuffer],
      frameIdx: inout Int,
      byteOffset: inout Int
    ) -> (done: Bool, error: String?) {
      while frameIdx < frames.count {
        let bytes = frames[frameIdx].bytes
        if byteOffset >= bytes.count {
          frameIdx += 1
          byteOffset = 0
          continue
        }
        let remaining = bytes.count - byteOffset
        let written = bytes.withUnsafeBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe write(fd, base.advanced(by: byteOffset), remaining)
        }
        if written > 0 {
          byteOffset += written
          if byteOffset >= bytes.count {
            frameIdx += 1
            byteOffset = 0
          }
          continue
        }
        if written == 0 {
          return (false, "stdin write returned 0 bytes on frame \(frameIdx)")
        }
        let code = errno
        if code == EINTR { continue }
        if code == EAGAIN || code == EWOULDBLOCK { return (false, nil) }
        return (false, "stdin write failed on frame \(frameIdx) (errno \(code))")
      }
      return (true, nil)
    }

    private static func reapChild(pid: pid_t) -> (exitCode: Int32?, terminatingSignal: Int32?) {
      var rawStatus: Int32 = 0
      while true {
        let rc = unsafe waitpid(pid, &rawStatus, 0)
        if rc >= 0 { break }
        if errno == EINTR { continue }
        return (nil, nil)
      }
      let sig = rawStatus & 0x7F
      if sig == 0 {
        return ((rawStatus >> 8) & 0xFF, nil)
      }
      return (nil, sig)
    }
  #else
    static func run(
      executablePath: String,
      arguments: [String],
      frames: [RGBA8Framebuffer],
      maxStderrBytes: Int
    ) throws(VideoRecorderError) -> VideoRecorder.ProcessOutcome {
      throw .launchFailed("VideoRecorder process execution is not supported on this platform")
    }
  #endif
}
