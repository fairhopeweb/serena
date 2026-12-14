import SerenaCore
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif os(Windows)
  import WinSDK
#endif

extension Duration {
  var millisecondsValue: Double {
    Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
  }
}

/// Process counters only. Never substitute an event-loop request count for a kernel wakeup.
@safe
private enum ProcessCounters {
  static func cpuSeconds() -> Double? {
    #if os(Windows)
      var start = FILETIME()
      var end = FILETIME()
      var kernel = FILETIME()
      var user = FILETIME()
      guard unsafe GetProcessTimes(GetCurrentProcess(), &start, &end, &kernel, &user) else {
        return nil
      }
      func seconds(_ time: FILETIME) -> Double {
        Double(UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime)) / 1e7
      }
      return seconds(kernel) + seconds(user)
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      var time = timespec()
      guard unsafe clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time) == 0 else { return nil }
      return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    #else
      return nil
    #endif
  }

  static func wakeups() -> UInt64? {
    #if os(macOS)
      var info = rusage_info_v2()
      // libproc's opaque output parameter writes the versioned struct, not a pointer value.
      let result = withUnsafeMutableBytes(of: &info) { bytes in
        unsafe proc_pid_rusage(
          getpid(), RUSAGE_INFO_V2,
          bytes.baseAddress?.assumingMemoryBound(to: rusage_info_t?.self)
        )
      }
      return result == 0 ? info.ri_interrupt_wkups : nil
    #else
      return nil
    #endif
  }

  static func threads() -> Int? {
    #if os(macOS)
      var info = proc_taskinfo()
      let size = Int32(MemoryLayout<proc_taskinfo>.size)
      let read = unsafe proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size)
      return read == size ? Int(info.pti_threadnum) : nil
    #elseif os(Linux)
      guard let bytes = try? BoundedFileIO.readAll(at: "/proc/self/status", maxBytes: 65_536)
      else { return nil }
      for line in String(decoding: bytes, as: UTF8.self).split(separator: "\n") {
        let fields = line.split(whereSeparator: \.isWhitespace)
        if fields.count == 2 && fields[0] == "Threads:" { return Int(fields[1]) }
      }
      return nil
    #elseif os(Windows)
      let raw = unsafe CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
      guard let handle = unsafe raw, unsafe handle != INVALID_HANDLE_VALUE else { return nil }
      defer { _ = unsafe CloseHandle(handle) }
      var entry = PROCESSENTRY32W()
      entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
      guard unsafe Process32FirstW(handle, &entry) else { return nil }
      repeat {
        if entry.th32ProcessID == GetCurrentProcessId() { return Int(entry.cntThreads) }
      } while unsafe Process32NextW(handle, &entry)
      return nil
    #else
      return nil
    #endif
  }
}

extension MemorySnapshot {
  func liveGPUBytes(for owner: UInt64) throws(EnduranceFailure) -> GPUMemoryBytes {
    let bytes = try unwrap(gpuOwners[owner], "Unregistered GPU owner \(owner)")
    try check(bytes.buffers > 0, "GPU owner \(owner) has no buffer bytes")
    try check(bytes.textures > 0, "GPU owner \(owner) has no texture bytes")
    return bytes
  }
}

/// Weak witnesses distinguish actual teardown from a close request or a hidden view.
@AppActor
final class EnduranceWindow {
  private weak var host: AnyObject?
  private weak var pipeline: RenderPipeline?
  let owner: UInt64?
  let bytes: GPUMemoryBytes
  let backend: WebGPUBackendKind

  init<Root: View>(_ host: SerenaAppHost<Root>) async throws {
    self.host = host
    self.pipeline = host.pipeline
    let adapter = await host.pipeline.adapterInfo
    self.backend = adapter.backendKind
    self.owner = await host.pipeline.gpuResourceOwnerID
    if adapter.backendKind != .softwareReference {
      let id = try unwrap(owner, "Missing GPU owner ID")
      bytes = try MemoryRegistry.shared.snapshot().liveGPUBytes(for: id)
    } else {
      try check(
        !SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU"),
        "Software renderer with SERENA_REQUIRE_GPU set")
      bytes = GPUMemoryBytes()
    }
  }

