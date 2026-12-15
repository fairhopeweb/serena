import Observation
import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@AppActor
@Observable
private final class HoverProbe {
  var title = "First"
  @ObservationIgnored var builds = 0
  @ObservationIgnored var local: [HoverPhase] = []
  @ObservationIgnored var global: [HoverPhase] = []
  @ObservationIgnored var named: [HoverPhase] = []
}

private struct HoverGrid: View {
  let probe: HoverProbe

  var body: some View {
    VStack(spacing: 0) {
      Text(probe.title).frame(width: 200, height: 20).id("sibling")
      ScrollView(showsIndicators: false) {
        ObservedSubtree(id: "board") {
          probe.builds += 1
          return Color.blue.frame(width: 200, height: 100)
            .onContinuousHover { probe.local.append($0) }
            .onContinuousHover(coordinateSpace: .global) { probe.global.append($0) }
            .onContinuousHover(coordinateSpace: .named("board")) { probe.named.append($0) }
            .id("hover")
            .accessibilityLabel("Board")
            .coordinateSpace(name: "board")
        }
        Color.red.frame(width: 200, height: 200)
      }
      .frame(width: 200, height: 100).id("scroll")
    }
  }
}

@AppActor
private final class InputProbe {
  var left: [ScrollEvent] = []
  var right: [ScrollEvent] = []
  var pass = false
  var changes: [Float] = []
  var ends: [Float] = []
}

@AppActor
@Suite("Continuous hover, scroll interception and pinch")
struct ContinuousInputTests {
  @Test("Stationary hover re-picks local and named space after scrolling a cached subtree")
  func hover() async throws {
    let probe = HoverProbe()
    let session = try await HeadlessSession(width: 200, height: 120) { HoverGrid(probe: probe) }
    try await session.settle()
    let point = SIMD2<Float>(70, 45)
    try await session.host.dispatch(.pointer(PointerEvent(position: point, phase: .moved)))
    #expect(probe.local == [.active(SIMD2(70, 25))])
    #expect(probe.global == [.active(point)])
    #expect(probe.named == probe.local)
    probe.title = "Second"
    try await session.settle()
    #expect(try await session.treeJSON().contains("Second"))
    #expect(probe.builds == 1)
    try await session.scroll(at: point, delta: SIMD2(0, 25))
    let geometry = try #require(await session.host.scrollGeometry(forKey: "scroll"))
    #expect(geometry.contentOffset.y == 25)
    #expect(probe.local.last == .active(SIMD2(70, 50)))
    #expect(probe.global == [.active(point)])
    #expect(probe.named == probe.local)
    await session.host.setScrollOffset(forKey: "scroll", offset: SIMD2(0, 120))
    _ = try await session.host.renderFrame(at: 0.1)
    #expect(probe.local.last == .ended)
    #expect(probe.global.last == .ended)
    #expect(probe.named == probe.local)
    await session.host.setScrollOffset(forKey: "scroll", offset: SIMD2(0, 10))
    _ = try await session.host.renderFrame(at: 0.2)
    #expect(probe.local.last == .active(SIMD2(70, 35)))
    try await session.host.dispatch(.pointer(PointerEvent(position: point, phase: .exited)))
    #expect(probe.local.last == .ended)
    #expect(probe.builds == 1)
  }

  @Test("Scroll latching follows the first listener through contact and momentum across siblings")
  func scrollOwnership() async throws {
    let probe = InputProbe()
    let session = try await HeadlessSession(width: 200, height: 100) {
      HStack(spacing: 0) {
        Color.red.frame(width: 100, height: 100)
          .onScrollEvent { event in
            probe.left.append(event)
            return event.phase == .began || !event.hasNativePhases ? .latchToSelf : .passThrough
          }
        Color.blue.frame(width: 100, height: 100)
          .onScrollEvent { event in
            probe.right.append(event)
            return .consume
          }
      }
    }
    try await session.settle()
    func send(_ x: Float, _ phase: ScrollInputPhase, _ momentum: ScrollMomentumPhase = .none)
      async throws
    {
      let event = ScrollEvent(
        position: SIMD2(x, 50), delta: SIMD2(3, 0), phase: phase, momentumPhase: momentum,
        isDirectionInvertedFromDevice: true, velocity: SIMD2(60, 0), hasNativePhases: true
      )
      try await session.host.dispatch(.scroll(event))
    }
    try await send(20, .began)
    try await send(150, .changed)
    try await send(150, .ended)
    try await send(150, .momentum, .began)
    try await send(150, .momentum, .ended)
    #expect(probe.left.map(\.phase) == [.began, .changed, .ended, .momentum, .momentum])
    #expect(probe.left.last?.velocity == SIMD2(60, 0))
    #expect(probe.left.last?.isDirectionInvertedFromDevice == true)
    #expect(probe.right.isEmpty)
    try await send(150, .changed)
    #expect(probe.right.count == 1)
    try await send(20, .began)
    try await session.host.dispatch(.focusChange(false))
    #expect(probe.left.last?.phase == .cancelled)
    try await send(150, .changed)
    #expect(probe.right.count == 2)

    for (time, x) in [(1.0, 20), (1.1, 150), (2.0, 150)] {
      let wheel = ScrollEvent(
        position: SIMD2(Float(x), 50), delta: SIMD2(1, 0), phase: .changed, timestamp: time
      )
      try await session.host.dispatch(.scroll(wheel))
    }
    #expect(probe.left.last?.timestamp == 1.1)
    #expect(probe.right.last?.timestamp == 2.0)
  }

  @Test("Pass-through preserves built-in scrolling and consumption blocks it")
  func scrollPassThrough() async throws {
    let probe = InputProbe()
    let session = try await HeadlessSession(width: 200, height: 100) {
      ScrollView(showsIndicators: false) {
        Color.blue.frame(width: 200, height: 400)
          .onScrollEvent { _ in probe.pass ? .passThrough : .consume }
      }.frame(width: 200, height: 100).id("scroll")
    }
    try await session.scroll(at: SIMD2(50, 50), delta: SIMD2(0, 20))
    #expect(await session.host.scrollGeometry(forKey: "scroll")?.contentOffset.y == 0)
    probe.pass = true
    try await session.scroll(at: SIMD2(50, 50), delta: SIMD2(0, 20))
    #expect(await session.host.scrollGeometry(forKey: "scroll")?.contentOffset.y == 20)
  }

  @Test("A zero-delta pause remains live, scaling multiplies, and only explicit end completes")
  func pinch() async throws {
    let probe = InputProbe()
    let session = try await HeadlessSession(width: 100, height: 100) {
      Color.red.frame(width: 100, height: 100)
        .gesture(
          MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { probe.changes.append($0.magnification) }
            .onEnded { probe.ends.append($0.magnification) }
        )
    }
    let point = SIMD2<Float>(35, 40)
    try await session.magnify(at: point, delta: 0, phase: .began)
    try await session.magnify(at: point, delta: 0.25)
    try await session.magnify(at: point, delta: 0)
    #expect(probe.changes.last == 1.25)
    #expect(probe.ends.isEmpty)
    try await session.magnify(at: point, delta: -0.25)
    try await session.magnify(at: point, delta: 0, phase: .ended)
    #expect(probe.ends == [0.9375])
    try await session.magnify(at: point, delta: 0.5, phase: .began)
    try await session.magnify(at: point, delta: 0, phase: .cancelled)
    #expect(probe.ends.count == 1)
  }
}
