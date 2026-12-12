import Observation
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
internal final class Phase25AnimModel {
  var valueFlag = false
  var unrelatedTick = 0
  var showPanel = true
  var numericValue = 1
  var heroOnRight = false
  var showFollower = true
}

internal struct Phase25ValueAnimationView: View {
  let model: Phase25AnimModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Color.blue
        .frame(width: model.valueFlag ? 140 : 60, height: 30)
        .id("val-anim-box")
        .animation(.easeInOut(duration: 0.3), value: model.valueFlag)

      if model.showPanel {
        Color.green
          .frame(width: 80, height: 30)
          .id("trans-panel")
          .transition(.asymmetric(insertion: .scale(scale: 0.5), removal: .opacity))
      }

      Text("\(model.numericValue)")
        .contentTransition(.numericText(countsDown: false))
        .id("numeric-text")

      Text("tick:\(model.unrelatedTick)")
        .id("unrelated-tick")
    }
    .padding(8)
  }
}

internal struct Phase25MatchedGeometryScene: View {
  let model: Phase25AnimModel
  @Namespace private var ns

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 20) {
        if !model.heroOnRight {
          Color.red
            .frame(width: 50, height: 24)
            .matchedGeometryEffect(id: "hero-pill", in: ns, isSource: true)
            .id("hero-node")
        } else {
          Spacer().frame(width: 50, height: 24)
          Color.red
            .frame(width: 90, height: 24)
            .matchedGeometryEffect(id: "hero-pill", in: ns, isSource: true)
            .id("hero-node")
        }
      }

      HStack(alignment: .top, spacing: 16) {
        Color.blue
          .frame(width: 72, height: 34)
          .matchedGeometryEffect(id: "card", in: ns, isSource: true)
          .id("mg-source")

        if model.showFollower {
          Color.yellow
            .matchedGeometryEffect(id: "card", in: ns, properties: .size, isSource: false)
            .id("mg-follower")
        }
      }
    }
    .padding(10)
  }
}

@AppActor
@Observable
internal final class Phase25GestureModel {
  var taps = 0
  var doubleTaps = 0
  var longPresses = 0
  var dragTranslation: SIMD2<Float> = .zero
  var dragNamedLocation: SIMD2<Float> = .zero
  var magnifyScale: Float = 1.0
  var magnifyEnded = false
  var rotateDegrees: Double = 0.0
  var rotateEnded = false
  var shortcutsFired: [String] = []
  var isDropTargetedHistory: [Bool] = []
  var droppedPayloads: [String] = []
  var droppedLocation: SIMD2<Float> = .zero
  var movedFrom: Int?
  var movedTo: Int?
  var swipeTriggered: [String] = []
  var textValue = "hi"
}

internal struct Phase25GesturesScene: View {
  let model: Phase25GestureModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        Color.red
          .frame(width: 48, height: 32)
          .gesture(TapGesture(count: 1).onEnded { _ in model.taps += 1 })
          .id("g-tap")

        Color.orange
          .frame(width: 48, height: 32)
          .gesture(TapGesture(count: 2).onEnded { _ in model.doubleTaps += 1 })
          .id("g-dbltap")

        Color.green
          .frame(width: 48, height: 32)
          .gesture(
            LongPressGesture(minimumDuration: 0.35, maximumDistance: 8)
              .onEnded { _ in model.longPresses += 1 }
          )
          .id("g-long")

