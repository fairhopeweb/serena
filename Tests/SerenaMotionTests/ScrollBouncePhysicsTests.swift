import SerenaMotion
import Testing

@Suite("SerenaMotion Scroll Bounce & Impact Physics")
struct ScrollBouncePhysicsTests {
  @Test("Spring.scrollBounce is critically damped (duration 0.42s) and returns monotonically")
  func springScrollBounceProperties() {
    #expect(Spring.scrollBounce.duration == 0.42)
    #expect(Spring.scrollBounce.bounce == 0.0)
    #expect(abs(Spring.scrollBounce.zeta - 1.0) < 1e-9)
    #expect(Spring.snappy == Spring(duration: 0.30, bounce: 0.0))

    var prevValue = -80.0
    for step in 1...120 {
      let sample = Spring.scrollBounce.sample(
        from: -80.0,
        to: 0.0,
        initialVelocity: 0.0,
        elapsed: Double(step) / 120.0
      )
      #expect(sample.value >= prevValue - 1e-9)
      #expect(sample.value <= 1e-6)
      prevValue = sample.value
    }
    let settled = Spring.scrollBounce.sample(from: -80.0, to: 0.0, elapsed: 1.0)
    #expect(abs(settled.value) < 0.05)
    #expect(abs(settled.velocity) < 0.5)
  }

