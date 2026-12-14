import SerenaCore
import Testing

@testable import SerenaEndurance

@Suite("deterministic endurance gates")
struct EnduranceGateTests {
  @Test("The command requires a duration; smoke ignores inherited settings")
  func duration() throws {
    func configured(_ probe: EnduranceProbe, _ raw: String?) -> Result<Duration?, any Error> {
      let values = raw.map { ["SERENA_ENDURANCE_SECONDS": $0] } ?? [:]
      return SerenaConfiguration.withValues(values) { Result { try probe.duration() } }
    }

    for seconds in [5, 300, 600, 601, 43_200] {
      let raw = String(seconds)
      let smoke = try configured(.smoke, raw).get()
      let timed = try configured(.timed, raw).get()
      #expect(smoke == nil)
      #expect(timed == .seconds(seconds))
    }
    let invalid: [String?] = [nil, "", "4", "43201", "5.5", "never", "999999999999999999999"]
    for raw in invalid {
      let smoke = try configured(.smoke, raw).get()
      #expect(smoke == nil)
      #expect(throws: EnduranceFailure.self) { try configured(.timed, raw).get() }
    }
  }

  @Test("Each live GPU owner needs its own positive buffer and texture balances")
  func liveGPUOwner() throws {
    let complete = GPUMemoryBytes(buffers: 1, textures: 1)
    let snapshot = MemorySnapshot(gpuOwners: [
      1: complete, 2: GPUMemoryBytes(textures: 1), 3: GPUMemoryBytes(buffers: 1),
    ])
    #expect(try snapshot.liveGPUBytes(for: 1) == complete)
    #expect(throws: EnduranceFailure.self) { try snapshot.liveGPUBytes(for: 2) }
    #expect(throws: EnduranceFailure.self) { try snapshot.liveGPUBytes(for: 3) }
    #expect(throws: EnduranceFailure.self) { try snapshot.liveGPUBytes(for: 4) }
  }

  @Test("The close deadline starts at request, not first poll, and rejects a late release")
  func releaseDeadline() {
    let start = ContinuousClock.now
    let deadline = EnduranceDeadline(requested: start)
    let boundary = start + .seconds(2)
    #expect(deadline.observe(released: false, at: start) == .waiting)
    #expect(deadline.observe(released: true, at: boundary) == .released)
    #expect(deadline.observe(released: false, at: boundary) == .timedOut)
    // A close request or the last poll can itself take us past the deadline.
    let late = boundary + .nanoseconds(1)
    #expect(deadline.observe(released: true, at: late) == .timedOut)
    #expect(deadline.observe(released: false, at: late) == .timedOut)
  }

  private func idle(
    rss: UInt64 = 100, footprint: UInt64 = 200, gpu: UInt64 = 300,
    threads: Int? = 4, cpu: Double? = 0, wakeups: UInt64? = 0, seconds: Double = 1
  ) -> EnduranceIdle {
    EnduranceIdle(
      memory: MemorySnapshot(
        gpuBuffersBytes: gpu, physFootprintBytes: footprint, residentBytes: rss
      ),
      threads: threads, cpuSeconds: cpu, wakeups: wakeups, elapsed: seconds,
      hostWakes: 0, activeWakes: 1
    )
  }

