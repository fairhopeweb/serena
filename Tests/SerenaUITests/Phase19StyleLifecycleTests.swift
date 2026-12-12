import Observation
import SerenaA11y
import SerenaCore
import SerenaEdit
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Synchronization
import Testing
@testable import SerenaUI

// MARK: - Helpers

private struct PathProbeA {}
private struct PathProbeB {}
private struct GenericPathProbe<T> {}

private struct ConstantDescIDAlpha: Hashable, CustomStringConvertible {
  let raw: Int
  var description: String { "shared-description" }
  func hash(into hasher: inout Hasher) { hasher.combine(raw) }
}

private struct ConstantDescIDBeta: Hashable, CustomStringConvertible {
  let raw: Int
  var description: String { "shared-description" }
  func hash(into hasher: inout Hasher) { hasher.combine(raw) }
}

private struct OverlayClearView<Content: View>: PrimitiveView, ViewLowerable {
  let content: Content
  let clearPatch: StylePatch

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodes = session.lowerView(content, path: path, overlayPatch: nil)
    var effective = clearPatch
    if let overlayPatch { effective.formMerge(with: overlayPatch) }
    let prov = SourceProvenance()
    return session.applyOverlayPatch(effective, to: nodes, path: path, fallbackProvenance: prov)
  }
}

@AppActor
@Observable
private final class LifecycleTestModel {
  var taskID = 1
  var showNode = true
  var attachA = true
  var shortID = 1
  var count = 10
  var tag = "a"
  var tick = 0
}

@AppActor
private final class LifecycleEventRecorder {
  var events: [String] = []
  var inFlight = 0
  var maxConcurrent = 0
  var cleanupGates: [Int: CheckedContinuation<Void, Never>] = [:]
  var startsA = 0
  var cancelsA = 0
  var startsB = 0
  var cancelsB = 0
  var shortRuns: [Int] = []
  var twoArgInitial: [(Int, Int)] = []
  var twoArg: [(Int, Int)] = []
  var oneArgInitial: [String] = []
}

private final class RetainedClosureToken: Sendable {}

private final class HitCounter: Sendable {
  private let storage = Mutex<Int>(0)
  var value: Int { storage.withLock { $0 } }
  func increment() { storage.withLock { $0 += 1 } }
}

private struct SerializedTaskView: View {
  let model: LifecycleTestModel
  let recorder: LifecycleEventRecorder

  var body: some View {
    VStack {
      if model.showNode {
        let capturedID = model.taskID
        Text("task:\(capturedID)")
          .id("serialized-task-node")
          .task(id: capturedID) {
            recorder.inFlight += 1
            recorder.maxConcurrent = max(recorder.maxConcurrent, recorder.inFlight)
            recorder.events.append("start:\(capturedID)")
            defer {
              recorder.events.append("end:\(capturedID)")
              recorder.inFlight -= 1
            }
            do {
              try await Task.sleep(for: .seconds(60))
            } catch {
              await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                recorder.cleanupGates[capturedID] = cont
              }
            }
          }
      }
    }
  }
}

private struct ConditionalTaskWrapper<Content: View>: PrimitiveView, ViewLowerable {
  let attach: Bool
  let fileID: StaticString
  let line: UInt
  let column: UInt
  let action: @AppActor () async -> Void
  let content: Content

  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard attach else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    return session.lowerView(
      content.task(fileID: fileID, line: line, column: column, action),
      path: path,
      overlayPatch: overlayPatch
    )
  }
}

private struct SiblingTaskView: View {
  let model: LifecycleTestModel
  let recorder: LifecycleEventRecorder

  var body: some View {
    VStack {
      Text("tick:\(model.tick)")
      ConditionalTaskWrapper(
        attach: model.attachA,
        fileID: #fileID,
        line: #line,
        column: #column,
        action: {
          recorder.startsA += 1
          do { try await Task.sleep(for: .seconds(60)) } catch { recorder.cancelsA += 1 }
        },
        content: Text("sibling-target").id("sibling-target")
      )
      .task {
        recorder.startsB += 1
        do { try await Task.sleep(for: .seconds(60)) } catch { recorder.cancelsB += 1 }
      }
    }
  }
}

private struct ShortTaskView: View {
  let model: LifecycleTestModel
  let recorder: LifecycleEventRecorder
  let tokenProvider: @AppActor () -> RetainedClosureToken?

