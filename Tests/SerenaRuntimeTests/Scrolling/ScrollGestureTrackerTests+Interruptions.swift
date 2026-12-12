import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRuntime
import Testing

extension ScrollGestureTrackerTests {
  @Test("The OS momentum watchdog allows bounds correction when nonvirtual content shrinks")
  @AppActor
  func momentumBoundsCorrection() async throws {
    let session = await AppSession.start(width: 240, height: 400, preferNativeWebGPU: false)
    let pipeline = session.pipeline
    func scroller(height: Float) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(direction: .column, width: .points(240), height: .points(400)),
        scrollEnabled: true, scrollAxisLock: .vertical, scrollShowsIndicators: false,
        children: [
          NodeDescriptor(
            id: 2, style: CompactStyle(width: .points(240), height: .points(height), flexShrink: 0)
          )
        ]
      )
    }
    await session.commit(root: scroller(height: 1_000), viewport: SIMD2(240, 400), at: 0)
    _ = try await pipeline.renderFrame(at: 0)
    await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 500), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.1
    )
    #expect(await pipeline.scrollOffset(for: 1)?.y == 500)
    await session.commit(root: scroller(height: 500), viewport: SIMD2(240, 400), at: 0.15)
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.maxY == 100)
    let correcting = try await pipeline.renderFrame(at: 0.2)
    let y = try #require(await pipeline.scrollOffset(for: 1)?.y)
    #expect(y >= 100 && y < 500)
    #expect(correcting.activeAnimations > 0)
    _ = try await pipeline.renderFrame(at: 1.2)
    #expect(await pipeline.scrollOffset(for: 1)?.y == 100)
    #expect(!(await pipeline.hasActiveAnimations))
  }

  @Test("Momentum without a terminal keeps its watchdog scheduled even with indicators hidden")
  func hiddenMomentumWatchdog() async throws {
    let (_, pipeline) = await Self.makeScrollSession(showsIndicators: false)
    await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 40), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.1
    )
    let waiting = try await pipeline.renderFrame(at: 0.2)
    #expect(waiting.activeAnimations > 0)
    #expect(await pipeline.hasActiveAnimations)
    let expired = try await pipeline.renderFrame(at: 0.61)
    #expect(expired.activeAnimations == 0)
    #expect(!(await pipeline.hasActiveAnimations))
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.isActive == false)
  }

  @Test("Late momentum terminals leave a programmatic spring and the next drag intact")
  func nativeMomentumInterruption() async throws {
    let (_, pipeline) = await Self.makeScrollSession()
    await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 40), phase: .momentum, momentumPhase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 0.1
    )
    await pipeline.setScrollOffset(for: 1, offset: SIMD2(0, 240), animated: true)
    let ended = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .momentum, momentumPhase: .ended,
      isPrecise: true, hasNativePhases: true, timestamp: 0.11
    )
    #expect(!ended)
    #expect(await pipeline.scrollSnapKinematics(for: 1)?.projectedOffset.y == 240)
    _ = try await pipeline.renderFrame(at: 1)
    #expect(abs((await pipeline.scrollOffset(for: 1)?.y ?? 0) - 240) < 0.05)

    await pipeline.handleScrollGesture(
      nodeID: 1, delta: SIMD2(0, 10), phase: .began,
      isPrecise: true, hasNativePhases: true, timestamp: 1.1
    )
    let cancelled = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .momentum, momentumPhase: .cancelled,
      isPrecise: true, hasNativePhases: true, timestamp: 1.11
    )
    #expect(!cancelled)
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.isActive == true)
    let released = await pipeline.handleScrollGesture(
      nodeID: 1, delta: .zero, phase: .ended,
      isPrecise: true, hasNativePhases: true, timestamp: 1.12
    )
    #expect(released)
    #expect(await pipeline.virtualScrollSyncSnapshot(for: [1]).first?.isActive == false)
  }
}
