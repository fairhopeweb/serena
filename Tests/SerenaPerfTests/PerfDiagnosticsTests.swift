import SerenaCore
import SerenaPerf
import Synchronization
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension SerenaPerfTests {
  #if os(macOS) || os(Linux) || os(Windows)
    @Test("CPU counters advance on the busy thread independently of a blocked caller")
    func perThreadCPU() throws {
      let consumed = Mutex<Double>(0)
      let waitingStart = ProcessMetrics.threadCPUTime()
      let worker = try #require(
        NativeWorker(name: "cpu-probe") {
          let start = ProcessMetrics.threadCPUTime()
          let deadline = ContinuousClock.now.advanced(by: .seconds(3))
          var elapsed = 0.0
          repeat {
            let end = ProcessMetrics.threadCPUTime()
            elapsed = end.userSeconds - start.userSeconds + end.systemSeconds - start.systemSeconds
          } while elapsed < 0.05 && ContinuousClock.now < deadline
          consumed.withLock { $0 = elapsed }
        })
      worker.join()
      let user = ProcessMetrics.threadUserSeconds()
      let system = ProcessMetrics.threadSystemSeconds()
      #expect(user >= waitingStart.userSeconds)
      #expect(system >= waitingStart.systemSeconds)
      let waiting = user - waitingStart.userSeconds + system - waitingStart.systemSeconds
      let busy = consumed.withLock { $0 }
      #expect(busy >= 0.05)
      #expect(waiting < busy)
    }
  #endif

  @Test("Disabled spans perform only the operation and leave dynamic labels unevaluated")
  func disabled() {
    var labels = 0
    func label() -> String {
      labels += 1
      return "work"
    }
    let sink: (String) -> Void = { _ in Issue.record("sink") }
    let value = PerfSpan.measure(label(), enabled: false, jsonl: sink) { 42 }
    #expect(value == 42)
    #expect(labels == 0)
  }

  @Test("Nested and throwing spans emit one complete JSON line each in completion order")
  func jsonLines() throws {
    struct Record: Decodable {
      let name: String
      let durationMs: Double
      let startUnixSeconds: Double
      let threadUserSeconds: Double
      let threadSystemSeconds: Double
      let residentBytes: UInt64
    }
    struct ProbeError: Error {}
    var trace = ""
    let collect: (String) -> Void = { trace += $0 }
    let name = "outer\n\"quoted\""
    #expect(throws: ProbeError.self) {
      try PerfSpan.measure(name, jsonl: collect) {
        try PerfSpan.measure("inner", jsonl: collect) {
          throw ProbeError()
        }
      }
    }
    #expect(trace.hasSuffix("\n"))
    let records = try trace.split(separator: "\n").map {
      try JSONDecoder().decode(Record.self, from: Data($0.utf8))
    }
    try #require(records.map(\.name) == ["inner", name])
    #expect(records[1].durationMs >= records[0].durationMs)
    for record in records {
      #expect(record.startUnixSeconds > 0)
      #expect(record.durationMs >= 0)
      #expect(record.threadUserSeconds >= 0)
      #expect(record.threadSystemSeconds >= 0)
      #expect(record.residentBytes > 0)
    }
  }
}
