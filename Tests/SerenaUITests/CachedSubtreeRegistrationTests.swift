import Observation
import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

private enum RowOrder: PreferenceKey {
  static let defaultValue: [String] = []

  static func reduce(value: inout [String], nextValue: () -> [String]) {
    value.append(contentsOf: nextValue())
  }
}

@AppActor
private final class RegistrationLog {
  var orders: [[String]] = []
  var rowPreferences: [[String]] = []
  var appeared: [String] = []
  var disappeared: [String] = []
  var positions: [String: [Float]] = [:]
  var routes: [String] = []
  var presses: [String] = []
  var dismissals = 0
}

@AppActor
@Observable
private final class RegistrationModel {
  let log = RegistrationLog()
  var rows = ["a", "b"]
  var outerTick = 0
  var showSheet = true
  var showPortal = true
  var showTrack = true
  var firstTitle = "A"
  var secondTitle = "B"
}

private struct StatefulTrack: View {
  @State private var count = 0

  var body: some View {
    VStack {
      Button("Count \(count)") { count += 1 }
        .id("increment")
        .accessibilityLabel("Count \(count)")
      KeyframeAnimator(initialValue: 0.0, repeating: true) { x in
        Color.blue.frame(width: 20, height: 20).offset(x: Float(x), y: 0).id("marker")
      } keyframes: { _ in
        KeyframeTrack(\.self) { LinearKeyframe(100.0, duration: 0.4) }
      }
    }
    .id("animated-counter")
    .accessibilityLabel("Animated counter")
  }
}

private struct RegistrationRow: View {
  let row: String
  let log: RegistrationLog
  @FocusState private var focused: Bool

  var body: some View {
    Button("Row \(row)") { log.presses.append(row) }
      .frame(width: 120, height: 40)
      .id("button-\(row)")
      .accessibilityLabel("Row \(row)")
      .focused($focused)
      .onGeometryChange(for: Float.self, of: { $0.frame(in: .global).y }) { _, y in
        log.positions[row, default: []].append(y)
      }
      .onAppear { log.appeared.append(row) }
      .onDisappear { log.disappeared.append(row) }
      .preference(key: RowOrder.self, value: [row])
      .onPreferenceChange(RowOrder.self) { log.rowPreferences.append($0) }
      .onOpenURL { _ -> OpenURLAction.Result in
        log.routes.append(row)
        return .systemAction
      }
      .coordinateSpace(name: row).id("space-\(row)")
      .coordinateSpace(name: "shared").id("shared-\(row)")
  }
}

private struct RegistrationRoot: View {
  let model: RegistrationModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(model.rows, id: \.self) { row in
        VStack(spacing: 0) {
          ObservedSubtree(id: "outer-\(row)") {
            VStack(spacing: 0) {
              ObservedSubtree(id: "inner-\(row)") {
                RegistrationRow(row: row, log: model.log)
              }
              if row == "a" {
                Text("\(model.outerTick)").frame(height: 10)
              }
            }
          }
        }
      }
    }
    .onPreferenceChange(RowOrder.self) { model.log.orders.append($0) }
    .id("rows")
    .accessibilityLabel("Rows")
  }
}

private struct MatchedRoot: View {
  let model: RegistrationModel
  @Namespace private var namespace

  var body: some View {
    VStack {
      ForEach(model.rows, id: \.self) { row in
        ObservedSubtree(id: row) {
          Color.red.matchedGeometryEffect(id: "source", in: namespace)
        }
      }
      Color.blue.matchedGeometryEffect(id: "source", in: namespace)
    }
  }
}

private struct TransferredSourceRoot: View {
  let model: RegistrationModel
  @Namespace private var namespace

