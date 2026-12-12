import SerenaCore
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("AppStorage flush fencing")
struct AppStorageFlushMachineTests {
  @Test("Only the final callback of a burst can write, even if cancellation loses the race")
  func coalescing() {
    var machine = StateMachineRunner<AppStorageFlushMachine>(initialState: .clean)
    var timers: [Attempt] = []
    for _ in 1...50 {
      let effects = machine.send(.changed(debounced: true))
      let attempt = machine.attempts.current
      #expect(effects == .one(.schedule(attempt)))
      timers.append(attempt)
    }
    let active = timers.removeLast()
    for stale in timers.reversed() {
      #expect(machine.send(.flush(timer: stale)) == .none)
    }
    #expect(machine.state == .scheduled(active))
    let effects = machine.send(.flush(timer: active))
    let write = machine.attempts.current
    #expect(effects == .one(.write(write)))
    #expect(machine.send(.flush(timer: active)) == .none)
    machine.send(.finished(write, persisted: true))
    #expect(machine.state == .clean)
    #expect(machine.send(.flush(timer: active)) == .none)
  }

  @Test("A save during I/O survives either outcome of the prior write", arguments: [true, false])
  func concurrentMutation(persisted: Bool) {
    var machine = StateMachineRunner<AppStorageFlushMachine>(initialState: .clean)
    machine.send(.changed(debounced: true))
    let timer = machine.attempts.current
    machine.send(.flush(timer: nil))
    let write = machine.attempts.current
    #expect(machine.state == .writing(write))
    machine.send(.changed(debounced: true))
    let next = machine.attempts.current
    machine.send(.finished(write, persisted: persisted))
    #expect(machine.send(.flush(timer: timer)) == .none)
    #expect(machine.state == .scheduled(next))
    #expect(machine.send(.flush(timer: next)) != .none)
  }

  @Test("A failed forced flush disarms the timer but leaves an explicit retry available")
  func retry() {
    var machine = StateMachineRunner<AppStorageFlushMachine>(initialState: .clean)
    machine.send(.changed(debounced: true))
    let timer = machine.attempts.current
    machine.send(.flush(timer: nil))
    let write = machine.attempts.current
    machine.send(.finished(write, persisted: false))
    #expect(machine.state == .dirty)
    #expect(machine.send(.flush(timer: timer)) == .none)
    machine.send(.flush(timer: nil))
    let retry = machine.attempts.current
    machine.send(.finished(write, persisted: true))
    #expect(machine.state == .writing(retry))
    machine.send(.finished(retry, persisted: true))
    #expect(machine.state == .clean)
    #expect(machine.send(.flush(timer: nil)) == .none)
  }

  @Test("Manual flush coalesces saves, and a task-local environment does not delay teardown")
  func flushAndRelease() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    weak var reference: FileAppStorageProvider?
    do {
      let provider = FileAppStorageProvider(filePath: file.path, debounceMs: 60_000)
      reference = provider
      for value in UInt8(1)...50 { try provider.saveRaw([value], forKey: "value") }
      #expect(provider.diskFlushCount == 0)
      try provider.flush()
      try provider.flush()
      #expect(provider.diskFlushCount == 1)
      #expect(!provider.hasPendingWrites)
      #expect(FileAppStorageProvider(filePath: file.path).loadRaw(forKey: "value") == [50])
      try provider.removeAll()
      var env = EnvironmentValues()
      env.appStorageProvider = provider
      try env.withCurrent { try provider.saveRaw([51], forKey: "latest") }
      #expect(provider.hasPendingWrites)
    }
    #expect(reference == nil)
    let reader = FileAppStorageProvider(filePath: file.path)
    #expect(reader.allKeys == ["latest"])
    #expect(reader.loadRaw(forKey: "latest") == [51])
  }
}
