import SerenaCore
import Synchronization
import Testing

@Suite("Live wake observers and dirty hints")
struct LiveWakeObserverTests {
  @Test("A nested write sees observer changes without invalidating the outer snapshot")
  func reentrantSnapshot() {
    let bars = LiveBars()
    let events = Mutex<[String]>([])
    let second = Mutex<LiveWakeToken?>(nil)
    let first = bars.addWakeObserver {
      let version = bars.version
      events.withLock { $0.append("first \(version)") }
      guard bars[0] == 1, let token = second.withLock({ $0 }) else { return }
      bars.removeWakeObserver(token)
      bars.addWakeObserver { events.withLock { $0.append("third") } }
      bars.setBar(0, level: 0.5)
    }
    let token = bars.addWakeObserver { events.withLock { $0.append("second") } }
    second.withLock { $0 = token }

    #expect(bars.set(levels: [1]))
    #expect(events.withLock { $0 } == ["first 2", "first 3", "third", "second"])
    bars.removeWakeObserver(first)
    bars.removeWakeObserver(token)
    #expect(!bars.setBar(0, level: 0.5))
    #expect(bars.setSIMD(.zero, .zero, .zero, .zero))
    #expect(bars.version == 4)
    #expect(events.withLock { $0 } == ["first 2", "first 3", "third", "second", "third"])
  }

  @Test("Observer removal releases captures outside the lock")
  func reentrantRelease() {
    let live = Live<Float>(0)
    let token = live.addWakeObserver { [capture = RegisterOnRelease(live)] in
      withExtendedLifetime(capture) {}
    }
    live.removeWakeObserver(token)
    #expect(live.value == 1)
  }

  private final class RegisterOnRelease: Sendable {
    let live: Live<Float>

    init(_ live: Live<Float>) {
      self.live = live
    }

    deinit {
      let token = live.addWakeObserver {}
      live.set(1)
      live.removeWakeObserver(token)
    }
  }

  @Test("Uniform lane and vector writes advance the hint before waking, only on change")
  func uniformVersion() {
    let wakes = Atomic<Int>(0)
    let uniforms = LiveUniforms { wakes.wrappingAdd(1, ordering: .relaxed) }
    let versions = Mutex<[UInt64]>([])
    let token = uniforms.addWakeObserver {
      versions.withLock { $0.append(uniforms.version) }
    }
    #expect(!uniforms.setLane(0, to: -.zero))
    #expect(uniforms.setLane(1, to: 1))
    #expect(!uniforms.set(SIMD4(0, 1, 0, 0)))
    #expect(!uniforms.setLane(1, to: .nan))
    #expect(uniforms.set(.zero))
    uniforms.removeWakeObserver(token)
    #expect(uniforms.setLane(3, to: 1))
    #expect(versions.withLock { $0 } == [2, 3])
    #expect(wakes.load(ordering: .relaxed) == 3)
    #expect(uniforms.version == 4)
  }

  @Test("Concurrent dirty hints advance without binding a generation to a particular sample")
  func concurrentDirtyHints() async {
    let live = Live<Float>(0)
    let wakes = Atomic<Int>(0)
    let token = live.addWakeObserver { wakes.wrappingAdd(1, ordering: .relaxed) }
    await withTaskGroup(of: Void.self) { group in
      for writer in 0..<4 {
        group.addTask {
          var hint = live.version
          for step in 1...100 {
            // All writes are distinct, regardless of the order in which writers publish.
            live.set(Float(writer * 100 + step))
            let next = live.version
            #expect(next > hint)
            hint = next
          }
        }
      }
    }
    #expect(live.version == 401)
    #expect(wakes.load(ordering: .relaxed) == 400)
    live.removeWakeObserver(token)
    #expect(!live.set(live.value))
    #expect(!live.set(.nan))
    #expect(live.version == 401)
  }
}