  @Test("Idle resource thresholds are inclusive, independent and reject absent counters")
  func idleLimits() throws {
    let mib: UInt64 = 1_048_576
    #if os(macOS)
      let bytes = 64 * mib
      let threads = 12
    #else
      let bytes = 96 * mib
      let threads = 16
    #endif
    let base = idle()
    try idle(rss: bytes + 100, footprint: bytes + 200, gpu: 8 * mib + 300, threads: threads)
      .validate(against: base)
    #expect(throws: EnduranceLimit.rss) { try idle(rss: bytes + 101).validate(against: base) }
    #expect(throws: EnduranceLimit.footprint) {
      try idle(footprint: bytes + 201).validate(against: base)
    }
    #expect(throws: EnduranceLimit.logicalGPU) {
      try idle(gpu: 8 * mib + 301).validate(against: base)
    }
    #expect(throws: EnduranceLimit.threads) {
      try idle(threads: threads + 1).validate(against: base)
    }
    #expect(throws: EnduranceLimit.threads) { try idle(threads: nil).validate(against: base) }
    #expect(throws: EnduranceLimit.cpu) { try idle(cpu: nil).validate(against: base) }
    #expect(throws: EnduranceLimit.rss) { try idle(rss: 0).validate(against: base) }
    #expect(throws: EnduranceLimit.footprint) { try idle(footprint: 0).validate(against: base) }
    #if os(macOS)
      #expect(throws: EnduranceLimit.wakeups) { try idle(wakeups: nil).validate(against: base) }
    #else
      try idle(wakeups: nil).validate(against: base)
    #endif
  }

  @Test("Idle rates weight by duration and nearest-rank p95 retains the slow tail")
  func timedLimits() throws {
    #if os(macOS)
      let seconds = 0.05
      let frame = 100.0
    #else
      let seconds = 0.08
      let frame = 200.0
    #endif
    var totals = EnduranceTotals()
    try totals.record(idle(cpu: seconds, wakeups: 40, seconds: 0.25), frameTimes: [999, frame])
    try totals.record(idle(seconds: 0.75), frameTimes: Array(repeating: 1, count: 18))
    #expect(totals.cpuPercent == seconds * 100)
    #expect(totals.wakeRate == 40)
    #expect(totals.frameP95 == frame)
    try totals.validate()

    var slow = totals
    try slow.record(idle(), frameTimes: [frame + 1])
    #expect(throws: EnduranceLimit.latency) { try slow.validate() }
    var busy = totals
    try busy.record(idle(cpu: seconds + 0.01), frameTimes: [1])
    #expect(throws: EnduranceLimit.cpu) { try busy.validate() }
    #if os(macOS)
      try totals.record(idle(wakeups: 41), frameTimes: [1])
      #expect(throws: EnduranceLimit.wakeups) { try totals.validate() }
    #endif
  }

  @Test("Timed idle enforces the minimum floor and rejects missing or short sleeps")
  func minimumIdleFloor() throws {
    try EnduranceIdle.checkElapsed(0.01, timed: false)
    try EnduranceIdle.checkElapsed(0.24, timed: true)
    try EnduranceIdle.checkElapsed(0.25, timed: true)
    for bad in [0.0, -0.1, .nan, .infinity] {
      #expect(throws: EnduranceFailure.self) {
        try EnduranceIdle.checkElapsed(bad, timed: false)
      }
      #expect(throws: EnduranceFailure.self) {
        try EnduranceIdle.checkElapsed(bad, timed: true)
      }
    }
    for short in [0.001, 0.01, 0.125, 0.239] {
      #expect(throws: EnduranceFailure.self) {
        try EnduranceIdle.checkElapsed(short, timed: true)
      }
    }

    var timedTotals = EnduranceTotals(maxFrames: 8, timed: true)
    #expect(throws: EnduranceFailure.self) {
      try timedTotals.record(idle(seconds: 0.01), frameTimes: [1, 1, 1, 1])
    }
    #expect(timedTotals.cycles == 0)
    #expect(timedTotals.frames.isEmpty)
  }

  @Test("Frame cap pre-reserves storage, keeps exact p95, and fails closed when exceeded")
  func frameCapAndExactP95() throws {
    #expect(EnduranceTotals.frameCap(for: nil) == 8)
    #expect(EnduranceTotals.frameCap(for: .seconds(5)) == 84)
    #expect(EnduranceTotals.frameCap(for: .seconds(300)) == 4_804)
    #expect(EnduranceTotals.frameCap(for: .seconds(600)) == 9_604)
    #expect(EnduranceTotals.frameCap(for: .seconds(43_200)) == 691_204)
    let maxBytes = EnduranceTotals.frameCap(for: .seconds(43_200)) * MemoryLayout<Double>.stride
    #expect(maxBytes == 5_529_632)

    let cap = 200
    var totals = EnduranceTotals(maxFrames: cap, timed: true)
    let reservedCapacity = totals.frames.capacity
    #expect(reservedCapacity >= cap)
    // 50 cycles * 4 frames = 200 samples: 190 fast (1.0..1.9 ms), 10 slow (50..59 ms).
    for cycle in 0..<47 {
      let base = 1.0 + Double(cycle % 10) * 0.1
      try totals.record(idle(seconds: 0.25), frameTimes: [base, base, base, base])
    }
    // 188 fast so far; add 2 fast (1.5, 2.0) and 2 slow (50.0, 51.0) -> 190th sorted sample is 2.0.
    try totals.record(idle(seconds: 0.25), frameTimes: [1.5, 2.0, 50.0, 51.0])
    try totals.record(idle(seconds: 0.25), frameTimes: [52.0, 53.0, 54.0, 55.0])
    try totals.record(idle(seconds: 0.25), frameTimes: [56.0, 57.0, 58.0, 59.0])
    #expect(totals.cycles == 50)
    #expect(totals.frames.count == cap)
    #expect(totals.frames.capacity == reservedCapacity)
    #expect(totals.frameP95 == 2.0)
    try totals.validate()

    #expect(throws: EnduranceFailure.self) {
      try totals.record(idle(seconds: 0.25), frameTimes: [1.0, 1.0, 1.0, 1.0])
    }
    #expect(totals.cycles == 50)
    #expect(totals.frames.count == cap)
    #expect(totals.frames.capacity == reservedCapacity)

    // A partial overflow must fail closed rather than silently truncating to the remaining slots.
    var partial = EnduranceTotals(maxFrames: 6, timed: true)
    try partial.record(idle(seconds: 0.24), frameTimes: [1.0, 2.0, 3.0, 4.0])
    #expect(throws: EnduranceFailure.self) {
      try partial.record(idle(seconds: 0.24), frameTimes: [5.0, 6.0, 7.0, 8.0])
    }
    #expect(partial.cycles == 1)
    #expect(partial.frames == [1.0, 2.0, 3.0, 4.0])

    var invalid = EnduranceTotals(maxFrames: 8, timed: true)
    for bad in [-0.1, .nan, .infinity] {
      #expect(throws: EnduranceFailure.self) {
        try invalid.record(idle(seconds: 0.25), frameTimes: [1.0, bad, 1.0, 1.0])
      }
    }
    #expect(invalid.frames.isEmpty)
  }

  @Test("Normal runs log every cycle through 600s; longer runs sample first and every Nth cycle")
  func logSampling() {
    #expect(EnduranceProbe.reportStride(for: nil) == 1)
    #expect(EnduranceProbe.reportStride(for: .seconds(5)) == 1)
    #expect(EnduranceProbe.reportStride(for: .seconds(300)) == 1)
    #expect(EnduranceProbe.reportStride(for: .seconds(600)) == 1)
    #expect(EnduranceProbe.reportStride(for: .seconds(601)) == EnduranceProbe.extendedReportStride)
    #expect(
      EnduranceProbe.reportStride(for: .seconds(43_200)) == EnduranceProbe.extendedReportStride
    )

    for cycle in 1...10 {
      #expect(EnduranceProbe.shouldReport(cycle: cycle, stride: 1))
    }
    #expect(!EnduranceProbe.shouldReport(cycle: 0, stride: 1))

    let stride = EnduranceProbe.extendedReportStride
    #expect(!EnduranceProbe.shouldReport(cycle: 0, stride: stride))
    #expect(EnduranceProbe.shouldReport(cycle: 1, stride: stride))
    #expect(!EnduranceProbe.shouldReport(cycle: 2, stride: stride))
    #expect(!EnduranceProbe.shouldReport(cycle: stride - 1, stride: stride))
    #expect(EnduranceProbe.shouldReport(cycle: stride, stride: stride))
    #expect(!EnduranceProbe.shouldReport(cycle: stride + 1, stride: stride))
    #expect(EnduranceProbe.shouldReport(cycle: stride * 2, stride: stride))

    // Across 144,000 cycles (~12 h at 3.3 cycles/s), log sampling emits 721 cycle records.
    var emitted = 0
    for cycle in 1...144_000 where EnduranceProbe.shouldReport(cycle: cycle, stride: stride) {
      emitted += 1
    }
    #expect(emitted == 1 + 144_000 / stride)
  }
}
