import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

@Suite("SerenaMotion")
struct SerenaMotionTests {
  // MARK: - Springs

  @Test("Analytic springs converge across critically damped, underdamped, and overdamped regimes")
  func springRegimes() {
    let regimes: [Spring] = [
      Spring(duration: 0.3, bounce: 0.0),
      Spring(duration: 0.3, bounce: 0.35),
      Spring(duration: 0.3, bounce: -0.35),
    ]

    for spring in regimes {
      let start = spring.sample(from: 0, to: 100, elapsed: 0.0)
      #expect(start.value == 0.0)
      #expect(start.velocity == 0.0)

      let mid = spring.sample(from: 0, to: 100, elapsed: 0.15)
      #expect(mid.value > 20.0)

      let end = spring.sample(from: 0, to: 100, elapsed: 3.0)
      #expect(abs(end.value - 100.0) < 1e-3)
      #expect(abs(end.velocity) < 1e-2)
    }
  }

  @Test("Retargeting preserves exact instantaneous position and velocity without pops")
  func retargetContinuity() {
    let spring = Spring.snappy
    let before = spring.sample(from: 0.0, to: 100.0, initialVelocity: 0.0, elapsed: 0.08)
    #expect(before.value > 10.0)
    #expect(before.velocity > 100.0)

    let immediatelyAfter = spring.sample(
      from: before.value,
      to: 20.0,
      initialVelocity: before.velocity,
      elapsed: 0.0
    )
    #expect(abs(immediatelyAfter.value - before.value) < 1e-9)
    #expect(abs(immediatelyAfter.velocity - before.velocity) < 1e-9)

    let tinyStep = spring.sample(
      from: before.value,
      to: 20.0,
      initialVelocity: before.velocity,
      elapsed: 0.002
    )
    #expect(tinyStep.value > before.value)

    let settled = spring.sample(
      from: before.value,
      to: 20.0,
      initialVelocity: before.velocity,
      elapsed: 3.0
    )
    #expect(abs(settled.value - 20.0) < 1e-3)
    #expect(abs(settled.velocity) < 1e-2)
  }

  // MARK: - Curves, Decay, Rubber-Band, OKLab

  @Test("CubicBezier presets match CSS timing curves and analytic slopes")
  func cubicBezierSolver() {
    #expect(CubicBezier.linear.evaluate(0.37) == 0.37)
    #expect(abs(CubicBezier.ease.evaluate(0.5) - 0.8024) < 1e-3)
    #expect(abs(CubicBezier.easeInOut.evaluate(0.5) - 0.5) < 1e-6)
    #expect(CubicBezier.easeIn.evaluate(0.5) < 0.5)
    #expect(CubicBezier.easeOut.evaluate(0.5) > 0.5)

    for preset in [
      CubicBezier.linear,
      CubicBezier.ease,
      CubicBezier.easeIn,
      CubicBezier.easeOut,
      CubicBezier.easeInOut,
    ] {
      #expect(preset.evaluate(0.0) == 0.0)
      #expect(preset.evaluate(1.0) == 1.0)
      let h = 1e-5
      let x = 0.4
      let numericSlope = (preset.evaluate(x + h) - preset.evaluate(x - h)) / (2.0 * h)
      let analyticSlope = preset.evaluateWithSlope(x).slope
      #expect(abs(analyticSlope - numericSlope) < 1e-4)
    }

    let overshoot = CubicBezier(x1: 0.34, y1: 1.45, x2: 0.64, y2: 1.0)
    #expect(overshoot.evaluate(0.6) > 1.05)
  }

  @Test("DecayCurve matches exponential projection and rubber-band clamping invariants")
  func decayAndRubberBand() {
    let normal = DecayCurve.normal
    let projected = normal.project(from: 10.0, velocity: 1000.0)
    #expect(abs(projected - (10.0 + 1000.0 / normal.rate)) < 1e-9)

    let settledTime = normal.settlingTime(
      initialVelocity: 1000.0,
      positionEpsilon: 1e-3,
      velocityEpsilon: 1e-2
    )
    let end = normal.sample(from: 10.0, initialVelocity: 1000.0, elapsed: settledTime)
    #expect(abs(end.value - projected) <= 1e-3 + 1e-6)
    #expect(abs(end.velocity) <= 1e-2 + 1e-6)

    let fromRate = DecayCurve(decelerationRate: 0.998)
    #expect(abs(fromRate.rate - DecayCurve.normal.rate) < 1e-6)

    let dim = 800.0
    #expect(DecayCurve.rubberBandClamp(50.0, min: 0.0, max: 200.0, dimension: dim) == 50.0)
    let small = DecayCurve.rubberBand(overshoot: 1.0, dimension: dim)
    #expect(abs(small - 0.55) < 1e-3)
    let posOver = DecayCurve.rubberBand(overshoot: 100.0, dimension: dim)
    let negOver = DecayCurve.rubberBand(overshoot: -100.0, dimension: dim)
    #expect(posOver > 0.0 && posOver < 55.0)
    #expect(abs(posOver + negOver) < 1e-12)
    let clampedHigh = DecayCurve.rubberBandClamp(300.0, min: 0.0, max: 200.0, dimension: dim)
    #expect(clampedHigh > 200.0 && clampedHigh < 255.0)
  }

