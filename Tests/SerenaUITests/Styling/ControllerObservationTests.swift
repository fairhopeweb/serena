import Observation
import SerenaCore
import SerenaEdit
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

private final class HitCounter: Sendable {
  private let storage = Mutex<Int>(0)
  var value: Int { storage.withLock { $0 } }
  func increment() { storage.withLock { $0 += 1 } }
}

private struct TextOnlySubtreeView: View {
  let controller: TextFieldController

  var body: some View {
    VStack {
      ObservedSubtree(id: "text-only") { Text(controller.text).id("text-readout") }
      TextField("Input", controller: controller).id("input-field")
    }
  }
}

extension StyleLifecycleTests {
  @Test("ListController fires @Observable exactly once per clamped write with sanitized value")
  @AppActor
  func listControllerSingleNotificationOnClampedWrites() {
    let list = ListController(count: 50, estimatedRowHeight: 30, viewportExtent: 180, overscan: 4)
    func recordKinds(_ read: () -> Void, write: () -> Void) -> [ObservationTracking.Event.Kind] {
      let events = Mutex<[ObservationTracking.Event.Kind]>([])
      withObservationTracking(options: [.willSet, .didSet]) {
        read()
      } onChange: { event in
        events.withLock { $0.append(event.kind) }
      }
      write()
      return events.withLock { $0 }
    }
    let negExtent = recordKinds({ _ = list.viewportExtent }, write: { list.viewportExtent = -50.0 })
    #expect(list.viewportExtent == 0.0 && negExtent == [.willSet, .didSet])
    let nanExtent = recordKinds({ _ = list.viewportExtent }, write: { list.viewportExtent = .nan })
    #expect(list.viewportExtent == 0.0 && nanExtent == [.willSet, .didSet])
    let negOverscan = recordKinds({ _ = list.overscan }, write: { list.overscan = -3 })
    #expect(list.overscan == 0 && negOverscan == [.willSet, .didSet])
  }

  @Test("TextFieldController caret/selection moves do not invalidate text or undo observers")
  @AppActor
  func textFieldControllerIsolatesCaretObservation() async {
    let field = TextFieldController(text: "Hello World")
    let textHits = HitCounter()
    let undoHits = HitCounter()
    let redoHits = HitCounter()
    let selectionHits = HitCounter()
    func track(_ read: () -> Void, hits: HitCounter) {
      withObservationTracking {
        read()
      } onChange: {
        hits.increment()
      }
    }
    track({ _ = field.text }, hits: textHits)
    track({ _ = field.canUndo }, hits: undoHits)
    track({ _ = field.canRedo }, hits: redoHits)
    track({ _ = field.selection }, hits: selectionHits)
    field.apply(.moveLeft(extend: false))
    field.apply(.selectAll)
    field.edit.setCaret(5)
    #expect(textHits.value == 0 && undoHits.value == 0)
    #expect(redoHits.value == 0 && selectionHits.value == 1)
    field.apply(.insertText("!"))
    #expect(textHits.value == 1 && undoHits.value == 1 && redoHits.value == 0)
    track({ _ = field.text }, hits: textHits)
    track({ _ = field.canUndo }, hits: undoHits)
    field.apply(.undo)
    #expect(textHits.value == 2 && undoHits.value == 2 && redoHits.value == 1)
    let host = await SerenaAppHost.start(
      root: TextOnlySubtreeView(controller: field),
      width: 300,
      height: 120
    )
    _ = await host.commit(at: 0.0)
    #expect(host.evaluationCount(forSubtree: "text-only") == 1)
    field.edit.setCaret(0)
    field.apply(.moveRight(extend: false))
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "text-only") == 1)
    field.apply(.insertText("X"))
    _ = await host.commit(at: 0.032)
    #expect(host.evaluationCount(forSubtree: "text-only") == 2)
  }
}
