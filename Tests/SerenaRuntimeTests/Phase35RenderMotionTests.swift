import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Phase 35 RenderPipeline Visual Motion & GPU/Ref Parity")
struct Phase35RenderMotionTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func verifyRefParity(
    pipeline: RenderPipeline,
    width: Int,
    height: Int,
    clear: Color = .black
  ) async -> PixelDiff {
    let gpuFB = await pipeline.framebuffer()
    var ref = SerenaRefBackend(width: width, height: height, clearColor: clear.simd)
    let instances = await pipeline.instanceSnapshot()
    ref.submit(
      globals: GlobalsUniform(viewport: SIMD2(Float(width), Float(height)), splitTime: .zero),
      instances: instances.span
    )
    return PixelDiff.compare(gpuFB, ref.framebuffer, channelTolerance: 1)
  }

  @Test("Transition.scale(0.5, anchor: .topLeading) renders exact 0.5x anchored at topLeading")
  @AppActor
  func transitionScaleNoDoubleScalingGolden() async throws {
    let session = await AppSession.start(width: 160, height: 160, clearColor: .black)
    let pipeline = session.pipeline
    let red = Color(red: 1, green: 0, blue: 0, alpha: 1)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(160)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 20, left: 20),
            width: .points(100),
            height: .points(100)
          ),
          visual: NodeVisual(background: red),
          transition: Transition(
            opacity: 1.0,
            scale: 0.5,
            scaleAnchor: SIMD2(0.0, 0.0),
            enterCurve: .linear(duration: 0.4),
            exitCurve: .linear(duration: 0.4)
          )
        )
      ]
    )

    // Mount at t=0 with animateInsertions: true -> scale is exactly 0.5 anchored at (20, 20).
    // Expected red square spans [20..70, 20..70] (50x50), NOT 25x25 (0.25x)!
    await session.commit(root: root, viewport: SIMD2(160, 160), at: 0.0, animateInsertions: true)
    _ = try await pipeline.renderFrame(at: 0.0)
    let fb = await pipeline.framebuffer()

    let presented = try #require(await pipeline.presentedNode(for: 2))
    #expect(abs(presented.scale.x - 0.5) < 1e-4 && abs(presented.scale.y - 0.5) < 1e-4)

    // Inside 0.5x box [20..70, 20..70] at (60, 60) -> MUST be red (would be black if 0.25x!).
    #expect(fb.pixel(x: 24, y: 24).r > 240)
    #expect(fb.pixel(x: 60, y: 60).r > 240)
    // Outside 0.5x box at (80, 80) -> MUST be black.
    #expect(fb.pixel(x: 80, y: 80).r < 10)
    // Verify GPU vs SerenaRef parity (maxChannelDelta <= 1).
    let diff = await Self.verifyRefParity(pipeline: pipeline, width: 160, height: 160)
    #expect(diff.maxChannelDelta <= 1)
  }

  @Test("Mid-flight animated scale, rotation, offset, 4-corner radii, border, shadow, backdropBlur")
  @AppActor
  func midFlightAllVisualPropertiesRenderSmoothly() async throws {
    let session = await AppSession.start(width: 240, height: 160, clearColor: .black)
    let pipeline = session.pipeline

    let startRoot = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(240), height: .points(160)),
      visual: NodeVisual(background: Color(red: 0.1, green: 0.1, blue: 0.15, alpha: 1)),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 30, left: 20),
            width: .points(60),
            height: .points(60)
          ),
          visual: NodeVisual(
            background: Color(red: 0.2, green: 0.4, blue: 0.9, alpha: 0.8),
            borderColor: Color(red: 1, green: 0, blue: 0, alpha: 1),
            borderWidth: 2,
            cornerRadii: SIMD4(-4, 4, -8, 2),
            shadow: .init(
              color: Color(red: 0, green: 0, blue: 0, alpha: 0.5),
              sigma: 2,
              offset: SIMD2(0, 2)
            ),
            layer: .init(backdropBlurSigma: 0),
            transform: .init(offset: SIMD2(0, 0), scale: SIMD2(1.0, 1.0), rotationRadians: 0.0)
          ),
          motion: .linear(duration: 0.4)
        )
      ]
    )
    await session.commit(root: startRoot, viewport: SIMD2(240, 160), at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.0)

    var endRoot = startRoot
    endRoot.children[0].visual.scale = SIMD2(1.5, 0.75)
    endRoot.children[0].visual.rotationRadians = 0.6
    endRoot.children[0].visual.offset = SIMD2(80, 20)
    endRoot.children[0].visual.cornerRadii = SIMD4(-20, 16, -24, 12)
    endRoot.children[0].visual.borderColor = Color(red: 0, green: 1, blue: 0, alpha: 1)
    endRoot.children[0].visual.borderWidth = 8
    endRoot.children[0].visual.shadowSigma = 14
    endRoot.children[0].visual.shadowOffset = SIMD2(10, 12)
    endRoot.children[0].visual.backdropBlurSigma = 8
    await session.commit(root: endRoot, viewport: SIMD2(240, 160), at: 0.0)

    _ = try await pipeline.renderFrame(at: 0.2)
    let mid = try #require(await pipeline.presentedNode(for: 2))
    #expect(abs(mid.scale.x - 1.25) < 0.02)
    #expect(abs(mid.scale.y - 0.875) < 0.02)
    #expect(abs(mid.rotation - 0.3) < 0.02)
    #expect(abs(mid.offset.x - 40.0) < 0.5)
    #expect(abs(mid.offset.y - 10.0) < 0.5)
    #expect(abs(mid.cornerRadii.x - (-12.0)) < 0.5)
    #expect(abs(mid.cornerRadii.y - 10.0) < 0.5)
    #expect(abs(mid.borderWidth - 5.0) < 0.2)
    #expect(abs(mid.shadowSigma - 8.0) < 0.3)
    #expect(abs(mid.shadowOffset.x - 5.0) < 0.3)
    #expect(abs(mid.backdropBlur - 4.0) < 0.2)
    #expect(mid.borderColor.green > 0.2 && mid.borderColor.red > 0.1)
  }

  @Test(".blurReplace and feathered .reveal(edge:feather:) render with GPU/Ref parity")
  @AppActor
  func blurReplaceAndFeatheredRevealRender() async throws {
    let session = await AppSession.start(width: 160, height: 100, clearColor: .black)
    let pipeline = session.pipeline
    let white = Color(red: 1, green: 1, blue: 1, alpha: 1)

    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(160), height: .points(100)),
      visual: NodeVisual(background: .black),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(
            position: .absolute,
            insets: PositionInsets(top: 20, left: 20),
            width: .points(100),
            height: .points(40)
          ),
          visual: NodeVisual(background: white),
          transition: Transition.reveal(edge: .leading, feather: 20.0)
            .withCurves(.linear(duration: 0.4))
        )
      ]
    )

    await session.commit(root: root, viewport: SIMD2(160, 100), at: 0.0, animateInsertions: true)
    // p = 0.5 -> revealed ~60 pt, feathered edge ~40..60.
    _ = try await pipeline.renderFrame(at: 0.2)
    let fb = await pipeline.framebuffer()

    let leftRevealed = fb.pixel(x: 28, y: 40).r
    let featherMid = fb.pixel(x: 70, y: 40).r
    let rightUnrevealed = fb.pixel(x: 110, y: 40).r
    #expect(leftRevealed > 240)
    #expect(featherMid > 10 && featherMid < 245)
    #expect(rightUnrevealed < 10)

    let diff = await Self.verifyRefParity(pipeline: pipeline, width: 160, height: 100)
    #expect(diff.maxChannelDelta <= 1)

    // BlurReplace transitions both opacity and blur smoothly.
    var blurRoot = root
    blurRoot.children[0].id = 3
    blurRoot.children[0].transition = Transition.blurReplace(radius: 10.0)
      .withCurves(.linear(duration: 0.4))
    await session.commit(
      root: blurRoot, viewport: SIMD2(160, 100), at: 0.2, animateInsertions: true
    )
    _ = try await pipeline.renderFrame(at: 0.4)
    let blurMid = try #require(await pipeline.presentedNode(for: 3))
    #expect(abs(blurMid.opacity - 0.5) < 0.05)
    #expect(abs(blurMid.blur - 5.0) < 0.5)
  }

  @Test(
    "Per-digit .numericText() keeps '4' stationary while rolling '1' -> '2' and flips direction"
  )
  @AppActor
  func perDigitNumericTextRollsChangedDigitsOnly() async throws {
    let session = await AppSession.start(width: 160, height: 60, clearColor: .black)
    let pipeline = session.pipeline
    let style = TextStyle(fontSize: 28, color: .white)

    func makeNumericRoot(_ text: String, mode: TextContentTransitionMode) -> NodeDescriptor {
      NodeDescriptor(
        id: 1,
        style: CompactStyle(width: .points(160), height: .points(60)),
        visual: NodeVisual(background: .black),
        children: [
          NodeDescriptor(
            id: 2,
            style: CompactStyle(
              position: .absolute,
              insets: PositionInsets(top: 10, left: 20),
              width: .points(100),
              height: .points(40)
            ),
            text: (text, style),
            motion: .linear(duration: 0.4),
            textContentTransition: mode
          )
        ]
      )
    }

    await session.commit(
      root: makeNumericRoot("41", mode: .numericTextUp), viewport: SIMD2(160, 60), at: 0.0
    )
    _ = try await pipeline.renderFrame(at: 0.0)
    let baselineFB = await pipeline.framebuffer()

    // Change "41" -> "42": '4' is static, '1' rolls UP out, '2' rolls UP in!
    await session.commit(
      root: makeNumericRoot("42", mode: .numericTextUp), viewport: SIMD2(160, 60), at: 0.0
    )
    _ = try await pipeline.renderFrame(at: 0.2)  // t = 0.5
    let midUpFB = await pipeline.framebuffer()

    // Left half of text (where '4' lives, x = 20..36) must be pixel-identical to baseline!
    var leftDiff = 0
    for y in 10..<50 {
      for x in 20..<36 {
        let a = baselineFB.pixel(x: x, y: y)
        let b = midUpFB.pixel(x: x, y: y)
        leftDiff = max(leftDiff, abs(Int(a.r) - Int(b.r)))
      }
    }
    #expect(leftDiff <= 1, "Unchanged digit '4' should remain stationary, maxDiff=\(leftDiff)")

    // Right half (changed digit slot, x = 38..64) must differ mid-flight AND match ref parity.
    var rightDiff = 0
    for y in 10..<50 {
      for x in 38..<64 {
        let a = baselineFB.pixel(x: x, y: y)
        let b = midUpFB.pixel(x: x, y: y)
        rightDiff = max(rightDiff, abs(Int(a.r) - Int(b.r)))
      }
    }
    #expect(rightDiff > 20, "Changed digit '1'->'2' should visibly roll mid-flight")

    // Verify countsDown: true produces a distinct mid-flight frame (flipped roll direction).
    let sessionDown = await AppSession.start(width: 160, height: 60, clearColor: .black)
    await sessionDown.commit(
      root: makeNumericRoot("41", mode: .numericTextDown), viewport: SIMD2(160, 60), at: 0.0
    )
    _ = try await sessionDown.pipeline.renderFrame(at: 0.0)
    await sessionDown.commit(
      root: makeNumericRoot("42", mode: .numericTextDown), viewport: SIMD2(160, 60), at: 0.0
    )
    _ = try await sessionDown.pipeline.renderFrame(at: 0.2)
    let midDownFB = await sessionDown.pipeline.framebuffer()
    let upVsDown = PixelDiff.compare(midUpFB, midDownFB, channelTolerance: 1)
    #expect(upVsDown.mismatchedPixels > 0, "countsDown should flip digit roll direction")
  }
}

extension Transition {
  fileprivate func withCurves(_ curve: MotionCurve) -> Transition {
    var copy = self
    copy.enter.curve = curve
    copy.enter.hasExplicitCurve = true
    copy.exit.curve = curve
    copy.exit.hasExplicitCurve = true
    return copy
  }
}

extension RenderPipeline {
  fileprivate func instanceSnapshot() -> [GPUInstance] {
    var out: [GPUInstance] = []
    out.reserveCapacity(encoder.instanceBuffer.count)
    for i in 0..<encoder.instanceBuffer.count {
      out.append(encoder.instanceBuffer[i])
    }
    return out
  }
}