  @Test("OKLab round-trips premultiplied linear Colors and avoids black transparency fringes")
  func oklabRoundTripAndPremultipliedFade() {
    let palette: [Color] = [
      .white,
      .black,
      .clear,
      Color.srgb(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0),
      Color.srgb(red: 0.20, green: 0.78, blue: 0.35, alpha: 0.75),
      Color.srgb(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.4),
    ]

    for original in palette {
      let restored = OKLabColor(original).toColor()
      #expect(abs(restored.red - original.red) < 1e-4)
      #expect(abs(restored.green - original.green) < 1e-4)
      #expect(abs(restored.blue - original.blue) < 1e-4)
      #expect(abs(restored.alpha - original.alpha) < 1e-4)
    }

    // Fading opaque red to clear in premultiplied OKLab keeps unpremultiplied hue pure red.
    let red = Color(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)
    let mid = OKLabColor.lerp(OKLabColor(red), OKLabColor(.clear), t: 0.5).toColor()
    #expect(abs(mid.alpha - 0.5) < 1e-4)
    #expect(abs((mid.red / mid.alpha) - 1.0) < 1e-4)
    #expect(abs(mid.green / mid.alpha) < 1e-4)
    #expect(abs(mid.blue / mid.alpha) < 1e-4)
  }

  // MARK: - AnimationStore SoA

  @Test("AnimationStore preserves velocity across mid-flight spring and tween retargets")
  func storeRetargetContinuity() {
    var store = AnimationStore(capacity: 16)
    let node: MotionNodeID = 1

    store.set(node: node, property: .x, value: 0.0, at: 0.0)
    store.animate(node: node, property: .x, to: 100.0, curve: .spring(.bouncy), at: 0.0)

    let active1 = store.tick(at: 0.08)
    #expect(active1)
    let beforeVal = store.value(node: node, property: .x) ?? .nan
    let beforeVel = store.velocity(node: node, property: .x) ?? .nan
    #expect(beforeVal > 10.0)
    #expect(beforeVel > 100.0)

    store.animate(node: node, property: .x, to: 15.0, curve: .spring(.snappy), at: 0.08)
    let afterVal = store.value(node: node, property: .x) ?? .nan
    let afterVel = store.velocity(node: node, property: .x) ?? .nan
    #expect(abs(afterVal - beforeVal) < 1e-9)
    #expect(abs(afterVel - beforeVel) < 1e-9)

    let active2 = store.tick(at: 0.082)
    #expect(active2)
    let carryVal = store.value(node: node, property: .x) ?? 0.0
    #expect(carryVal > beforeVal)

    let tweenNode: MotionNodeID = 2
    store.set(node: tweenNode, property: .y, value: 0.0, at: 0.0)
    store.animate(
      node: tweenNode,
      property: .y,
      to: 100.0,
      curve: .easeInOut(duration: 0.4),
      at: 0.0
    )
    let active3 = store.tick(at: 0.2)
    #expect(active3)
    let twBeforeVal = store.value(node: tweenNode, property: .y) ?? .nan
    let twBeforeVel = store.velocity(node: tweenNode, property: .y) ?? .nan
    #expect(twBeforeVel > 100.0)

    store.animate(
      node: tweenNode,
      property: .y,
      to: 20.0,
      curve: .easeInOut(duration: 0.4),
      at: 0.2
    )
    let twAfterVal = store.value(node: tweenNode, property: .y) ?? .nan
    let twAfterVel = store.velocity(node: tweenNode, property: .y) ?? .nan
    #expect(abs(twAfterVal - twBeforeVal) < 1e-9)
    #expect(abs(twAfterVel - twBeforeVel) < 1e-9)
  }