        Color.blue
          .frame(width: 80, height: 32)
          .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("board"))
              .onChanged { val in
                model.dragTranslation = val.translation
                model.dragNamedLocation = val.location
              }
              .onEnded { val in
                model.dragTranslation = val.translation
              }
          )
          .id("g-drag")

        Color.purple
          .frame(width: 60, height: 32)
          .gesture(
            MagnifyGesture(minimumScaleDelta: 0.05)
              .onChanged { val in model.magnifyScale = val.magnification }
              .onEnded { val in
                model.magnifyScale = val.magnification
                model.magnifyEnded = true
              }
              .simultaneously(
                with: RotateGesture(minimumAngleDelta: .degrees(5))
                  .onChanged { val in model.rotateDegrees = val.rotation.degrees }
                  .onEnded { val in
                    model.rotateDegrees = val.rotation.degrees
                    model.rotateEnded = true
                  }
              )
          )
          .id("g-mag-rot")
      }
      .coordinateSpace(name: "board")

      HStack(alignment: .center, spacing: 8) {
        Button("Save") { model.shortcutsFired.append("save") }
          .keyboardShortcut("s", modifiers: .command)
          .id("sc-save")

        Button("Confirm") { model.shortcutsFired.append("confirm") }
          .keyboardShortcut(.return, modifiers: [])
          .id("sc-return")

        Button("Disabled") { model.shortcutsFired.append("disabled") }
          .disabled(true)
          .keyboardShortcut("d", modifiers: .command)
          .id("sc-disabled")

        TextField(
          "Input",
          text: Binding(get: { model.textValue }, set: { model.textValue = $0 })
        )
        .frame(width: 100, height: 28)
        .id("sc-field")
      }

      HStack(alignment: .center, spacing: 12) {
        Color.teal
          .frame(width: 60, height: 32)
          .draggable("payload-42")
          .id("dnd-source")

        Color.indigo
          .frame(width: 80, height: 32)
          .dropDestination(
            for: String.self,
            action: { items, loc in
              model.droppedPayloads = items
              model.droppedLocation = loc
              return true
            },
            isTargeted: { targeted in
              model.isDropTargetedHistory.append(targeted)
            }
          )
          .id("dnd-target")
      }
    }
    .padding(10)
  }
}

internal struct Phase25ReorderAndSwipeScene: View {
  let model: Phase25GestureModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Color.blue.frame(width: 160, height: 24).reorderable(id: "row-0").id("ro-0")
        Color.green.frame(width: 160, height: 24).reorderable(id: "row-1").id("ro-1")
        Color.orange.frame(width: 160, height: 24).reorderable(id: "row-2").id("ro-2")
      }
      .reorderContainer { source, destination in
        model.movedFrom = source.first
        model.movedTo = destination
      }

      VStack(alignment: .leading, spacing: 4) {
        Color.gray
          .frame(width: 200, height: 32)
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete") { model.swipeTriggered.append("delete-0") }
              .id("swipe-del-0")
          }
          .id("swipe-row-0")

        Color.gray
          .frame(width: 200, height: 32)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Archive") { model.swipeTriggered.append("archive-1") }
              .id("swipe-arc-1")
          }
          .id("swipe-row-1")
      }
      .swipeActionsContainer()
    }
    .padding(10)
  }
}

// MARK: - Review Blocker Regression Fixtures

internal struct Phase25ScopedTagKey: EnvironmentKey {
  static let defaultValue = "default"
}

extension EnvironmentValues {
  internal var p25ScopedTag: String {
    get { self[Phase25ScopedTagKey.self] }
    set { self[Phase25ScopedTagKey.self] = newValue }
  }
}

@AppActor
@Observable
internal final class Phase25Blocker2Model {
  enum Mode { case tap1, drag, tap2 }
  var version = 1
  var mode: Mode = .tap1
  var capturedVersions: [Int] = []
  var events: [String] = []
  var dragDX: Float = 0
}

internal struct Phase25Blocker2View: View {
  let model: Phase25Blocker2Model

