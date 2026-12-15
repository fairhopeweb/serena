import SerenaHostSPI
import Synchronization
import Testing

@Suite("Native event pump and shared display registration")
struct NativeEventLoopSpikeTests {
  @Test("An active library caps blocking waits and leaves tighter deadlines intact")
  func deadlines() {
    let loop = NativeEventLoopIntegration()
    #expect(loop.waylandDisplay() == 0)
    #expect(loop.pump(timeoutMilliseconds: -1) == -1)
    final class Active: Sendable { let flag = Atomic(true) }
    let active = Active()
    loop.install(
      waylandDisplay: { 123 },
      pump: { [weak loop] in
        guard loop?.waylandDisplay() == 123 else { return false }
        return active.flag.load(ordering: .relaxed)
      }, prepareWindowClose: { active.flag.store(false, ordering: .relaxed) })
    loop.install(waylandDisplay: { 0 }, pump: { false }, prepareWindowClose: {})
    #expect(loop.waylandDisplay() == 123)
    #expect(loop.pump(timeoutMilliseconds: -1) == 16)
    #expect(loop.pump(timeoutMilliseconds: 200) == 16)
    #expect(loop.pump(timeoutMilliseconds: 5) == 5)
    #expect(loop.pump(timeoutMilliseconds: 0) == 0)
    loop.prepareWindowClose()
    #expect(loop.pump(timeoutMilliseconds: 200) == 200)
  }

  @Test("Activation wake fires on first provider installation and explicit notifyActivated")
  func activationWakeLifecycle() {
    let loop = NativeEventLoopIntegration()
    let wakeCount = Mutex(0)
    loop.setActivationWake {
      wakeCount.withLock { $0 += 1 }
    }

    // First install triggers activation wake once.
    loop.install(waylandDisplay: { 456 }, pump: { true }, prepareWindowClose: {})
    #expect(wakeCount.withLock { $0 } == 1)

    // Duplicate install is ignored and does not trigger another wake.
    loop.install(waylandDisplay: { 789 }, pump: { false }, prepareWindowClose: {})
    #expect(wakeCount.withLock { $0 } == 1)
    #expect(loop.waylandDisplay() == 456)

    // Explicit activation notification wakes the active outer loop.
    loop.notifyActivated()
    #expect(wakeCount.withLock { $0 } == 2)

    // Clearing the activation wake stops future notifications cleanly.
    loop.setActivationWake(nil)
    loop.notifyActivated()
    #expect(wakeCount.withLock { $0 } == 2)
  }
}