  var released: Bool {
    guard host == nil && pipeline == nil else { return false }
    guard let owner else { return true }
    return MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil
  }
}

struct EnduranceDeadline {
  enum Observation: Equatable { case waiting, released, timedOut }
  let requested: ContinuousClock.Instant

  func observe(released: Bool, at time: ContinuousClock.Instant) -> Observation {
    let elapsed = requested.duration(to: time)
    if elapsed > .seconds(2) { return .timedOut }
    if released { return .released }
    return elapsed == .seconds(2) ? .timedOut : .waiting
  }
}

struct EnduranceIdle {
  let memory: MemorySnapshot
  let threads: Int?
  let cpuSeconds: Double?
  let wakeups: UInt64?
  let elapsed: Double
  let hostWakes: Int
  let activeWakes: Int
}

extension EnduranceIdle {
  static let timedIdleMilliseconds = 250
  static let minimumTimedIdleSeconds = 0.24

  static func checkElapsed(_ elapsed: Double, timed: Bool) throws(EnduranceFailure) {
    try check(elapsed.isFinite && elapsed > 0, "Invalid idle duration")
    if timed {
      try check(
        elapsed >= minimumTimedIdleSeconds,
        "Timed idle \(elapsed)s fell below \(minimumTimedIdleSeconds)s floor"
      )
    }
  }

  @AppActor
  init(_ fixture: EnduranceFixture, timed: Bool, initialWakes: Int) async throws {
    let host = fixture.editor.host
    let frames = await host.pipeline.renderedFrameCount
    let initial = fixture.wakeCount.value
    activeWakes = initial - initialWakes
    try check(activeWakes > 0, "No host wakes during activity")
    let wakes = ProcessCounters.wakeups()
    let cpu = ProcessCounters.cpuSeconds()
    let start = ContinuousClock.now
    try await Task.sleep(for: .milliseconds(timed ? Self.timedIdleMilliseconds : 10))
    elapsed = start.duration(to: .now).millisecondsValue / 1_000
    let endCPU = ProcessCounters.cpuSeconds()
    let endWakes = ProcessCounters.wakeups()
    hostWakes = fixture.wakeCount.value - initial
    cpuSeconds = cpu.flatMap { first in endCPU.flatMap { $0 >= first ? $0 - first : nil } }
    wakeups = wakes.flatMap { first in endWakes.flatMap { $0 >= first ? $0 - first : nil } }
    threads = ProcessCounters.threads()
    memory = MemoryRegistry.shared.snapshot()
    try Self.checkElapsed(elapsed, timed: timed)
    try check(hostWakes == 0, "Host woke during idle")
    try check(await host.pipeline.renderedFrameCount == frames, "Frame rendered during idle")
    try check(!host.needsCommit, "Pending commit after idle")
  }

  func report(_ label: String) {
    let cpu = cpuSeconds.map { String($0 * 100 / elapsed) } ?? "unavailable"
    let interrupts = wakeups.map(String.init) ?? "unavailable"
    let workers = threads.map(String.init) ?? "unavailable"
    print(
      "endurance \(label) idleSeconds=\(elapsed) cpuPercent=\(cpu) interruptWakes=\(interrupts)"
        + " activeWakes=\(activeWakes) hostWakes=\(hostWakes) threads=\(workers)"
        + " rss=\(memory.residentBytes)"
        + " footprint=\(memory.physFootprintBytes) peak=\(memory.peakFootprintBytes)"
        + " logicalGPU=\(memory.logicalGPUBytes)"
    )
  }

  func validate(against baseline: Self) throws(EnduranceLimit) {
    let mib: UInt64 = 1_048_576
    #if os(macOS)
      let growth = 64 * mib
      let extraThreads = 8
      guard wakeups != nil else { throw .wakeups }
    #else
      let growth = 96 * mib
      let extraThreads = 12
    #endif
    guard let cpuSeconds, cpuSeconds.isFinite, cpuSeconds >= 0 else { throw .cpu }
    guard let count = threads, let initial = baseline.threads, initial > 0, count > 0,
      count - initial <= extraThreads
    else { throw .threads }
    func exceeds(_ value: UInt64, _ initial: UInt64, _ limit: UInt64) -> Bool {
      value > initial && value - initial > limit
    }
    let base = baseline.memory
    guard memory.residentBytes > 0, !exceeds(memory.residentBytes, base.residentBytes, growth)
    else { throw .rss }
    guard memory.physFootprintBytes > 0,
      !exceeds(memory.physFootprintBytes, base.physFootprintBytes, growth)
    else { throw .footprint }
    if exceeds(memory.logicalGPUBytes, base.logicalGPUBytes, 8 * mib) { throw .logicalGPU }
  }
}