  var body: some View {
    let currentVersion = model.version
    VStack(alignment: .leading, spacing: 8) {
      Color.blue
        .frame(width: 100, height: 40)
        .gesture(
          TapGesture(count: 1).onEnded { _ in model.capturedVersions.append(currentVersion) }
        )
        .id("b2-closure")

      switch model.mode {
      case .tap1:
        Color.green
          .frame(width: 100, height: 40)
          .gesture(TapGesture(count: 1).onEnded { _ in model.events.append("tap1") })
          .id("b2-swap")
      case .drag:
        Color.green
          .frame(width: 100, height: 40)
          .gesture(
            DragGesture(minimumDistance: 6).onEnded { val in
              model.dragDX = val.translation.x
              model.events.append("drag")
            }
          )
          .id("b2-swap")
      case .tap2:
        Color.green
          .frame(width: 100, height: 40)
          .gesture(TapGesture(count: 2).onEnded { _ in model.events.append("tap2") })
          .id("b2-swap")
      }
    }
    .padding(8)
  }
}

@AppActor
@Observable
internal final class Phase25Blocker3Model {
  var events: [String] = []
  var dragDX: Float = 0
}

internal struct Phase25Blocker3View: View {
  let model: Phase25Blocker3Model

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Color.orange
        .frame(width: 100, height: 40)
        .gesture(
          TapGesture(count: 2)
            .onEnded { _ in model.events.append("double") }
            .exclusively(
              before: TapGesture(count: 1).onEnded { _ in model.events.append("single") }
            )
        )
        .id("b3-taps")

      Color.purple
        .frame(width: 120, height: 40)
        .gesture(
          TapGesture(count: 1)
            .onEnded { _ in model.events.append("tap") }
            .exclusively(
              before: DragGesture(minimumDistance: 10)
                .onChanged { val in
                  model.dragDX = val.translation.x
                  model.events.append("drag-changed")
                }
                .onEnded { val in
                  model.dragDX = val.translation.x
                  model.events.append("drag-ended")
                }
            )
        )
        .id("b3-tap-drag")
    }
    .padding(8)
  }
}

@AppActor
@Observable
internal final class Phase25TxHostModel {
  var a = 0
  var b = 0
}

internal struct Phase25TxSingleBoxView: View {
  let model: Phase25TxHostModel

  var body: some View {
    Color.red
      .frame(width: model.a == 0 ? 50 : 120, height: 30)
      .id("tx-box")
  }
}

internal struct Phase25TxNestedSubtreesView: View {
  let model: Phase25TxHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ObservedSubtree(id: "tx-slot-a") {
        Color.red
          .frame(width: model.a == 0 ? 50 : 120, height: 30)
          .id("tx-box-a")
      }
      ObservedSubtree(id: "tx-slot-b") {
        Color.blue
          .frame(width: model.b == 0 ? 50 : 120, height: 30)
          .id("tx-box-b")
      }
    }
    .padding(8)
  }
}

@AppActor
@Observable
internal final class Phase25EnvCallbackLog {
  var gestureTag = ""
  var gestureDismissed = false
  var dropTag = ""
  var dropDismissed = false
  var dragTag = ""
}

internal struct Phase25EnvScopedGestureView: View {
  let log: Phase25EnvCallbackLog
  @Environment(\.p25ScopedTag) private var tag
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Color.red
        .frame(width: 80, height: 32)
        .gesture(
          TapGesture().onEnded { _ in
            log.gestureTag = tag
            dismiss()
          }
        )
        .id("b5-tap")

      HStack(spacing: 8) {
        Color.green
          .frame(width: 60, height: 32)
          .draggable(tag)
          .id("b5-drag")

        Color.blue
          .frame(width: 80, height: 32)
          .dropDestination(for: String.self) { items, _ in
            log.dragTag = items.first ?? ""
            log.dropTag = tag
            dismiss()
            return true
          }
          .id("b5-drop")
      }
    }
    .padding(8)
  }
}

internal struct Phase25TypedMatchedView: View {
  @Namespace private var ns

  var body: some View {
    HStack(spacing: 8) {
      Color.red
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 10).inset(by: 4))
        .matchedGeometryEffect(id: 1, in: ns, isSource: true)
        .id("mg-int-1")

      Color.blue
        .frame(width: 40, height: 40)
        .matchedGeometryEffect(id: "1", in: ns, isSource: true)
        .id("mg-str-1")
    }
  }
}