  var body: some View {
    VStack {
      ForEach(model.rows, id: \.self) { row in
        ObservedSubtree(id: "parent-\(row)") {
          ObservedSubtree(id: "transferred") {
            ObservedSubtree(id: "deep-title") {
              Text(row == "a" ? model.firstTitle : model.secondTitle).id("title-\(row)")
            }
          }
          .matchedGeometryEffect(id: "source", in: namespace)
        }
      }
    }
  }
}

private struct PortalRoot: View {
  @Bindable var model: RegistrationModel

  var body: some View {
    VStack {
      if model.showPortal {
        ObservedSubtree(id: "portal") {
          ObservedSubtree(id: "nested-portal") {
            Text("Present")
              .sheet(
                isPresented: $model.showSheet, onDismiss: { model.log.dismissals += 1 }
              ) {
                Button("Save") { model.log.presses.append("save") }
                  .id("save")
                  .accessibilityLabel("Save")
                  .coordinateSpace(name: "portal").id("portal-space")
              }
          }
        }
      }
    }
    .id("presentation-root")
    .accessibilityLabel("Presentation")
  }
}

@Suite("Cached subtree registrations")
struct CachedSubtreeRegistrationTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Nested and sibling hits publish once in current order, and prune removed rows")
  @AppActor
  func orderedRegistrations() async throws {
    let model = RegistrationModel()
    let log = model.log
    let host = await SerenaAppHost.start(root: RegistrationRoot(model: model))
    await host.commit()
    try verifyRows(host, model)
    #expect(log.appeared.sorted() == ["a", "b"])
    #expect(log.rowPreferences == [["a"], ["b"]])
    let firstPositions = log.positions
    let a = try #require(host.semanticTree.node(forKey: "button-a"))

    model.outerTick += 1
    await host.commit()
    try verifyRows(host, model)
    #expect(host.evaluationCount(forSubtree: "outer-a") == 2)
    #expect(host.evaluationCount(forSubtree: "inner-a") == 1)
    #expect(host.evaluationCount(forSubtree: "outer-b") == 1)
    #expect(host.semanticTree.node(forKey: "button-a") == a)
    #expect(log.positions == firstPositions)
    let inspection = host.evaluateAndLowerRoot(commitMode: false)
    #expect(inspection.coordinateSpaces == host.pointerArena.gestureHost.coordinateSpaceNodeIDs)
    #expect(inspection.openURLHandlers.count == 2)
    #expect(inspection.postCommitCallbacks.isEmpty)

    model.rows.reverse()
    await host.commit()
    try verifyRows(host, model)
    #expect(host.subtreeEvaluationCount == 5)
    #expect(log.orders == [["a", "b"], ["b", "a"]])
    #expect(log.positions["a"]?.count == 2 && log.positions["b"]?.count == 2)
    let reordered = host.semanticTree.node(forKey: "button-a")
    let reorderedPositions = log.positions
    host.invalidateAllSubtrees()
    await host.commit()
    try verifyRows(host, model)
    #expect(host.semanticTree.node(forKey: "button-a") == reordered)
    #expect(log.positions == reorderedPositions)
    #expect(log.rowPreferences == [["a"], ["b"]])
    #expect(log.appeared.count == 2 && log.disappeared.isEmpty)

    await host.commit()
    #expect(await host.invokeSemanticAction(.press, on: "button-a"))
    #expect(log.presses == ["a"])
    #expect(await host.invokeSemanticAction(.focus, on: "button-a"))
    await host.commit()
    #expect(host.focusedNodeID == a.id)
    model.rows = ["b"]
    await host.commit()
    try verifyRows(host, model)
    #expect(host.focusedNodeID != a.id)
    #expect(host.semanticTree.node(forKey: "button-a") == nil)
    let removedPress = await host.invokeSemanticAction(.press, on: "button-a")
    #expect(!removedPress)
    #expect(log.disappeared == ["a"])
    model.rows = []
    await host.commit()
    try verifyRows(host, model)
    #expect(log.orders == [["a", "b"], ["b", "a"], ["b"], []])
    #expect(log.disappeared == ["a", "b"])
    #expect(host.subtreeCache.entriesByPath.isEmpty)
    #expect(host.subtreeCache.tablesByToken.isEmpty)
    #expect(host.subtreeCache.tracker.activeSlotCount == 0)
  }

  @AppActor
  private func verifyRows(
    _ host: SerenaAppHost<RegistrationRoot>, _ model: RegistrationModel
  ) throws {
    let rows = model.rows
    let buttons = try rows.map { row in
      try #require(host.nodeID(forKey: "button-\(row)"))
    }
    let spaces = host.pointerArena.gestureHost.coordinateSpaceNodeIDs
    #expect(spaces.count == (rows.isEmpty ? 0 : rows.count + 1))
    for row in rows {
      let spaceID = try #require(host.nodeID(forKey: "space-\(row)"))
      #expect(spaces[.named(row)] == spaceID)
      #expect(host.semanticTree.node(forKey: "button-\(row)")?.label == "Row \(row)")
      #expect(model.log.positions[row]?.last == host.layoutRect(forKey: "button-\(row)")?.y)
    }
    if let last = rows.last {
      #expect(spaces[.named("shared")] == host.nodeID(forKey: "shared-\(last)"))
    }
    #expect(host.tables.orderedFocusRegistrations.map(\.nodeID) == buttons)
    #expect(host.geometry.orderedGeometryObservers.map(\.nodeID) == buttons)
    #expect(host.geometry.preferenceValuesByKey.count == rows.count + 1)
    #expect(model.log.orders.last == rows)
    model.log.routes.removeAll()
    #expect(host.dispatchOpenURL("https://serena.dev/test") == .systemAction)
    #expect(model.log.routes == rows)
  }

  @Test("A cached source reserves its matched identity before later fresh siblings")
  @AppActor
  func matchedSources() async throws {
    let model = RegistrationModel()
    let root = MatchedRoot(model: model)
    let host = await SerenaAppHost.start(root: root)
    func committedIDs() throws -> [SemanticNodeID] {
      let tree = host.semanticTree
      return try #require(tree.node(for: tree.rootID)).children
    }
    await host.commit()
    let initial = try committedIDs()
    #expect(Set(initial).count == 3)
    let shared = try #require(initial.first)
    await host.commit()
    #expect(host.subtreeEvaluationCount == 2)
    #expect(try committedIDs() == initial)
    #expect(host.tables.cachedLiveNodeIDs.count == 4)

    model.rows.reverse()
    await host.commit()
    let reordered = try committedIDs()
    #expect(reordered.first == shared)
    #expect(reordered.dropFirst().first != initial.dropFirst().first)
    #expect(Set(reordered).count == 3)
    host.invalidateAllSubtrees()
    await host.commit()
    #expect(try committedIDs() == reordered)
    model.rows = ["a"]
    await host.commit()
    #expect(try committedIDs().first == shared)
  }

  @Test("Mutating a transferred matched source invalidates its current parent")
  @AppActor
  func transferredSource() async {
    let model = RegistrationModel()
    let host = await SerenaAppHost.start(root: TransferredSourceRoot(model: model))
    await host.commit()
    model.rows.reverse()
    await host.commit()
    await host.commit()
    #expect(host.semanticTree.node(forKey: "title-b")?.label == "B")
    #expect(host.semanticTree.node(forKey: "title-a")?.label == "A")
    let parentCount = host.evaluationCount(forSubtree: "parent-b")
    let otherCount = host.evaluationCount(forSubtree: "parent-a")
    model.secondTitle = "Changed"
    #expect(host.needsCommit)
    await host.commit()
    #expect(host.evaluationCount(forSubtree: "parent-b") == parentCount + 1)
    #expect(host.evaluationCount(forSubtree: "parent-a") == otherCount)
    #expect(host.semanticTree.node(forKey: "title-b")?.label == "Changed")
    #expect(!host.needsCommit)
  }

  @Test("Nested keyframe drivers have one owner and publish once per commit")
  @AppActor
  func keyframeDrivers() async throws {
    let model = RegistrationModel()
    let root = ObservedSubtree(id: "animation") {
      VStack {
        Text("\(model.outerTick)")
        if model.showTrack {
          ObservedSubtree(id: "group") {
            ObservedSubtree(id: "track") { StatefulTrack() }
          }
        }
      }
    }
    let host = await SerenaAppHost.start(root: root)
    await host.commit(at: 0)
    #expect(await host.invokeSemanticAction(.press, on: "increment"))
    await host.commit(at: 0)
    #expect(host.semanticTree.node(forKey: "increment")?.label == "Count 1")
    let evaluations = host.subtreeEvaluationCount
    model.outerTick += 1
    for _ in 0..<2 {
      await host.commit(at: 0)
      #expect(host.motionState.activeKeyframeDrivers.count == 1)
    }
    #expect(host.subtreeEvaluationCount == evaluations + 1)
    let invalidations = host.subtreeCache.tracker.totalInvalidations
    try await host.renderFrame(at: 0.2)
    let mid = try #require(await host.presentedNode(forKey: "marker"))
    #expect(abs(mid.offset.x - 50) < 1)
    #expect(host.subtreeCache.tracker.totalInvalidations == invalidations + 1)
    #expect(host.semanticTree.node(forKey: "increment")?.label == "Count 1")
    model.showTrack = false
    await host.commit(at: 0.2)
    await host.commit(at: 0.2)
    #expect(host.motionState.activeKeyframeDrivers.isEmpty)
    #expect(host.subtreeCache.viewStateStore.mountedPathCount == 0)
    #expect(host.subtreeCache.tracker.activeSlotCount == 1)
    #expect(host.nodeID(forKey: "increment") == nil)
    model.showTrack = true
    await host.commit(at: 0.3)
    #expect(host.semanticTree.node(forKey: "increment")?.label == "Count 0")
    #expect(host.motionState.activeKeyframeDrivers.count == 1)
    #expect(host.subtreeCache.tracker.activeSlotCount == 3)
  }

  @Test("Cached nested sheets keep one escape handler and dismiss only once on removal")
  @AppActor
  func portalRegistrations() async throws {
    let model = RegistrationModel()
    let host = await SerenaAppHost.start(root: PortalRoot(model: model))
    for _ in 0..<3 {
      await host.commit()
      #expect(host.activePresentationEscapeHandlers.count == 1)
      #expect(host.semanticTree.node(forKey: "save") != nil)
      let id = try #require(host.nodeID(forKey: "portal-space"))
      #expect(host.pointerArena.gestureHost.coordinateSpaceNodeIDs[.named("portal")] == id)
      #expect(model.log.dismissals == 0)
    }
    #expect(host.evaluationCount(forSubtree: "nested-portal") == 1)
    #expect(await host.invokeSemanticAction(.press, on: "save"))
    #expect(model.log.presses == ["save"])
    model.showSheet = false
    await host.commit()
    await host.commit()
    #expect(model.log.dismissals == 1)
    #expect(host.activePresentationEscapeHandlers.isEmpty)
    #expect(host.pointerArena.gestureHost.coordinateSpaceNodeIDs.isEmpty)
    model.showSheet = true
    await host.commit()
    await host.commit()
    #expect(host.activePresentationEscapeHandlers.count == 1)
    #expect(model.log.dismissals == 1)
    model.showPortal = false
    await host.commit()
    await host.commit()
    #expect(model.log.dismissals == 2)
    #expect(host.activePresentationEscapeHandlers.isEmpty)
    #expect(!host.dispatchEscapeToActivePresentation())
    #expect(host.semanticTree.node(forKey: "save") == nil)
    #expect(host.pointerArena.gestureHost.coordinateSpaceNodeIDs.isEmpty)
  }
}
