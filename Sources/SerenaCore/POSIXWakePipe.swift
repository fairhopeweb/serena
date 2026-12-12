#if canImport(Darwin) || os(Linux)
  private import SystemPackage
  #if canImport(Darwin)
    private import Darwin
  #endif

  /// Owners synchronize signaling with descriptor teardown and close both ends after use.
  @safe
  package enum POSIXWakePipe {
    package static func make() -> (readFD: Int32, writeFD: Int32)? {
      guard let pipe = try? FileDescriptor.pipe(options: [.nonBlocking, .closeOnExec]) else {
        return nil
      }
      #if canImport(Darwin)
        _ = fcntl(pipe.writeEnd.rawValue, F_SETNOSIGPIPE, 1)
      #endif
      return (pipe.readEnd.rawValue, pipe.writeEnd.rawValue)
    }

    /// Swift System retries interrupted writes. A full pipe already contains a wakeup.
    package static func signal(_ writeFD: Int32) {
      guard writeFD >= 0 else { return }
      withUnsafeBytes(of: UInt8(1)) { bytes in
        _ = unsafe try? FileDescriptor(rawValue: writeFD).write(bytes)
      }
    }
  }
#endif
