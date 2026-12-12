#if canImport(Darwin)
  private import Darwin
  private import Synchronization

  /// Darwin's SIGPIPE can reach another thread, so protect the open file description.
  /// stdout and stderr may alias (2>&1). Restore changed flags only after all overlapping
  /// writers finish, without holding a lock during a potentially blocking write.
  internal enum DevPipeProtection {
    private struct State: Sendable {
      var writers = 0
      var restore: [Int32] = []
    }

    private static let state = Mutex(State())

    internal static func begin(_ fd: Int32) -> Bool {
      state.withLock { state in
        let flag = fcntl(fd, F_GETNOSIGPIPE)
        guard flag >= 0 else { return false }
        if flag == 0 {
          // Keep a reference for restoration even if the caller releases its descriptor.
          let retained = fcntl(fd, F_DUPFD_CLOEXEC, 3)
          guard retained >= 0 else { return false }
          guard fcntl(retained, F_SETNOSIGPIPE, 1) == 0 else {
            _ = close(retained)
            return false
          }
          state.restore.append(retained)
        }
        state.writers += 1
        return true
      }
    }

    internal static func end() {
      state.withLock { state in
        state.writers -= 1
        guard state.writers == 0 else { return }
        for fd in state.restore {
          _ = fcntl(fd, F_SETNOSIGPIPE, 0)
          _ = close(fd)
        }
        state.restore.removeAll(keepingCapacity: true)
      }
    }
  }
#endif