  var body: some View {
    let id = model.shortID
    let token = tokenProvider()
    return VStack {
      Text("tick:\(model.tick)")
      Text("short:\(id)")
        .id("short-task-node")
        .task(id: id) {
          _ = token
          recorder.shortRuns.append(id)
        }
    }
  }
}

private struct OnChangeHostView: View {
  let model: LifecycleTestModel
  let recorder: LifecycleEventRecorder

  var body: some View {
    VStack {
      Text("tick:\(model.tick)")
      if model.showNode {
        Text("c:\(model.count)")
          .id("onchange-node")
          .onChange(of: model.count, initial: true) { oldVal, newVal in
            recorder.twoArgInitial.append((oldVal, newVal))
          }
          .onChange(of: model.count) { oldVal, newVal in
            recorder.twoArg.append((oldVal, newVal))
          }
          .onChange(of: model.tag, initial: true) { newTag in
            recorder.oneArgInitial.append(newTag)
          }
      }
    }
  }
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

// MARK: - Test Suite

@Suite("Phase 19 Wave 1 Slice 2: StylePatch, StructuralPath, Lifecycle, & Controllers")
struct Phase19StyleLifecycleTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("StylePatchFields > 64 bits set and clear extra fields cleanly across merge and overlay")
  @AppActor
  func stylePatchFieldsWideningAndClearing() async throws {
    let highFields: StylePatchFields = [
      .layoutPriority, .onPointer, .onKeyDown, .onIncrement, .onDecrement,
    ]
    #expect(!highFields.isEmpty && highFields.low == 0 && highFields.high != 0)
    #expect(highFields.contains(.layoutPriority) && highFields.contains(.onPointer))
    #expect(highFields.contains(.onKeyDown) && highFields.contains(.onIncrement))
    #expect(highFields.contains(.onDecrement))
    #expect(highFields.isDisjoint(with: [.width, .background, .canvasPrimitives]))
    let subset: StylePatchFields = [.layoutPriority, .onKeyDown, .onIncrement]
    #expect(highFields.subtracting([.onPointer, .onDecrement]) == subset)

    var pointerHits = 0
    var keyHits = 0
    var incHits = 0
    var decHits = 0
    var base = StylePatch(
      onPointer: { _, _ in pointerHits += 1 },
      onKeyDown: { _ in
        keyHits += 1
        return true
      },
      onIncrement: { incHits += 1 },
      onDecrement: { decHits += 1 },
      layoutPriority: 4.0
    )
    #expect(base.assigned == highFields)
    base.formMerge(with: StylePatch())
    #expect(base.layoutPriority == 4.0 && base.onPointer != nil && base.onKeyDown != nil)
    #expect(base.onIncrement != nil && base.onDecrement != nil)
    var clearPatch = StylePatch()
    clearPatch.layoutPriority = nil
    clearPatch.onPointer = nil
    clearPatch.onKeyDown = nil
    clearPatch.onIncrement = nil
    clearPatch.onDecrement = nil
    #expect(clearPatch.assigned == highFields)
    base.formMerge(with: clearPatch)
    #expect(base.layoutPriority == nil && base.onPointer == nil && base.onKeyDown == nil)
    #expect(base.onIncrement == nil && base.onDecrement == nil)
    let inner = Box()
      .id("cleared-box")
      .frame(width: 80, height: 40)
      .focusable(true)
      .onPointerEvent { _, _ in pointerHits += 1 }
      .onKeyDown { _ in
        keyHits += 1
        return true
      }
      .onSemanticAdjust(onIncrement: { incHits += 1 }, onDecrement: { decHits += 1 })
    let host = await SerenaAppHost.start(
      root: OverlayClearView(content: inner, clearPatch: clearPatch),
      width: 160,
      height: 80
    )
    _ = await host.commit(at: 0.0)
    let node = try #require(host.semanticTree.node(forKey: "cleared-box"))
    #expect(!node.supportedActions.contains(.increment))
    #expect(!node.supportedActions.contains(.decrement))
    let incFired = await host.invokeSemanticAction(.increment, on: "cleared-box")
    let decFired = await host.invokeSemanticAction(.decrement, on: "cleared-box")
    #expect(!incFired && !decFired && incHits == 0 && decHits == 0)
    #expect(pointerHits == 0 && keyHits == 0)
  }

