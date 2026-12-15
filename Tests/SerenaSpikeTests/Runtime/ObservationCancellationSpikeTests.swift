import Observation
import Synchronization
import Testing

@testable import SerenaUI

@Observable
private final class WatchedModel {
  var value = 0
}

@Suite("Swift Observation cancellation")
struct ObservationCancellationSpikeTests {
  @Test("A nested marker retires its enclosing watch without touching independent watches")
  func nestedCancellation() {
    let model = WatchedModel()
    let callbacks = Mutex<[String]>([])
    let root = LoweringObservation()
    var child: LoweringObservation? = LoweringObservation()
    let nextRoot = LoweringObservation()
    let nextChild = LoweringObservation()

    root.track {
      child?.track {
        _ = model.value
      } onChange: {
        callbacks.withLock { $0.append("child") }
      }
    } onChange: {
      callbacks.withLock { $0.append("root") }
    }
    nextRoot.track {
      nextChild.track {
        _ = model.value
      } onChange: {
        callbacks.withLock { $0.append("nextChild") }
      }
    } onChange: {
      callbacks.withLock { $0.append("nextRoot") }
    }

    // The enclosing access list inherits the child's private marker. Its cancellation must
    // retire both registrations while keeping the independently installed pair armed.
    withExtendedLifetime((root, nextRoot, nextChild)) {
      child = nil
      #expect(callbacks.withLock { $0.isEmpty })
      model.value = 1
      model.value = 2
      #expect(callbacks.withLock { $0.sorted() } == ["nextChild", "nextRoot"])
    }
  }
}
