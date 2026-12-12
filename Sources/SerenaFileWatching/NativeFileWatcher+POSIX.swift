#if canImport(Darwin) || os(Linux)
  private import SerenaCore
  private import Synchronization

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  extension WatcherCore {
    func makePOSIXWakePipe() -> Bool {
      guard let pipe = POSIXWakePipe.make() else { return false }
      wakeReadFD = pipe.readFD
      control.withLock { $0.wakeWriteFD = pipe.writeFD }
      return true
    }

    func drainWakePipe() {
      guard wakeReadFD >= 0 else { return }
      var scratch = [UInt8](repeating: 0, count: 64)
      while true {
        let n = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(wakeReadFD, base, raw.count)
        }
        if n > 0 { continue }
        if n < 0 && errno == EINTR { continue }
        break
      }
    }

    func closeWakePipe() {
      control.withLock { state in
        if state.wakeWriteFD >= 0 {
          _ = close(state.wakeWriteFD)
          state.wakeWriteFD = -1
        }
      }
      if wakeReadFD >= 0 {
        _ = close(wakeReadFD)
        wakeReadFD = -1
      }
    }

    func closeBackendResources() {
      #if canImport(Darwin)
        closeDarwinWatches()
        if kqFD >= 0 {
          _ = close(kqFD)
          kqFD = -1
        }
      #elseif os(Linux)
        closeLinuxWatches()
        if inotifyFD >= 0 {
          _ = close(inotifyFD)
          inotifyFD = -1
        }
      #endif
    }
  }
#endif
