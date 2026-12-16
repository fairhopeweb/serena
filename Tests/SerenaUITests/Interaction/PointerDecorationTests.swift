import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Decorative descendants and pointer routing")
struct PointerDecorationTests {
  @Test("Visible decorations keep their own hover and the containing row's cursor and click")
  @AppActor
  func decoration() async throws {
    var parent: [Bool] = []
    var child: [Bool] = []
    var taps = 0
    let root = Box {
      Box {
        Text("Avatar")
          .frame(width: 60, height: 40)
          .onHover { child.append($0) }
          .id("avatar")
      }
      .accessibilityHidden(true)
      .position(.absolute, insets: PositionInsets(top: 30, left: 50))
    }
    .frame(width: 160, height: 100)
    .cursor(.grab)
    .onHover { parent.append($0) }
    .onTapGesture { taps += 1 }
    .id("row")
    .help("Show details")

    let host = await SerenaAppHost.start(root: root, width: 160, height: 100)
    _ = try await host.commitAndRender(at: 0)
    let avatar = try #require(host.semanticTree.node(forKey: "avatar"))
    #expect(!host.semanticTree.isVisible(avatar.id))
    let center = avatar.bounds.origin + avatar.bounds.size / 2
    try await host.dispatch(.pointer(.init(position: [5, 5], phase: .moved)), at: 0.01)
    try await host.dispatch(.pointer(.init(position: center, phase: .moved)), at: 0.02)
    _ = try await host.commitAndRender(at: 0.03)
    _ = try await host.renderFrame(at: 0.55)
    #expect(parent == [true])
    #expect(child == [true])
    #expect(host.activeCursorStyle == .grab)
    #expect(host.layoutRect(forKey: "row.help") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "avatar") == false)
    for phase in [PointerPhase.down, .up] {
      let pointer = PointerEvent(position: center, button: .primary, phase: phase, clickCount: 1)
      try await host.dispatch(.pointer(pointer), at: 0.6)
    }
    #expect(taps == 1)
    try await host.dispatch(.pointer(.init(position: [5, 5], phase: .moved)), at: 0.7)
    #expect(child == [true, false])
    #expect(parent == [true])
  }

  @Test("Pointer-only shortcuts accept clicks without exposing occluded siblings or taking focus")
  @AppActor
  func occlusion() async throws {
    var front = 0
    var behind = 0
    let root = Box {
      Button("Behind") { behind += 1 }
        .frame(width: 120, height: 60)
        .position(.absolute, insets: PositionInsets(top: 0, left: 0))
      Button("Front") { front += 1 }
        .frame(width: 120, height: 60)
        .focusable(false).accessibilityHidden(true)
        .id("shortcut")
        .position(.absolute, insets: PositionInsets(top: 0, left: 0))
    }
    .frame(width: 120, height: 60)
    let host = await SerenaAppHost.start(root: root, width: 120, height: 60)
    _ = try await host.commitAndRender(at: 0)
    #expect(await host.invokeSemanticAction(.press, on: "shortcut") == false)
    for phase in [PointerPhase.down, .up] {
      let pointer = PointerEvent(position: [60, 30], button: .primary, phase: phase, clickCount: 1)
      try await host.dispatch(.pointer(pointer), at: 0.1)
    }
    #expect(front == 1 && behind == 0)
    #expect(host.focusedNodeID == nil)
  }
}