  @Test("AnimationStore honors delays, emits settle events, and recycles removed nodes")
  func storeDelaysSettleEventsAndRemoval() {
    var store = AnimationStore(capacity: 8)
    let node: MotionNodeID = 42

    store.set(node: node, property: .opacity, value: 0.0, at: 0.0)
    store.animate(
      node: node,
      property: .opacity,
      to: 1.0,
      curve: .linear(duration: 0.2),
      delay: 0.1,
      at: 0.0
    )

    let activeBeforeDelay = store.tick(at: 0.05)
    #expect(activeBeforeDelay)
    #expect(store.value(node: node, property: .opacity) == 0.0)
    #expect(store.drainSettledEvents().isEmpty)

    let activeMid = store.tick(at: 0.20)
    #expect(activeMid)
    let midOpacity = store.value(node: node, property: .opacity) ?? 0.0
    #expect(abs(midOpacity - 0.5) < 1e-6)

    let activeAfter = store.tick(at: 0.35)
    #expect(!activeAfter)
    #expect(store.value(node: node, property: .opacity) == 1.0)
    #expect(store.velocity(node: node, property: .opacity) == 0.0)
    let settled = store.drainSettledEvents()
    #expect(settled == [SettledEvent(node: node, property: .opacity, value: 1.0)])
    #expect(store.drainSettledEvents().isEmpty)

    store.remove(node: node)
    #expect(store.value(node: node, property: .opacity) == nil)
    #expect(store.trackCount == 0)
    store.set(node: 99, property: .opacity, value: 0.5, at: 0.4)
    #expect(store.trackCount == 1)
    #expect(store.value(node: 99, property: .opacity) == 0.5)

    let flingNode: MotionNodeID = 77
    store.set(node: flingNode, property: .offsetY, value: 0.0, at: 0.0)
    store.animate(
      node: flingNode,
      property: .offsetY,
      to: 0.0,
      curve: .decay(.fast),
      initialVelocity: 500.0,
      at: 0.0
    )
    let expectedRest = DecayCurve.fast.project(from: 0.0, velocity: 500.0)
    let stillMoving = store.tick(at: 5.0)
    #expect(!stillMoving)
    let landed = store.value(node: flingNode, property: .offsetY) ?? 0.0
    #expect(abs(landed - expectedRest) < 1e-3)
  }

  @Test("AnimationStore animates LayoutRect by independent edges and Color in premultiplied OKLab")
  func storeRectAndColorTracks() {
    var store = AnimationStore(capacity: 16)
    let card: MotionNodeID = 7

    let startRect = LayoutRect(x: 0, y: 10, width: 100, height: 40)
    let endRect = LayoutRect(x: 20, y: 10, width: 80, height: 40)
    store.setRect(node: card, rect: startRect, at: 0.0)
    store.animateRect(node: card, to: endRect, curve: .spring(.bouncy), at: 0.0)

    let leftActive = store.isActive(node: card, property: .x)
    let rightActive = store.isActive(node: card, property: .right)
    let topActive = store.isActive(node: card, property: .y)
    let bottomActive = store.isActive(node: card, property: .bottom)
    #expect(leftActive)
    #expect(!rightActive)
    #expect(!topActive)
    #expect(!bottomActive)

    for step in 1...60 {
      let t = Double(step) / 120.0
      _ = store.tick(at: t)
      let current = store.rect(node: card) ?? .zero
      #expect(abs((current.x + current.width) - 100.0) < 1e-4)
      #expect(abs(current.y - 10.0) < 1e-4)
      #expect(abs(current.height - 40.0) < 1e-4)
    }

    _ = store.tick(at: 4.0)
    #expect(store.rect(node: card) == endRect)

    let blue = Color.srgb(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
    let orange = Color.srgb(red: 1.0, green: 0.58, blue: 0.0, alpha: 0.6)
    store.setColor(node: card, color: blue, at: 4.0)
    store.animateColor(node: card, to: orange, curve: .linear(duration: 0.2), at: 4.0)

    let activeMid = store.tick(at: 4.1)
    #expect(activeMid)
    let midColor = store.color(node: card) ?? .clear
    #expect(abs(midColor.alpha - 0.8) < 1e-3)

    let activeEnd = store.tick(at: 4.25)
    #expect(!activeEnd)
    let finalColor = store.color(node: card) ?? .clear
    #expect(abs(finalColor.red - orange.red) < 1e-4)
    #expect(abs(finalColor.green - orange.green) < 1e-4)
    #expect(abs(finalColor.blue - orange.blue) < 1e-4)
    #expect(abs(finalColor.alpha - orange.alpha) < 1e-4)
  }
}
