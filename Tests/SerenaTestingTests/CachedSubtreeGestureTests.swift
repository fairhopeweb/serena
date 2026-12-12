import Observation
import SerenaCore
import SerenaHostSPI
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Observable
private final class DragProbe {
  var title = "First"
  @ObservationIgnored var builds = 0
  @ObservationIgnored var drags: [DragGesture.Value] = []
}

private struct DragProbeView: View {
  let probe: DragProbe

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(probe.title).frame(width: 200, height: 50).id("sibling")
      ObservedSubtree(id: "board") {
        probe.builds += 1
        return Color.blue
          .frame(width: 200, height: 100)
          .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("board"))
              .onEnded { probe.drags.append($0) }
          )
          .id("drag-target")
          .accessibilityLabel("Drag target")
          .coordinateSpace(name: "board")
      }
    }
    .id("drag-probe")
    .accessibilityLabel("Drag probe")
  }
}

@Suite("Named gestures in cached subtrees")
struct CachedSubtreeGestureTests {
  @Test("Sibling text edits preserve named drag coordinates without rerunning the builder")
  @AppActor
  func namedCoordinates() async throws {
    let probe = DragProbe()
    let session = try await HeadlessSession(width: 200, height: 150) {
      DragProbeView(probe: probe)
    }
    try await session.settle()
    let before = try await session.framebuffer()
    let png = try await session.snapPNG()
    #expect(Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
    try await checkDrag(session, probe: probe, expectedBuilds: 1)

    probe.title = "Second"
    try await session.settle()
    let tree = try await session.treeJSON()
    #expect(tree.contains("Second") && tree.contains("drag-target"))
    let after = try await session.framebuffer()
    #expect(PixelDiff.compare(before, after).mismatchedPixels > 0)
    try await checkDrag(session, probe: probe, expectedBuilds: 1)

    session.host.invalidateAllSubtrees()
    try await session.settle()
    let forced = try await session.framebuffer()
    #expect(PixelDiff.compare(after, forced).mismatchedPixels == 0)
    try await checkDrag(session, probe: probe, expectedBuilds: 2)
  }

  @AppActor
  private func checkDrag(
    _ session: HeadlessSession<DragProbeView>, probe: DragProbe, expectedBuilds: Int
  ) async throws {
    #expect(probe.builds == expectedBuilds)
    probe.drags.removeAll()
    for phase in [PointerPhase.down, .moved, .up] {
      let event = PointerEvent(
        position: phase == .down ? SIMD2(30, 70) : SIMD2(40, 80),
        button: .primary, phase: phase, timestamp: session.clock.now.seconds
      )
      try await session.host.dispatch(.pointer(event))
    }
    #expect(probe.drags.count == 1)
    let value = try #require(probe.drags.first)
    #expect(value.startLocation == SIMD2(30, 20))
    #expect(value.location == SIMD2(40, 30))
    #expect(value.translation == SIMD2(10, 10))
    #expect(probe.builds == expectedBuilds)
  }
}
