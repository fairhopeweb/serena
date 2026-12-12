import SerenaCore
import SerenaHostSPI
import Synchronization
import Testing

@testable import SerenaHost

private final class PacingDevice: PacedDisplayLink {
  private struct Storage: Sendable {
    var running = false
    var fps: Double?
    var tick: (@Sendable () -> Void)?
    var log: [String] = []
  }
  private let state = Mutex(Storage())
  let isAvailable = true
  let scanoutLeadSeconds: Double? = 0.007
  var isRunning: Bool { state.withLock { $0.running } }
  var targetFPS: Double? { state.withLock { $0.fps } }
  var log: [String] { state.withLock { $0.log } }

  func start() -> Bool {
    state.withLock {
      $0.running = true
      $0.log.append("start")
    }
    return true
  }

  func stop() -> Bool {
    state.withLock {
      $0.running = false
      $0.log.append("stop")
    }
    return true
  }

  func invalidate() { state.withLock { $0.tick = nil } }
  func setTargetFPS(_ fps: Double) {
    state.withLock {
      $0.fps = fps
      $0.log.append("fps")
    }
  }
  func setOnTick(_ handler: (@Sendable () -> Void)?) { state.withLock { $0.tick = handler } }
  func currentEnvironment() -> DisplayEnvironmentInfo? { DisplayEnvironmentInfo(maxRefreshHz: 90) }
  func readSnapshot() -> DisplayLinkSample? { nil }
  func simulateTickForTesting(
    targetScanoutSeconds _: Double, firedAtSeconds _: Double, nominalRefreshHz _: Double
  ) -> Bool {
    let callback = state.withLock { $0.tick }
    callback?()
    return callback != nil
  }
}

@Suite("Per-window pacing effects")
struct DisplayLinkPacerTests {
  @Test("Start, refresh, focus and stop reach the device in policy order")
  func hardwareEffects() {
    let device = PacingDevice()
    let pacer = DisplayLinkPacer(
      policy: .init(), environment: .init(maxRefreshHz: 120), displayLink: device
    )
    pacer.setDemand(.interactive, now: 0)
    #expect(device.targetFPS == 120)
    #expect(pacer.nextPresentationTimestamp(now: 1) == 1.007)
    pacer.updateEnvironment(isFocused: true, now: 1)
    #expect(device.targetFPS == 90)
    pacer.updateEnvironment(isFocused: false, now: 2)
    #expect(device.targetFPS == 30)
    pacer.stopImmediately()
    #expect(device.log == ["fps", "start", "fps", "fps", "stop"])
    #expect(!device.isRunning)
  }

  @Test("Concurrent stop, coast and restart keep demand and device in sync")
  func concurrentEffects() async {
    let device = PacingDevice()
    let pacer = DisplayLinkPacer(
      policy: .init(coastDurationSeconds: 0.01), environment: .init(maxRefreshHz: 120),
      displayLink: device
    )
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<50 {
        group.addTask {
          pacer.setDemand(.interactive, now: 0)
          pacer.setDemand(.none, now: 1)
          pacer.stopImmediately()
        }
        group.addTask {
          pacer.setDemand(.ambient, now: 2)
          pacer.updateEnvironment(isFocused: true, now: 3)
        }
      }
    }
    pacer.setDemand(.interactive, now: 4)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(device.isRunning)
    #expect(device.targetFPS == pacer.effectiveRefreshHz)
    let lifecycle = device.log.filter { $0 != "fps" }
    for (index, effect) in lifecycle.enumerated() {
      #expect(effect == (index.isMultiple(of: 2) ? "start" : "stop"))
    }
  }

  @Test("A display callback during rendering satisfies the next wait without sleeping")
  func pulseBeforeWait() async {
    let device = PacingDevice()
    let pacer = DisplayLinkPacer(
      policy: .init(), environment: .init(maxRefreshHz: 1), displayLink: device
    )
    pacer.setDemand(.interactive, now: 0)
    let start = ContinuousClock.now
    #expect(
      device.simulateTickForTesting(
        targetScanoutSeconds: 1, firedAtSeconds: 0, nominalRefreshHz: 1))
    await pacer.waitForNextFrame(after: start)
    #expect(start.duration(to: .now) < .milliseconds(500))
  }

  @Test("A silent display uses a bounded refresh deadline and cancellation interrupts it")
  func fallbackAndCancellation() async {
    let pacer = DisplayLinkPacer(
      policy: .init(), environment: .init(maxRefreshHz: 100), displayLink: PacingDevice()
    )
    pacer.setDemand(.interactive, now: 0)
    let start = ContinuousClock.now
    await pacer.waitForNextFrame(after: start)
    #expect(start.duration(to: .now) >= .milliseconds(9))
    pacer.updateEnvironment(.init(maxRefreshHz: 1), isFocused: true, now: 1)
    let later = ContinuousClock.now
    let waiter = Task { await pacer.waitForNextFrame(after: later) }
    waiter.cancel()
    await waiter.value
    #expect(later.duration(to: .now) < .milliseconds(500))
  }
}
