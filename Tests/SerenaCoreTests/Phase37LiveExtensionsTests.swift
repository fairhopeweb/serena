import SerenaCore
import Synchronization
import Testing

@Suite("Phase 37 LiveUniforms & LiveBars")
struct Phase37LiveExtensionsTests {
  @Test("LiveUniforms publishes atomically, rejects NaN, normalizes -0.0, and delivers wakes")
  func liveUniformsAtomicsAndWakes() {
    let wakes = Atomic<Int>(0)
    let u = LiveUniforms(SIMD4(1.0, 2.0, 3.0, 4.0))
    let token = u.addWakeObserver {
      wakes.wrappingAdd(1, ordering: .relaxed)
    }

    #expect(u.value == SIMD4(1.0, 2.0, 3.0, 4.0))
    #expect(u.version == 1)

    // Identical value is coalesced with 0 wakes.
    #expect(u.set(SIMD4(1.0, 2.0, 3.0, 4.0)) == false)
    #expect(u.version == 1)
    #expect(wakes.load(ordering: .acquiring) == 0)

    // NaN lane is rejected without mutating stored value or waking.
    #expect(u.set(SIMD4(.nan, 2.0, 3.0, 4.0)) == false)
    #expect(u.value == SIMD4(1.0, 2.0, 3.0, 4.0))
    #expect(wakes.load(ordering: .acquiring) == 0)

    // Single-lane update and negative-zero normalization.
    #expect(u.setLane(0, to: -0.0) == true)
    #expect(u.value.x.bitPattern == Float(0.0).bitPattern)
    #expect(wakes.load(ordering: .acquiring) == 1)
    #expect(u.setLane(0, to: 0.0) == false)
    #expect(wakes.load(ordering: .acquiring) == 1)

    // Infinities clamp to finite magnitude.
    #expect(u.set(SIMD4(.infinity, -.infinity, 0.5, 1.0)) == true)
    #expect(u.value.x == Float.greatestFiniteMagnitude)
    #expect(u.value.y == -Float.greatestFiniteMagnitude)
    #expect(wakes.load(ordering: .acquiring) == 2)

    u.removeWakeObserver(token)
    #expect(u.set(SIMD4(0.1, 0.2, 0.3, 0.4)) == true)
    #expect(wakes.load(ordering: .acquiring) == 2)
  }

  @Test(
    "LiveBars updates 16 InlineArray bars atomically with clamping, wakes, and zero-alloc reads")
  func liveBarsAtomicUpdatesAndWakes() {
    let wakes = Atomic<Int>(0)
    let bars = LiveBars(levels: [0.1, 0.5, 1.5, -0.2, .nan, .infinity])
    #expect(bars[0] == 0.1)
    #expect(bars[1] == 0.5)
    #expect(bars[2] == 1.0)
    #expect(bars[3] == 0.0)
    #expect(bars[4] == 0.0)
    #expect(bars[5] == 1.0)
    #expect(bars[15] == 0.0)
    #expect(bars[99] == 0.0)

    let token = bars.addWakeObserver {
      wakes.wrappingAdd(1, ordering: .relaxed)
    }

    // Coalesces identical bar update.
    #expect(bars.setBar(1, level: 0.5) == false)
    #expect(wakes.load(ordering: .acquiring) == 0)

    // Distinct single-bar update wakes once.
    #expect(bars.setBar(1, level: 0.85) == true)
    #expect(bars[1] == 0.85)
    #expect(wakes.load(ordering: .acquiring) == 1)

    // Steady-state InlineArray + SIMD4 loop executes cleanly with deterministic snapshot.
    var frame = InlineArray<16, Float>(repeating: 0.0)
    for step in 1...120 {
      let base = Float(step) / 120.0
      for i in 0..<16 {
        frame[i] = min(max(base * Float(i + 1) / 16.0, 0.0), 1.0)
      }
      _ = bars.set(frame)
      let (b0, b1, b2, b3) = bars.snapshotSIMD()
      #expect(b0.x >= 0.0 && b3.w <= 1.0)
      #expect(b1.y.isFinite && b2.z.isFinite)
    }
    #expect(wakes.load(ordering: .acquiring) == 121)

    let (b0, b1, b2, b3) = bars.snapshotSIMD()
    #expect(abs(b0.x - 1.0 / 16.0) < 1e-5)
    #expect(abs(b1.x - 5.0 / 16.0) < 1e-5)
    #expect(abs(b2.x - 9.0 / 16.0) < 1e-5)
    #expect(abs(b3.w - 1.0) < 1e-5)

    bars.removeWakeObserver(token)
    #expect(bars.setSIMD(.zero, .zero, .zero, .zero) == true)
    #expect(wakes.load(ordering: .acquiring) == 121)
  }

  @Test("LiveBars concurrent producer/consumer stress maintains bounded coherent snapshots")
  func liveBarsConcurrentStress() async {
    let bars = LiveBars()
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        var inline = InlineArray<16, Float>(repeating: 0.0)
        for iter in 0..<400 {
          let v = Float(iter % 100) / 100.0
          for i in 0..<16 { inline[i] = v }
          _ = bars.set(inline)
        }
      }
      group.addTask {
        for _ in 0..<400 {
          let snap = bars.snapshot()
          let first = snap[0]
          for i in 1..<16 {
            #expect(snap[i] == first)
          }
        }
      }
    }
    #expect(bars.version > 1)
  }

  @Test("LiveUniforms.setLane updates independent lanes atomically under concurrent writers")
  func liveUniformsConcurrentSetLane() async {
    let uniforms = LiveUniforms(SIMD4(0, 0, 0, 0))
    await withTaskGroup(of: Void.self) { group in
      for lane in 0..<4 {
        group.addTask {
          for step in 1...200 {
            _ = uniforms.setLane(lane, to: Float(lane * 1_000 + step))
          }
        }
      }
    }
    let final = uniforms.value
    #expect(final.x == 200.0)
    #expect(final.y == 1_200.0)
    #expect(final.z == 2_200.0)
    #expect(final.w == 3_200.0)
  }
}
