import SerenaCore
import Testing

@testable import SerenaMetal

@Suite("Metal archive pending publication lifecycle")
struct MetalArchiveFlushTests {
  @Test("Timer coalescing and synchronous flush fence superseded callbacks")
  func coalescing() {
    var flush = StateMachineRunner<MetalArchiveFlushMachine>(initialState: .clean)
    let first = Attempt(rawValue: 1)
    let second = Attempt(rawValue: 2)
    let schedule = flush.send(.missedPipeline)
    #expect(schedule == .one(.schedule(first)))
    let duplicate = flush.send(.missedPipeline)
    #expect(duplicate.isEmpty)
    let publish = flush.send(.flush(nil))
    #expect(publish == .one(.publish(first)))
    let duringRename = flush.send(.missedPipeline)
    #expect(duringRename == .one(.schedule(second)))
    flush.send(.finished(first, persisted: true))
    let stale = flush.send(.flush(first))
    #expect(stale.isEmpty)
    #expect(flush.state == .scheduled(second))
    let secondPublish = flush.send(.flush(second))
    #expect(secondPublish == .one(.publish(second)))
    flush.send(.finished(first, persisted: false))
    #expect(flush.state == .publishing(second))
    flush.send(.finished(second, persisted: true))
    #expect(flush.state == .clean)
  }

  @Test("A failed rename stays dirty for explicit retry without a busy loop")
  func failedRename() {
    var flush = StateMachineRunner<MetalArchiveFlushMachine>(initialState: .clean)
    flush.send(.missedPipeline)
    let attempt = flush.attempts.current
    flush.send(.flush(attempt))
    flush.send(.finished(attempt, persisted: false))
    #expect(flush.state == .dirty)
    let stale = flush.send(.flush(attempt))
    #expect(stale.isEmpty)
    let retry = flush.send(.flush(nil))
    #expect(retry == .one(.publish(Attempt(rawValue: 2))))
    flush.send(.finished(flush.attempts.current, persisted: true))
    let empty = flush.send(.flush(nil))
    #expect(empty.isEmpty)
    #expect(flush.state == .clean)
  }
}