  @Test("StylePatch unique-ref formMerge and consuming merged avoid copying while preserving CoW")
  @AppActor
  func stylePatchUniqueRefMergeAvoidsCopying() {
    var overlay = StylePatch()
    overlay.layout.height = .points(48)
    overlay.assigned.insert(.height)
    overlay.layoutPriority = 2.0
    var patch = StylePatch()
    patch.layout.width = .points(100)
    patch.assigned.insert(.width)
    let originalID = patch.storageIdentity
    patch.formMerge(with: overlay)
    #expect(patch.storageIdentity == originalID && patch.layoutPriority == 2.0)
    #expect(patch.layout.width == .points(100) && patch.layout.height == .points(48))
    var unique = StylePatch()
    unique.layout.width = .points(64)
    unique.assigned.insert(.width)
    let uniqueID = unique.storageIdentity
    let consumed = (consume unique).merged(with: overlay)
    #expect(consumed.storageIdentity == uniqueID)
    #expect(consumed.layout.width == .points(64) && consumed.layout.height == .points(48))
    var shared = StylePatch()
    shared.layout.width = .points(120)
    shared.assigned.insert(.width)
    let alias = shared
    let sharedID = shared.storageIdentity
    shared.formMerge(with: overlay)
    #expect(shared.storageIdentity != sharedID && alias.storageIdentity == sharedID)
    #expect(alias.layout.height == .auto && alias.layoutPriority == nil)
    #expect(shared.layout.height == .points(48) && shared.layoutPriority == 2.0)
  }

  @Test("StructuralPath produces distinct deterministic hashes for types and custom Hashable IDs")
  func structuralPathTypeAndHashableUniqueness() {
    let root = StructuralPath.root
    let typeA = root.child(type: PathProbeA.self)
    let typeB = root.child(type: PathProbeB.self)
    let genericInt = root.child(type: GenericPathProbe<Int>.self)
    let genericStr = root.child(type: GenericPathProbe<String>.self)
    #expect(typeA == root.child(type: PathProbeA.self))
    #expect(Set([typeA, typeB, genericInt, genericStr]).count == 4)
    let alpha1 = root.child(id: ConstantDescIDAlpha(raw: 1))
    let alpha2 = root.child(id: ConstantDescIDAlpha(raw: 2))
    let beta1 = root.child(id: ConstantDescIDBeta(raw: 1))
    #expect(alpha1 == root.child(id: ConstantDescIDAlpha(raw: 1)))
    #expect(Set([alpha1, alpha2, beta1]).count == 3)
    let str42 = root.child(id: "42")
    let int42 = root.child(id: 42)
    let uint42 = root.child(id: UInt64(42))
    let struct42 = root.child(id: ConstantDescIDAlpha(raw: 42))
    #expect(Set([str42, int42, uint42, struct42]).count == 4)
    let anyAlpha1 = root.child(id: AnyHashable(ConstantDescIDAlpha(raw: 1)))
    let anyBeta1 = root.child(id: AnyHashable(ConstantDescIDBeta(raw: 1)))
    #expect(anyAlpha1 == alpha1 && anyBeta1 == beta1 && anyAlpha1 != anyBeta1)
  }

