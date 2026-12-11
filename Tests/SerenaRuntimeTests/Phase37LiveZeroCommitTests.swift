import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@Suite("Phase 37 Zero-Commit Live<T>, LiveUniforms, LiveBars & Pointer Specular")
struct Phase37LiveZeroCommitTests {
  init() { ensureTestGPUBackendRegistered() }

  private func makeLiveSceneRoot(
    liveScale: Live<SIMD2<Float>>,
    liveRot: Live<Float>,
    liveRadii: Live<SIMD4<Float>>,
    liveBlur: Live<Float>,
    liveUniforms: LiveUniforms,
    liveBars: LiveBars
  ) -> NodeDescriptor {
    var boxStyle = CompactStyle()
    boxStyle.width = .points(80)
    boxStyle.height = .points(60)
    var waveStyle = CompactStyle()
    waveStyle.width = .points(128)
    waveStyle.height = .points(40)
    var rootStyle = CompactStyle()
    rootStyle.display = .flex
    rootStyle.direction = .column
    rootStyle.rowGap = 12
    rootStyle.width = .points(240)
    rootStyle.height = .points(160)

    let boxNode = NodeDescriptor(
      id: 2,
      style: boxStyle,
      visual: NodeVisual(
        background: .blue,
        cornerRadii: SIMD4(repeating: 4.0),
        liveScale: liveScale,
        liveRotation: liveRot,
        liveCornerRadii: liveRadii,
        liveBlur: liveBlur,
        effectSpec: NodeEffectSpec(
          kind: .glow, phase: .draw, intensity: 1.0, radius: 8.0,
          color0: .cyan, liveUniforms: liveUniforms
        )
      )
    )
    let waveNode = NodeDescriptor(
      id: 3,
      style: waveStyle,
      visual: NodeVisual(
        effectSpec: NodeEffectSpec(
          kind: .audioBars, phase: .draw, style: 16, intensity: 1.0,
          color0: .mint, color1: .purple, liveBars: liveBars
        )
      )
    )
    return NodeDescriptor(id: 1, style: rootStyle, children: [boxNode, waveNode])
  }

  @Test("60+ extended Live, LiveUniforms, and LiveBars mutations require 0 @AppActor commits")
  @AppActor
  func extendedLiveBindingsZeroAppCommits() async throws {
    let pipeline = await RenderPipeline(
      width: 240, height: 160, clearColor: .black, preferNativeWebGPU: false
    )
    let session = AppSession(pipeline: pipeline, clearColor: .black)

    let liveScale = Live<SIMD2<Float>>(SIMD2(1.0, 1.0))
    let liveRot = Live<Float>(0.0)
    let liveRadii = Live<SIMD4<Float>>(SIMD4(repeating: 4.0))
    let liveBlur = Live<Float>(0.0)
    let liveUniforms = LiveUniforms(SIMD4(1.0, 0.0, 1.0, 8.0))
    let liveBars = LiveBars(levels: [0.2, 0.4, 0.6, 0.8])

    let wakeCount = Atomic<Int>(0)
    await session.setLiveWakeHandler {
      wakeCount.wrappingAdd(1, ordering: .relaxed)
    }

    let root = makeLiveSceneRoot(
      liveScale: liveScale, liveRot: liveRot, liveRadii: liveRadii,
      liveBlur: liveBlur, liveUniforms: liveUniforms, liveBars: liveBars
    )
    _ = await session.commit(root: root, viewport: SIMD2(240, 160), at: 0.0)
    #expect(session.commitCount == 1)

    _ = try await pipeline.renderFrame(at: 0.0)
    let initialFB = await pipeline.framebuffer()

    for step in 1...12 {
      let f = Float(step) / 12.0
      liveScale.set(SIMD2(1.0 + f * 0.25, 1.0 - f * 0.15))
      liveRot.set(f * 0.6)
      liveRadii.set(SIMD4(repeating: 4.0 + f * 16.0))
      liveBlur.set(f * 6.0)
      liveUniforms.set(SIMD4(1.0, 0.0, 0.5 + f, 8.0 + f * 10.0))
      var bars = InlineArray<16, Float>(repeating: 0.0)
      for i in 0..<16 {
        bars[i] = min(max(0.1 + f * Float(i + 1) / 18.0, 0.0), 1.0)
      }
      liveBars.set(bars)
      _ = try await pipeline.renderFrame(at: Double(step) * (1.0 / 60.0))
    }

    #expect(session.commitCount == 1)
    #expect(wakeCount.load(ordering: .acquiring) >= 72)

    let finalFB = await pipeline.framebuffer()
    #expect(finalFB.bytes != initialFB.bytes)

    let payloads = await pipeline.lastEffectPayloads
    #expect(payloads.count == 2)
    #expect(payloads[0].kind == .glow)
    #expect(abs(payloads[0].timing.y - 1.5) < 1e-4)
    #expect(payloads[1].kind == .audioBars)
    #expect(payloads[1].bars3.w > 0.9)
  }

