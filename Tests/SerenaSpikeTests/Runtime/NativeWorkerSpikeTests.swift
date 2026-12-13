import SerenaCore
import Synchronization
import Testing

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

@Suite("Native worker ownership")
struct NativeWorkerSpikeTests {
  @Test("Join waits for an independent, stable thread and consumes the native handle once")
  func join() throws {
    let caller = NativeWorker.currentThreadID
    let ids = Mutex<[UInt64]>([])
    let worker = try #require(
      NativeWorker(name: "serena.join") {
        ids.withLock { $0.append(NativeWorker.currentThreadID) }
        ids.withLock { $0.append(NativeWorker.currentThreadID) }
      })
    worker.join()
    worker.join()
    worker.detach()
    let observed = ids.withLock { $0 }
    try #require(observed.count == 2)
    #expect(observed[0] != 0 && observed[0] != caller)
    #expect(observed[0] == observed[1])
  }

  @Test("A timed condition wait rechecks readiness after an intermediate signal")
  func timedWait() throws {
    let gate = OSConditionLock()
    let phase = Atomic<Int>(0)
    // Start under the lock so the worker can only signal once the caller is waiting.
    let worker = try gate.withLock {
      let worker = try #require(
        NativeWorker(name: "serena.wait") {
          gate.withLock {
            phase.store(1, ordering: .relaxed)
            gate.signal()
            let acknowledged = gate.wait(timeoutMilliseconds: 5_000) {
              phase.load(ordering: .relaxed) == 1
            }
            guard acknowledged else { return }
            phase.store(3, ordering: .relaxed)
            gate.signal()
          }
        })
      let ready = gate.wait(timeoutMilliseconds: 5_000) {
        if phase.load(ordering: .relaxed) == 1 {
          phase.store(2, ordering: .relaxed)
          gate.signal()
        }
        return phase.load(ordering: .relaxed) != 3
      }
      #expect(ready)
      #expect(phase.load(ordering: .relaxed) == 3)
      return worker
    }
    worker.join()
  }

  @Test("Dropping a claimed or unclaimed handle leaves the body running", arguments: [true, false])
  func detach(explicitly: Bool) throws {
    let gate = OSConditionLock()
    let finished = Atomic<Bool>(false)
    try gate.withLock {
      var worker = NativeWorker(name: "serena.detach") {
        gate.withLock {
          finished.store(true, ordering: .releasing)
          gate.signal()
        }
      }
      try #require(worker != nil)
      weak let handle = worker
      if explicitly {
        worker?.detach()
        worker?.detach()
      }
      worker = nil
      #expect(handle == nil)
      let ranBeforeUnlock = finished.load(ordering: .acquiring)
      #expect(!ranBeforeUnlock)
    }
    let completed = gate.withLock {
      gate.wait(timeoutMilliseconds: 5_000) { !finished.load(ordering: .acquiring) }
    }
    #expect(completed)
  }

  #if canImport(Darwin) || os(Linux)
    @Test("Wake pipes are nonblocking, close-on-exec, and deliver a byte")
    func wakePipe() throws {
      let pipe = try #require(POSIXWakePipe.make())
      defer {
        _ = close(pipe.readFD)
        _ = close(pipe.writeFD)
      }
      for fd in [pipe.readFD, pipe.writeFD] {
        let status = fcntl(fd, F_GETFL, 0)
        let flags = fcntl(fd, F_GETFD, 0)
        try #require(status >= 0 && status & O_NONBLOCK != 0)
        #expect(flags >= 0 && flags & FD_CLOEXEC != 0)
      }
      POSIXWakePipe.signal(pipe.writeFD)
      var byte: UInt8 = 0
      let count = unsafe read(pipe.readFD, &byte, 1)
      #expect(count == 1 && byte == 1)
    }
  #endif
}