enum EnduranceLimit: Error, Equatable {
  case rss, footprint, logicalGPU, threads, cpu, wakeups, latency
}

struct EnduranceTotals {
  static let framesPerCycle = 4
  static let maxCyclesPerSecond = 4

  static func frameCap(for duration: Duration?) -> Int {
    guard let duration else { return 2 * framesPerCycle }
    let (wholeSeconds, attoseconds) = duration.components
    let seconds = max(0, Int(wholeSeconds) + (attoseconds > 0 ? 1 : 0))
    return seconds * maxCyclesPerSecond * framesPerCycle + framesPerCycle
  }

  let maxFrames: Int
  let timed: Bool
  var frames: [Double] = []
  var cycles = 0
  private var idleSeconds = 0.0
  private var cpuSeconds: Double? = 0
  private var interrupts: UInt64? = 0

  init(maxFrames: Int = EnduranceTotals.frameCap(for: .seconds(600)), timed: Bool = false) {
    self.maxFrames = max(0, maxFrames)
    self.timed = timed
    if self.maxFrames > 0 { frames.reserveCapacity(self.maxFrames) }
  }

  mutating func record(
    _ idle: EnduranceIdle, frameTimes: [Double]
  ) throws(EnduranceFailure) {
    try EnduranceIdle.checkElapsed(idle.elapsed, timed: timed)
    try check(
      frameTimes.count <= maxFrames - frames.count,
      "Frame sample count exceeded cap \(maxFrames)"
    )
    try check(
      frameTimes.allSatisfy { $0.isFinite && $0 >= 0 },
      "Invalid frame latency sample"
    )
    frames.append(contentsOf: frameTimes)
    idleSeconds += idle.elapsed
    cpuSeconds = cpuSeconds.flatMap { total in idle.cpuSeconds.map { total + $0 } }
    interrupts = interrupts.flatMap { total in idle.wakeups.map { total + $0 } }
    cycles += 1
  }

  var cpuPercent: Double? { cpuSeconds.map { $0 * 100 / idleSeconds } }
  var wakeRate: Double? { interrupts.map { Double($0) / idleSeconds } }
  var frameP95: Double? {
    guard !frames.isEmpty else { return nil }
    return frames.sorted()[(95 * frames.count - 1) / 100]
  }

  func validate() throws(EnduranceLimit) {
    try validate(frameP95: frameP95)
  }

  private func validate(frameP95: Double?) throws(EnduranceLimit) {
    #if os(macOS)
      let maxCPU = 5.0
      let maxFrame = 100.0
      guard let wakeRate, wakeRate <= 40 else { throw .wakeups }
    #else
      let maxCPU = 8.0
      let maxFrame = 200.0
    #endif
    guard let cpuPercent, cpuPercent <= maxCPU else { throw .cpu }
    guard let frameP95, frameP95 <= maxFrame else { throw .latency }
  }

  func finish(elapsed: Duration, timed: Bool) throws {
    try check(
      cycles >= 2 && frames.count == cycles * Self.framesPerCycle,
      "Expected at least two cycles with four frames each")
    let p95 = try unwrap(frameP95, "Missing p95 frame time")
    let cpuText = cpuPercent.map { String($0) } ?? "unavailable"
    let rateText = wakeRate.map { String($0) } ?? "unavailable"
    print(
      "endurance measuredSeconds=\(elapsed.millisecondsValue / 1_000) cycles=\(cycles)"
        + " samples=\(frames.count) frameP95ms=\(p95) idleCPUPercent=\(cpuText)"
        + " interruptWakesPerSecond=\(rateText)"
    )
    if timed { try validate(frameP95: p95) }
  }
}