  @Test("RenderPipeline.setPointerPosition updates interactive LiquidGlass specular with 0 commits")
  @AppActor
  func pointerPositionUpdatesGlassWithoutCommit() async throws {
    let pipeline = await RenderPipeline(
      width: 200, height: 120, clearColor: .blue, preferNativeWebGPU: false
    )
    let session = AppSession(pipeline: pipeline, clearColor: .blue)

    var pillStyle = CompactStyle()
    pillStyle.width = .points(140)
    pillStyle.height = .points(60)
    let glassNode = NodeDescriptor(
      id: 1,
      style: pillStyle,
      visual: NodeVisual(
        cornerRadii: SIMD4(repeating: -24),
        effectSpec: NodeEffectSpec(
          kind: .liquidGlass,
          phase: .backdrop,
          intensity: 1.0,
          radius: 8.0,
          param0: 14.0,
          color0: Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.2),
          color1: .white,
          isInteractiveGlass: true
        )
      )
    )
    _ = await session.commit(root: glassNode, viewport: SIMD2(200, 120), at: 0.0)
    #expect(session.commitCount == 1)

    await pipeline.setPointerPosition(SIMD2(20, 20))
    _ = try await pipeline.renderFrame(at: 0.016)
    let fbA = await pipeline.framebuffer()
    let pA = await pipeline.lastEffectPayloads

    await pipeline.setPointerPosition(SIMD2(120, 45))
    _ = try await pipeline.renderFrame(at: 0.032)
    let fbB = await pipeline.framebuffer()
    let pB = await pipeline.lastEffectPayloads