  @Test("ScrollPhysics.isCurrentlyDragging reflects drag, endDrag, and fling transitions")
  func isCurrentlyDraggingLifecycle() {
    var scroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 2_000.0),
      viewportSize: SIMD2(400.0, 600.0),
      bounceSpring: .scrollBounce
    )
    #expect(!scroll.isCurrentlyDragging)

    scroll.beginDrag()
    #expect(scroll.isCurrentlyDragging)
    #expect(!scroll.isAnimating)

    scroll.drag(by: SIMD2(0.0, -40.0))
    #expect(scroll.isCurrentlyDragging)
    #expect(scroll.isOverscrolled)

    scroll.endDrag(velocity: .zero)
    #expect(!scroll.isCurrentlyDragging)
    #expect(scroll.isAnimating)

    scroll.beginDrag()
    #expect(scroll.isCurrentlyDragging)
    scroll.fling(velocity: SIMD2(0.0, 500.0))
    #expect(!scroll.isCurrentlyDragging)
    #expect(scroll.isAnimating)
  }

  @Test(
    "10,000 pt/s boundary impact stays strictly below 28% viewport overshoot and settles cleanly")
  func extremeImpactVelocityCappedTopAndBottom() {
    let viewportHeight = 600.0
    let maxAllowedOvershoot = viewportHeight * 0.28

    // 1. High-speed upward flick into top edge (0.0).
    var topScroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 4_000.0),
      viewportSize: SIMD2(400.0, viewportHeight),
      offset: SIMD2(0.0, 40.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .vertical
    )
    topScroll.fling(velocity: SIMD2(0.0, -10_000.0))
    var peakTopOvershoot = 0.0
    for _ in 0..<600 {
      let active = topScroll.step(dt: 1.0 / 120.0)
      peakTopOvershoot = max(peakTopOvershoot, -topScroll.offset.y)
      if !active { break }
    }
    #expect(peakTopOvershoot > 30.0)
    #expect(peakTopOvershoot < maxAllowedOvershoot)
    #expect(!topScroll.isOverscrolled)
    #expect(!topScroll.isAnimating)
    #expect(abs(topScroll.offset.y) < 0.05)

    // 2. High-speed downward flick into bottom edge (maxOffset.y).
    var bottomScroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 4_000.0),
      viewportSize: SIMD2(400.0, viewportHeight),
      offset: SIMD2(0.0, 3_360.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .vertical
    )
    bottomScroll.fling(velocity: SIMD2(0.0, 10_000.0))
    var peakBottomOvershoot = 0.0
    for _ in 0..<600 {
      let active = bottomScroll.step(dt: 1.0 / 120.0)
      peakBottomOvershoot = max(
        peakBottomOvershoot, bottomScroll.offset.y - bottomScroll.maxOffset.y)
      if !active { break }
    }
    #expect(peakBottomOvershoot > 30.0)
    #expect(peakBottomOvershoot < maxAllowedOvershoot)
    #expect(!bottomScroll.isOverscrolled)
    #expect(!bottomScroll.isAnimating)
    #expect(abs(bottomScroll.offset.y - bottomScroll.maxOffset.y) < 0.05)

    // 3. Compact viewport respects 100pt minimum floor (cap = 28pt).
    var smallScroll = ScrollPhysics(
      contentSize: SIMD2(200.0, 1_000.0),
      viewportSize: SIMD2(200.0, 40.0),
      offset: SIMD2(0.0, 5.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .vertical
    )
    smallScroll.fling(velocity: SIMD2(0.0, -10_000.0))
    var peakSmallOvershoot = 0.0
    for _ in 0..<600 {
      let active = smallScroll.step(dt: 1.0 / 120.0)
      peakSmallOvershoot = max(peakSmallOvershoot, -smallScroll.offset.y)
      if !active { break }
    }
    #expect(peakSmallOvershoot > 5.0)
    #expect(peakSmallOvershoot < 28.0)
    #expect(abs(smallScroll.offset.y) < 0.05)
  }

  @Test("Overscroll with outward velocity extends smoothly to a turning point then returns to edge")
  func overscrollOutwardVelocityTurnsAroundSmoothly() {
    var scroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 2_000.0),
      viewportSize: SIMD2(400.0, 600.0),
      offset: SIMD2(0.0, -12.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .vertical
    )
    scroll.endDrag(velocity: SIMD2(0.0, -600.0))

    var minOffsetY = scroll.offset.y
    for _ in 0..<600 {
      let active = scroll.step(dt: 1.0 / 120.0)
      minOffsetY = min(minOffsetY, scroll.offset.y)
      if !active { break }
    }
    #expect(minOffsetY < -20.0)
    #expect(!scroll.isOverscrolled)
    #expect(!scroll.isAnimating)
    #expect(abs(scroll.offset.y) < 0.05)
  }

  @Test("alwaysBounce: false clamps zero-overflow axis at 0 while overflowing axis bounces freely")
  func automaticElasticityClampsNonOverflowAxisAndBouncesOverflowAxis() {
    // 2D container: X fits inside viewport (maxBound = 0.0), Y overflows (maxBound = 1400.0).
    var scroll = ScrollPhysics(
      contentSize: SIMD2(400.0, 2_000.0),
      viewportSize: SIMD2(400.0, 600.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .none,
      alwaysBounce: false
    )
    scroll.beginDrag()
    scroll.drag(by: SIMD2(-80.0, -80.0))
    #expect(scroll.offset.x == 0.0)
    #expect(scroll.offset.y < -15.0)
    scroll.drag(by: SIMD2(120.0, 0.0))
    #expect(scroll.offset.x == 0.0)

    scroll.endDrag(velocity: .zero)
    for _ in 0..<240 {
      if !scroll.step(dt: 1.0 / 120.0) { break }
      #expect(scroll.offset.x == 0.0)
    }
    #expect(scroll.offset.x == 0.0)
    #expect(abs(scroll.offset.y) < 0.05)

    // Sub-threshold overflow (maxBound = 0.3 <= 0.5) also stays clamped at 0 under drag and fling.
    var fitScroll = ScrollPhysics(
      contentSize: SIMD2(400.3, 500.0),
      viewportSize: SIMD2(400.0, 600.0),
      decay: .normal,
      bounceSpring: .scrollBounce,
      axisLock: .none,
      alwaysBounce: false
    )
    fitScroll.beginDrag()
    fitScroll.drag(by: SIMD2(-60.0, -60.0))
    #expect(fitScroll.offset == .zero)
    fitScroll.drag(by: SIMD2(60.0, 60.0))
    #expect(fitScroll.offset == .zero)
    fitScroll.endDrag(velocity: SIMD2(-2_000.0, 2_000.0))
    let active = fitScroll.step(dt: 1.0 / 120.0)
    #expect(!active)
    #expect(fitScroll.offset == .zero)
    #expect(fitScroll.velocity == .zero)

    // Default alwaysBounce == true continues to permit overscroll when content fits viewport.
    var defaultBounce = ScrollPhysics(
      contentSize: SIMD2(400.0, 400.0),
      viewportSize: SIMD2(400.0, 600.0),
      bounceSpring: .scrollBounce
    )
    #expect(defaultBounce.alwaysBounce)
    defaultBounce.beginDrag()
    defaultBounce.drag(by: SIMD2(0.0, -60.0))
    #expect(defaultBounce.offset.y < -10.0)
  }
}
