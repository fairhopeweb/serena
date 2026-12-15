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
}