    #expect(session.commitCount == 1)
    #expect(pA.count == 1 && pB.count == 1)
    #expect(pA[0].params.z < 0.2 && pB[0].params.z > 0.7)
    #expect(fbA.bytes != fbB.bytes)
  }

  @Test(
    "Blocker 5a: Glass pairing honors Sibling 2 interactivity and isolates differing clips/layers")
  @AppActor
  func glassPairingSibling2AndLayerIsolation() async throws {
    let pipeline = await RenderPipeline(
      width: 600, height: 400, clearColor: .black, preferNativeWebGPU: false
    )
    let session = AppSession(pipeline: pipeline, clearColor: .black)
    let containerID = NodeID(rawValue: 900)

    func makeGlassSpec(interactive: Bool, spacing: Float = 16.0) -> NodeEffectSpec {
      NodeEffectSpec(
        kind: .liquidGlass, phase: .backdrop, intensity: 1.0, radius: 8.0, param0: 12.0,
        color0: Color.srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.2),
        color1: .white, glassContainerID: containerID,
        glassContainerSpacing: spacing, isInteractiveGlass: interactive
      )
    }

    var pillStyle = CompactStyle()
    pillStyle.width = .points(100)
    pillStyle.height = .points(40)
    var rowStyle = CompactStyle()
    rowStyle.direction = .row
    rowStyle.columnGap = 12
    let pairRoot = NodeDescriptor(
      id: containerID,
      style: rowStyle,
      children: [
        NodeDescriptor(
          id: NodeID(rawValue: 901), style: pillStyle,
          visual: NodeVisual(effectSpec: makeGlassSpec(interactive: false))
        ),
        NodeDescriptor(
          id: NodeID(rawValue: 902), style: pillStyle,
          visual: NodeVisual(effectSpec: makeGlassSpec(interactive: true))
        ),
      ]
    )
    _ = await session.commit(root: pairRoot, viewport: SIMD2(300, 200), scale: 2.0, at: 0.0)
    await pipeline.setPointerPosition(SIMD2(190, 20))
    _ = try await pipeline.renderFrame(at: 0.016)
    let pairPayloads = await pipeline.lastEffectPayloads
    #expect(pairPayloads.count == 1)
    #expect(pairPayloads[0].siblingRect.z > 0.0)
    #expect(pairPayloads[0].params.z > 0.85 && pairPayloads[0].params.z <= 1.0)

    // Sibling 2 inside an isolated layer or differing clip must NOT pair/corrupt Sibling 1.
    let isolatedRoot = NodeDescriptor(
      id: NodeID(rawValue: 910),
      style: rowStyle,
      children: [
        NodeDescriptor(
          id: NodeID(rawValue: 911), style: pillStyle,
          visual: NodeVisual(effectSpec: makeGlassSpec(interactive: true))
        ),
        NodeDescriptor(
          id: NodeID(rawValue: 912), style: pillStyle,
          visual: NodeVisual(opacity: 0.6, clipToBounds: true, layerIsolation: true),
          children: [
            NodeDescriptor(
              id: NodeID(rawValue: 913), style: pillStyle,
              visual: NodeVisual(effectSpec: makeGlassSpec(interactive: true))
            )
          ]
        ),
      ]
    )
    _ = await session.commit(root: isolatedRoot, viewport: SIMD2(300, 200), scale: 2.0, at: 0.032)
    _ = try await pipeline.renderFrame(at: 0.032)
    let isoPayloads = await pipeline.lastEffectPayloads
    #expect(isoPayloads.count == 2)
    #expect(isoPayloads[0].siblingRect.z == 0.0 && isoPayloads[1].siblingRect.z == 0.0)
  }

  @Test(
    "Blocker 5b: Interactive glass in scaled/rotated container maps pointer via inverse transform")
  @AppActor
  func glassInteractiveTransformedContainerPointerUV() async throws {
    let pipeline = await RenderPipeline(
      width: 600, height: 400, clearColor: .black, preferNativeWebGPU: false
    )
    let session = AppSession(pipeline: pipeline, clearColor: .black)
    var boxStyle = CompactStyle()
    boxStyle.width = .points(100)
    boxStyle.height = .points(100)
    let transformedRoot = NodeDescriptor(
      id: NodeID(rawValue: 920),
      style: boxStyle,
      visual: NodeVisual(scale: SIMD2(2.0, 2.0), rotationRadians: Float.pi / 2.0),
      children: [
        NodeDescriptor(
          id: NodeID(rawValue: 921),
          style: boxStyle,
          visual: NodeVisual(
            effectSpec: NodeEffectSpec(
              kind: .liquidGlass, phase: .backdrop, intensity: 1.0, radius: 8.0,
              param0: 12.0, color0: .white.opacity(0.2), isInteractiveGlass: true
            )
          )
        )
      ]
    )
    _ = await session.commit(root: transformedRoot, viewport: SIMD2(300, 200), scale: 2.0, at: 0.0)
    // Scale 2x around center (50, 50) then rotate +90deg maps local (90, 50) -> world (50, 130).
    await pipeline.setPointerPosition(SIMD2(50, 130))
    _ = try await pipeline.renderFrame(at: 0.016)
    let xformPayloads = await pipeline.lastEffectPayloads
    #expect(xformPayloads.count == 1)
    #expect(abs(xformPayloads[0].params.z - 0.9) < 0.03)
    #expect(abs(xformPayloads[0].params.w - 0.5) < 0.03)
  }

  @Test("Cleanup 5: Shimmer liveUniforms.w keeps normalized bandWidth without scale multiplication")
  @AppActor
  func shimmerLiveBandWidthNotScaledByHiDPI() async throws {
    let pipeline = await RenderPipeline(
      width: 240, height: 120, clearColor: .black, preferNativeWebGPU: false
    )
    let session = AppSession(pipeline: pipeline, clearColor: .black)
    let liveU = LiveUniforms(SIMD4(1.0, 0.3, 0.7, 0.35))
    var style = CompactStyle()
    style.width = .points(100)
    style.height = .points(40)
    let node = NodeDescriptor(
      id: NodeID(rawValue: 950),
      style: style,
      visual: NodeVisual(
        effectSpec: NodeEffectSpec(
          kind: .shimmer, phase: .draw, intensity: 0.5, radius: 0.25,
          liveUniforms: liveU
        )
      )
    )
    _ = await session.commit(root: node, viewport: SIMD2(120, 60), scale: 2.0, at: 0.0)
    _ = try await pipeline.renderFrame(at: 0.016)
    let payloads = await pipeline.lastEffectPayloads
    #expect(payloads.count == 1)
    #expect(abs(payloads[0].timing.z - 0.35) < 1e-4)
  }
}
