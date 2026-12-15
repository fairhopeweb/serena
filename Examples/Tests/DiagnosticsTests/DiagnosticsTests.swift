import Observation
import Serena
import SerenaPerf
import SerenaTesting
import Testing

@Observable
@AppActor
private final class Conversation {
  var tokens = 0
  var visible = true
}

private struct Feed: View {
  let conversations: [Conversation]

  var body: some View {
    VStack {
      ForEach(conversations.indices, id: \.self) { index in
        if conversations[index].visible {
          ObservedSubtree(id: "thread-\(index)") {
            Text("Tokens: \(conversations[index].tokens)").id("row-\(index)")
          }
        }
      }
    }
  }
}

@Suite("Consumer diagnostics")
struct DiagnosticsTests {
  @Test("A removed and remounted row keeps its evaluation history")
  @AppActor
  func remount() async throws {
    let row = Conversation()
    let session = try await HeadlessSession(width: 240, height: 160) {
      Feed(conversations: [row, Conversation()])
    }
    #expect(session.subtreeEvaluationCount(for: "thread-0") == 1)
    row.tokens += 1
    try await session.advance(by: .milliseconds(8))
    #expect(session.subtreeEvaluationCount(for: "thread-0") == 2)

    row.visible = false
    try await session.advance(by: .milliseconds(8))
    #expect(try await session.explainLayout(key: "row-0") == nil)
    #expect(session.subtreeEvaluationCount(for: "thread-0") == 2)

    row.visible = true
    try await session.advance(by: .milliseconds(8))
    #expect(try await session.explainLayout(key: "row-0") != nil)
    #expect(session.subtreeEvaluationCount(for: "thread-0") == 3)
    #expect(session.subtreeEvaluationCount(for: "thread-1") == 1)
  }

  @Test("Streaming in one conversation leaves sibling rows cached")
  @AppActor
  func streaming() async throws {
    let conversations = (0..<4).map { _ in Conversation() }
    let session = try await HeadlessSession(width: 240, height: 160) {
      Feed(conversations: conversations)
    }
    let baseline = conversations.indices.map { session.subtreeEvaluationCount(for: "thread-\($0)") }
    #expect(baseline == [1, 1, 1, 1])
    for token in 1...20 {
      conversations[1].tokens = token
      try await session.advance(by: .milliseconds(8))
      for index in conversations.indices {
        let count = session.subtreeEvaluationCount(for: "thread-\(index)")
        #expect(count - baseline[index] == (index == 1 ? token : 0))
      }
    }
    #expect(session.subtreeEvaluationCount(for: "unmounted") == 0)
  }
}

extension DiagnosticsTests {
  @Test("Public diagnostics can wrap a consumer measurement and gate paired costs")
  func measuring() async throws {
    var trace = ""
    let collect: (String) -> Void = { trace += $0 }
    let bytes = PerfSpan.measure("feed", jsonl: collect) {
      ProcessMetrics.residentBytes()
    }
    #expect(bytes > 0)
    #expect(trace.hasSuffix("\n"))
    #expect(ProcessMetrics.threadUserSeconds() >= 0)
    #expect(ProcessMetrics.threadSystemSeconds() >= 0)
    #expect(ProcessMetrics.physFootprintBytes() > 0)
    #expect(ProcessMetrics.peakFootprintBytes() > 0)
    let report = try await BenchmarkComparison.run(pairs: 6) { variant in
      ["cost": variant == .head ? 5 : 4]
    }
    #expect(report.hasRegression)
    #expect(report.metrics.first?.hodgesLehmann == 1)
  }
}
