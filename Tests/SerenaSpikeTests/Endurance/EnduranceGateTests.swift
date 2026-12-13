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

    for seconds in [5, 600] {
      let raw = String(seconds)
      let smoke = try configured(.smoke, raw).get()
      let timed = try configured(.timed, raw).get()
      #expect(smoke == nil)
      #expect(timed == .seconds(seconds))
    }
    let invalid: [String?] = [nil, "", "4", "601", "5.5", "never", "999999999999999999999"]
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
    totals.record(idle(cpu: seconds, wakeups: 40, seconds: 0.25), frameTimes: [999, frame])
    totals.record(idle(seconds: 0.75), frameTimes: Array(repeating: 1, count: 18))
    #expect(totals.cpuPercent == seconds * 100)
    #expect(totals.wakeRate == 40)
    #expect(totals.frameP95 == frame)
    try totals.validate()

    var slow = totals
    slow.record(idle(), frameTimes: [frame + 1])
    #expect(throws: EnduranceLimit.latency) { try slow.validate() }
    var busy = totals
    busy.record(idle(cpu: seconds + 0.01), frameTimes: [1])
    #expect(throws: EnduranceLimit.cpu) { try busy.validate() }
    #if os(macOS)
      totals.record(idle(wakeups: 41), frameTimes: [1])
      #expect(throws: EnduranceLimit.wakeups) { try totals.validate() }
    #endif
  }
}
