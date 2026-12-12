import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
struct EnduranceClose {
  let window: EnduranceWindow
  private let deadline: EnduranceDeadline

  init<Root: View>(_ window: EnduranceWindow, host: SerenaAppHost<Root>) async throws {
    self.window = window
    self.deadline = EnduranceDeadline(requested: .now)
    try await host.dispatch(.closeRequested)
    try #require(host.isCloseRequested)
  }

  func verifyReleased() async throws {
    while true {
      // Timestamp after observing all witnesses. A late snapshot cannot prove an on-time release.
      let released = window.released
      let result = deadline.observe(released: released, at: .now)
      if result == .released { return }
      try #require(result != .timedOut, "Window did not release within 2 s of the close request")
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

@Suite("Phase 59: offscreen desktop endurance", .timeLimit(.minutes(15)))
struct EnduranceTests {
  @Test("Repeated host activity settles and closed windows release their render resources")
  @AppActor
  func desktopEndurance() async throws {
    let seconds = SerenaConfiguration.string(forKey: "SERENA_ENDURANCE_SECONDS")
    let duration = try seconds.map { raw in
      let value = try #require(Int(raw))
      try #require((5...600).contains(value))
      return Duration.seconds(value)
    }
    let initial = MemoryRegistry.shared.snapshot().logicalGPUBytes
    let main = try await run(duration: duration)
    try await main.verifyReleased()
    let final = MemoryRegistry.shared.snapshot().logicalGPUBytes
    if duration != nil { try #require(final == initial) }
    print("endurance closed initialLogicalGPU=\(initial) finalLogicalGPU=\(final)")
  }

  @AppActor
  private func run(duration: Duration?) async throws -> EnduranceClose {
    let timed = duration != nil
    let preferGPU = timed || SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU")
    let fixture = try await EnduranceFixture(preferGPU: preferGPU)
    let host = fixture.editor.host
    let main = try await EnduranceWindow(host)
    let adapter = await host.pipeline.adapterInfo
    let warmup = timed ? 3 : 1
    print(
      "endurance scope=headless backend=\(adapter.backendKind) adapter=\(adapter.name)"
        + " scale=1,2 warmup=\(warmup) mainBuffers=\(main.bytes.buffers)"
        + " mainTextures=\(main.bytes.textures)"
    )
    var baseline: EnduranceIdle?
    for index in 1...warmup {
      let (idle, _) = try await cycle(fixture, main: main, timed: timed, preferGPU: preferGPU)
      idle.report("warmup=\(index)")
      baseline = idle
    }
    let reference = try #require(baseline)
    if timed { try reference.validate(against: reference) }
    var totals = EnduranceTotals()
    let start = ContinuousClock.now
    let deadline = duration.map { start + $0 }
    repeat {
      let (idle, frames) = try await cycle(fixture, main: main, timed: timed, preferGPU: preferGPU)
      totals.record(idle, frameTimes: frames)
      idle.report("cycle=\(totals.cycles) frameMs=\(frames)")
      if timed { try idle.validate(against: reference) }
    } while deadline.map { ContinuousClock.now < $0 } ?? (totals.cycles < 2)
    try totals.finish(elapsed: start.duration(to: .now), timed: timed)
    return try await EnduranceClose(main, host: host)
  }

  @AppActor
  private func cycle(
    _ fixture: EnduranceFixture, main: EnduranceWindow, timed: Bool, preferGPU: Bool
  ) async throws -> (EnduranceIdle, [Double]) {
    try Task.checkCancellation()
    let initialWakes = fixture.wakeCount.value
    try await fixture.desktopInput()
    try await fixture.reconnect()
    let frames = try await fixture.navigate()
    let close = try await fixture.preview(preferGPU: preferGPU)
    let preview = close.window
    try #require(preview.backend == main.backend)
    if let owner = main.owner { try #require(preview.owner != owner) }
    try await close.verifyReleased()
    print(
      "endurance previewBuffers=\(preview.bytes.buffers) previewTextures=\(preview.bytes.textures)"
    )
    let idle = try await EnduranceIdle(fixture, timed: timed, initialWakes: initialWakes)
    if let owner = main.owner { try #require(idle.memory.gpuOwners[owner] != nil) }
    return (idle, frames)
  }
}