  @Test(".task(id:) serializes restarts so slow-cancelling prior tasks exit before successors")
  @AppActor
  func serializedTaskRestartsNeverInterleave() async {
    let model = LifecycleTestModel()
    let recorder = LifecycleEventRecorder()
    let host = await SerenaAppHost.start(
      root: SerializedTaskView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    await Self.waitUntil { recorder.events == ["start:1"] }
    #expect(recorder.maxConcurrent == 1)
    model.taskID = 2
    _ = await host.commit(at: 0.016)
    await Self.waitUntil { recorder.cleanupGates[1] != nil }
    for _ in 0..<8 { await Task.yield() }
    #expect(recorder.events == ["start:1"])
    recorder.cleanupGates.removeValue(forKey: 1)?.resume()
    await Self.waitUntil { recorder.events == ["start:1", "end:1", "start:2"] }
    #expect(recorder.maxConcurrent == 1)
    model.taskID = 3
    _ = await host.commit(at: 0.032)
    await Self.waitUntil { recorder.cleanupGates[2] != nil }
    model.taskID = 4
    _ = await host.commit(at: 0.048)
    recorder.cleanupGates.removeValue(forKey: 2)?.resume()
    await Self.waitUntil { recorder.events.last == "start:4" }
    #expect(recorder.events == ["start:1", "end:1", "start:2", "end:2", "start:4"])
    #expect(recorder.maxConcurrent == 1)
    host.cancelAllLifecycleTasks()
    await Self.waitUntil { recorder.cleanupGates[4] != nil }
    recorder.cleanupGates.removeValue(forKey: 4)?.resume()
    await Self.waitUntil { recorder.events.last == "end:4" }
  }

  @Test("Stable task keys keep sibling tasks alive and completed tasks prune handles & closures")
  @AppActor
  func stableTaskKeysAndCompletionPruning() async {
    let model = LifecycleTestModel()
    let recorder = LifecycleEventRecorder()
    let siblingHost = await SerenaAppHost.start(
      root: SiblingTaskView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await siblingHost.commit(at: 0.0)
    await Self.waitUntil { recorder.startsA == 1 && recorder.startsB == 1 }
    #expect(siblingHost.activeLifecycleTaskCount == 2)
    model.attachA = false
    _ = await siblingHost.commit(at: 0.016)
    await Self.waitUntil { recorder.cancelsA == 1 }
    #expect(recorder.startsB == 1 && recorder.cancelsB == 0)
    #expect(siblingHost.activeLifecycleTaskCount == 1)
    model.attachA = true
    _ = await siblingHost.commit(at: 0.032)
    await Self.waitUntil { recorder.startsA == 2 }
    #expect(recorder.startsB == 1 && recorder.cancelsB == 0)
    #expect(siblingHost.activeLifecycleTaskCount == 2)
    siblingHost.cancelAllLifecycleTasks()

    var strongToken: RetainedClosureToken? = RetainedClosureToken()
    weak let weakToken = strongToken
    let shortHost = await SerenaAppHost.start(
      root: ShortTaskView(model: model, recorder: recorder) {
        defer { strongToken = nil }
        return strongToken
      },
      width: 240,
      height: 120
    )
    _ = await shortHost.commit(at: 0.0)
    await Self.waitUntil {
      recorder.shortRuns == [1] && shortHost.activeLifecycleTaskCount == 0 && weakToken == nil
    }
    #expect(shortHost.activeLifecycleTaskCount == 0 && weakToken == nil)
    model.tick += 1
    _ = await shortHost.commit(at: 0.016)
    for _ in 0..<8 { await Task.yield() }
    #expect(recorder.shortRuns == [1] && shortHost.activeLifecycleTaskCount == 0)
    model.shortID = 2
    _ = await shortHost.commit(at: 0.032)
    await Self.waitUntil {
      recorder.shortRuns == [1, 2] && shortHost.activeLifecycleTaskCount == 0
    }
    #expect(shortHost.activeLifecycleTaskCount == 0)
  }

  @Test(".onChange(of:initial:_:) fires on mount when initial, deduplicates, and cleans on unmount")
  @AppActor
  func onChangeInitialDedupAndUnmountCleanup() async {
    let model = LifecycleTestModel()
    let recorder = LifecycleEventRecorder()
    let host = await SerenaAppHost.start(
      root: OnChangeHostView(model: model, recorder: recorder),
      width: 240,
      height: 120
    )

    _ = await host.commit(at: 0.0)
    #expect(recorder.twoArgInitial.count == 1 && recorder.twoArgInitial[0] == (10, 10))
    #expect(recorder.twoArg.isEmpty && recorder.oneArgInitial == ["a"])
    model.tick += 1
    _ = await host.commit(at: 0.016)
    #expect(recorder.twoArgInitial.count == 1 && recorder.twoArg.isEmpty)
    #expect(recorder.oneArgInitial == ["a"])
    model.count = 20
    _ = await host.commit(at: 0.032)
    #expect(recorder.twoArgInitial.count == 2 && recorder.twoArgInitial[1] == (10, 20))
    #expect(recorder.twoArg.count == 1 && recorder.twoArg[0] == (10, 20))
    #expect(recorder.oneArgInitial == ["a"])
    model.showNode = false
    _ = await host.commit(at: 0.048)
    #expect(recorder.twoArgInitial.count == 2 && recorder.twoArg.count == 1)
    model.showNode = true
    _ = await host.commit(at: 0.064)
    #expect(recorder.twoArgInitial.count == 3 && recorder.twoArgInitial[2] == (20, 20))
    #expect(recorder.twoArg.count == 1 && recorder.oneArgInitial == ["a", "a"])
    model.tag = "b"
    _ = await host.commit(at: 0.080)
    #expect(recorder.oneArgInitial == ["a", "a", "b"])
  }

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

  @AppActor
  private static func waitUntil(condition: @AppActor () -> Bool) async {
    for _ in 0..<250 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(2))
    }
  }
}
