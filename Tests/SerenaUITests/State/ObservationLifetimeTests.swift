import Observation
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

/// Observation retains the subscript argument as part of each registered key path.
/// The model keeps only weak references, so stale registrations are directly observable.
@AppActor
private final class ObservationProbe: Observable {
  private final class Key: Hashable, Sendable {
    static func == (lhs: Key, rhs: Key) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }

  private struct Reference {
    weak var key: Key?
  }

  private let registrar = ObservationRegistrar()
  private var references: [Reference] = []
  var liveKeys: Int { references.count { $0.key != nil } }

  var value: String {
    let key = Key()
    references.append(Reference(key: key))
    return self[key]
  }

  private subscript(key: Key) -> String {
    registrar.access(self, keyPath: \.[key])
    return "Stable"
  }
}

private struct ProbeRoot: View {
  let root: ObservationProbe
  let child: ObservationProbe?

  var body: some View {
    VStack {
      Text(root.value)
      if let child {
        ObservedSubtree(id: "child") { Text(child.value) }
      }
    }
  }
}

private final class Counter: Observable, Sendable {
  private let registrar = ObservationRegistrar()
  private let storage = Mutex(0)
  var value: Int {
    get {
      registrar.access(self, keyPath: \.value)
      return storage.withLock { $0 }
    }
    set {
      registrar.withMutation(of: self, keyPath: \.value) {
        storage.withLock { $0 = newValue }
      }
    }
  }
}

private struct CounterRoot: View {
  let counter: Counter
  var body: some View { Text("\(counter.value)").id("value") }
}

@AppActor
private final class MutatingRead {
  let counter = Counter()
  var shouldWrite = false

  func read() -> String {
    let current = counter.value
    if shouldWrite {
      shouldWrite = false
      counter.value = current + 1
    }
    return "\(current)"
  }
}

private struct MutatingLabel: View {
  let source: MutatingRead
  let key: String

  var body: some View { Text(source.read()).id(key) }
}

@Suite("Observation lifetime during view lowering")
struct ObservationLifetimeTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Repeated rebuilds, cache hits, unmount and host release retire untriggered watches")
  @AppActor
  func releaseUntriggeredWatches() async {
    let root = ObservationProbe()
    let child = ObservationProbe()
    do {
      let host = await SerenaAppHost.start(root: ProbeRoot(root: root, child: child))
      for _ in 0..<64 {
        host.invalidateAllSubtrees()
        await host.commit()
      }
      #expect(host.evaluationCount(forSubtree: "child") == 64)
      #expect(!host.needsCommit)
      #expect(root.liveKeys == 1)
      #expect(child.liveKeys == 1)

      await host.commit()
      #expect(host.evaluationCount(forSubtree: "child") == 64)
      #expect(root.liveKeys == 1)
      #expect(child.liveKeys == 1)

      host.root = ProbeRoot(root: root, child: nil)
      await host.commit()
      #expect(child.liveKeys == 0)
      #expect(!host.needsCommit)
      host.root = ProbeRoot(root: root, child: child)
      await host.commit()
      #expect(child.liveKeys == 1)
    }
    #expect(root.liveKeys == 0)
    #expect(child.liveKeys == 0)
  }

  @Test("Only the current root wakes once, after the write, even for a reentrant mutation")
  @AppActor
  func rootReplacementAndReentrancy() async {
    let first = Counter()
    let second = Counter()
    let host = await SerenaAppHost.start(root: CounterRoot(counter: first))
    await host.commit()
    host.root = CounterRoot(counter: second)
    for _ in 0..<32 { await host.commit() }
    first.value = 1
    #expect(!host.needsCommit)

    let values = Mutex<[Int]>([])
    host.setOnWakeNeeded {
      let value = second.value
      values.withLock { $0.append(value) }
      if value == 1 { second.value = 2 }
    }
    second.value = 1
    #expect(host.needsCommit)
    #expect(values.withLock { $0 } == [1])
    await host.commit()
    #expect(host.semanticTree.node(forKey: "value")?.label == "2")
    #expect(!host.needsCommit)
    second.value = 3
    #expect(values.withLock { $0 } == [1, 3])
  }

  @Test("A reentrant write delivers each nested watch at most once")
  @AppActor
  func nestedReentrancy() async {
    let counter = Counter()
    let host = await SerenaAppHost.start(
      root: ObservedSubtree(id: "child") { Text("\(counter.value)").id("value") }
    )
    await host.commit()
    let values = Mutex<[Int]>([])
    host.setOnWakeNeeded {
      let value = counter.value
      values.withLock { $0.append(value) }
      if value == 1 { counter.value = 2 }
    }
    counter.value = 1
    // Both root and child observed the read. The nested write can reach the second
    // observer before Swift dispatches its queued callback from the first write.
    #expect(values.withLock { $0 } == [1, 2])
    await host.commit()
    #expect(host.semanticTree.node(forKey: "value")?.label == "2")
    #expect(!host.needsCommit)
  }

  @Test("A write during forced lowering requests another evaluation", arguments: [true, false])
  @AppActor
  func mutationDuringRebuild(inChild: Bool) async {
    let root = MutatingRead()
    let child = MutatingRead()
    let host = await SerenaAppHost.start(
      root: VStack {
        ObservedSubtree(id: "child") { MutatingLabel(source: child, key: "child") }
        MutatingLabel(source: root, key: "root")
      }
    )
    await host.commit()
    let source = inChild ? child : root
    let key = inChild ? "child" : "root"
    source.shouldWrite = true
    host.invalidateAllSubtrees()
    await host.commit()
    #expect(source.counter.value == 1)
    #expect(host.semanticTree.node(forKey: key)?.label == "0")
    #expect(host.needsCommit)
    await host.commit()
    #expect(host.semanticTree.node(forKey: key)?.label == "1")
    #expect(!host.needsCommit)
  }
}
