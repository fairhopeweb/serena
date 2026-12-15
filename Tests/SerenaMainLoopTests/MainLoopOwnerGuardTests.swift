import SerenaCore
import SerenaHostSPI
import SerenaMainLoop
import Synchronization
import Testing

private final class StubMainLoopOwner: MainLoopOwnerProtocol {
  let coordinator = MainLoopWakeCoordinator { block in block() }
  let initialThreadID: UInt64 = 1
  var hasPendingRetirements: Bool { false }
  var wakeSink: any MainLoopWakeSink { coordinator }
  private(set) var rearmCount = 0

  func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason) {
    coordinator.captureEpochAndConsumeReasons()
  }

  func shouldSkipSleep(since epoch: UInt64) -> Bool {
    coordinator.shouldSkipSleep(since: epoch)
  }

  func serviceReadyMainJobs() -> MainLoopWaitResult { .mainQueueServiced }
  func waitOnce(timeoutMilliseconds: Int32) -> MainLoopWaitResult { .timedOut }
  func rearmDisplaySources() { rearmCount += 1 }
  func registerDisplaySource(_ descriptor: DisplaySourceDescriptor) throws(MainLoopError) {}
  func releaseDisplaySource(_ descriptor: DisplaySourceDescriptor) {}
  func shutdown() { coordinator.invalidate() }
}

@Suite("MainLoopThreadValidation & Protocol")
struct MainLoopThreadValidationTests {
  @Test("validateLinuxThreadIdentity fails closed for nil, non-positive, and mismatched IDs")
  func linuxThreadIdentityValidation() {
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: nil, pid: 42) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: 0, pid: 42) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: -1, pid: 42) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: 42, pid: 0) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: 42, pid: -7) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: 99, pid: 42) != nil)
    #expect(MainLoopThreadValidation.validateLinuxThreadIdentity(tid: 42, pid: 42) == nil)
  }

  @Test("MainLoopOwnerProtocol exposes rearmDisplaySources via existential handle")
  func protocolExposesRearmDisplaySources() {
    let stub = StubMainLoopOwner()
    let owner: any MainLoopOwnerProtocol = stub
    owner.rearmDisplaySources()
    #expect(stub.rearmCount == 1)
  }
}

#if (os(Linux) || os(Windows)) && canImport(Dispatch)
  @Suite("MainLoopOwner Entry Guards")
  struct MainLoopOwnerGuardTests {
    @Test("MainLoopOwner rejects initialization inside a Swift concurrency task")
    func rejectsSwiftTaskEntry() async {
      do {
        _ = try MainLoopOwner()
        Issue.record("Expected MainLoopOwner.init() to reject execution inside a Swift Task")
      } catch let error {
        if case .invalidThread = error {
          // Expected.
        } else {
          Issue.record("Expected invalidThread error, got \(error)")
        }
      }
    }

    @Test("MainLoopOwner rejects initialization on a non-initial native worker thread")
    func rejectsBackgroundWorkerThread() {
      let capturedError = Mutex<MainLoopError?>(nil)
      let worker = NativeWorker(name: "mainloop-guard") {
        do throws(MainLoopError) {
          _ = try MainLoopOwner()
        } catch {
          capturedError.withLock { $0 = error }
        }
      }
      #expect(worker != nil)
      worker?.join()

      let error = capturedError.withLock { $0 }
      if case .invalidThread = error {
        // Expected.
      } else {
        let description = String(describing: error)
        Issue.record("Expected invalidThread error on worker thread, got \(description)")
      }
    }
  }
#endif
