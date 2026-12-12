import SerenaCore
import SerenaHostSPI
import SerenaImage
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Phase 37 Expressive Effects, Physical Glass & AnimatedSymbolView UI")
struct Phase37ExpressiveEffectsUITests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("ABI & Environment size invariants remain strictly preserved")
  func sizeInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<GlobalsUniform>.size == 32)
    #expect(MemoryLayout<GPUEffectPayload>.size == 256)
  }

  @Test("GlassEffectContainer(spacing: 16) emits smin smooth-union payloads & tracks pointer")
  @AppActor
  func glassEffectContainerSmoothUnionAndPointer() async throws {
    let view = ZStack {
      HStack(spacing: 0) {
        Box().frame(width: 150, height: 180).background(.red)
        Box().frame(width: 150, height: 180).background(.blue)
      }
      GlassEffectContainer(spacing: 16) {
        Text("Pill A")
          .padding(10)
          .frame(width: 120, height: 44)
          .glassEffect(.regular.tint(.cyan).interactive())
          .id("pill-a")
        Text("Pill B")
          .padding(10)
          .frame(width: 120, height: 44)
          .glassEffect(.regular.tint(.purple).interactive())
          .id("pill-b")
      }
    }

    let host = await SerenaAppHost.start(
      root: view, width: 300, height: 180, theme: .dark, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0.0)
    _ = try await host.pipeline.renderFrame(at: 0.0)

    let payloads0 = await host.pipeline.lastEffectPayloads
    let paired = payloads0.filter {
      $0.kind == .liquidGlass && $0.siblingRect.z > 0.0 && $0.params.y > 0.0
    }
    #expect(paired.count == 1)
    #expect(paired[0].params.y >= 16.0)
    let fb0 = await host.pipeline.framebuffer()

    // Dispatch pointer move -> updates interactive specular without requiring new UI state!
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(150, 60),
          button: nil,
          phase: .moved,
          clickCount: 0,
          modifiers: [],
          timestamp: 0.016
        )
      ),
      at: 0.016
    )
    _ = try await host.pipeline.renderFrame(at: 0.016)
    let payloads1 = await host.pipeline.lastEffectPayloads
    let fb1 = await host.pipeline.framebuffer()
    #expect(payloads1.first?.params.z ?? -1.0 >= 0.0)
    #expect(fb1.bytes != fb0.bytes)
  }

  @Test(
    "Declarative expressive effect modifiers, LiveWaveformView, and live bindings lower & render")
  @AppActor
  func expressiveModifiersAndLiveWaveformLowering() async throws {
    let bars = LiveBars(levels: [0.2, 0.6, 0.9, 0.4, 0.8, 1.0, 0.5, 0.3])
    let liveScale = Live<SIMD2<Float>>(SIMD2(1.0, 1.0))
    let liveRot = Live<Float>(0.0)
    let liveRadii = Live<SIMD4<Float>>(SIMD4(repeating: 8.0))
    let liveBlur = Live<Float>(0.0)
    let liveU = LiveUniforms(SIMD4(0.5, 0.5, 1.0, 0.0))

    let view = VStack(spacing: 8) {
      MeshGradient(colors: [.red, .blue, .green, .yellow], speed: 1.0)
        .frame(width: 80, height: 30)
      Box().frame(width: 60, height: 24).background(.indigo)
        .glowEffect(color: .cyan, radius: 12, style: .neon)
      Box().frame(width: 60, height: 24).background(.orange)
        .pulseEffect(color: .yellow, radius: 14, speed: 1.2, style: .radar)
      Box().frame(width: 60, height: 24).background(.teal)
        .shimmerEffect(color: .white, speed: 1.0, angle: 0.4)
      Box().frame(width: 60, height: 24).background(.gray)
        .grainEffect(intensity: 0.2)
      Box().frame(width: 60, height: 24)
        .shaderEffect(ShaderEffectSpec(color0: .red, color1: .blue, liveUniforms: liveU))
      Box().frame(width: 60, height: 24)
        .layerEffect(LayerEffectSpec(intensity: 0.5, blurRadius: 4.0, color0: .purple))
      LiveWaveformView(bars: bars, color: .cyan, secondaryColor: .pink, barCount: 16)
        .frame(width: 128, height: 32)
      Box().frame(width: 40, height: 20).background(.mint)
        .liveScale(liveScale)
        .liveRotation(liveRot)
        .liveCornerRadii(liveRadii)
        .liveBlur(liveBlur)
    }

    let host = await SerenaAppHost.start(
      root: view, width: 220, height: 360, theme: .dark, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0.0)
    _ = try await host.pipeline.renderFrame(at: 0.25)

    let kinds = Set(await host.pipeline.lastEffectPayloads.map(\.kind))
    #expect(kinds.contains(.meshGradient))
    #expect(kinds.contains(.glow))
    #expect(kinds.contains(.pulse))
    #expect(kinds.contains(.shimmer))
    #expect(kinds.contains(.grain))
    #expect(kinds.contains(.custom))
    #expect(kinds.contains(.audioBars))
    #expect(await host.pipeline.hasActiveAnimations == true)
  }

  @Test("AnimatedSymbolView built-in SMIL symbols and Image(animatedSVG:) advance frames cleanly")
  @AppActor
  func animatedSymbolViewFramesAdvance() async throws {
    for sym in BuiltInAnimatedSymbol.allCases {
      let v0 = AnimatedSymbolView(symbol: sym, size: 28, color: .white, time: 0.0)
      let v1 = v0.atTime(0.35)
      #expect(v0.frameState == .moving)
      let f0 = try #require(v0.rasterizeFrame())
      let f1 = try #require(v1.rasterizeFrame())
      #expect(f0.framebuffer.bytes != f1.framebuffer.bytes)
    }

    let img0 = try #require(
      Image(animatedSVG: BuiltInAnimatedSymbol.spinner.svgMarkup, name: "spin", size: 28, time: 0.0)
    )
    let img1 = try #require(
      Image(animatedSVG: BuiltInAnimatedSymbol.spinner.svgMarkup, name: "spin", size: 28, time: 0.4)
    )
    #expect(img0.framebuffer.bytes != img1.framebuffer.bytes)

    let host = await SerenaAppHost.start(
      root: AnimatedSymbolView(symbol: .spinner, size: 32, color: .cyan, time: 0.2),
      width: 64, height: 64, theme: .dark, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0.0)
    _ = try await host.pipeline.renderFrame(at: 0.0)
    let fb = await host.pipeline.framebuffer()
    #expect(fb.bytes.contains { $0 > 0 })
  }

  @Test("Blocker 5 UI: GlassEffectContainer tracks Sibling 2 hover & respects isolated siblings")
  @AppActor
  func glassEffectContainerSibling2HoverAndIsolationUI() async throws {
    let view = GlassEffectContainer(spacing: 16) {
      HStack(spacing: 12) {
        Text("A").frame(width: 90, height: 36).glassEffect(.regular)
        Text("B").frame(width: 90, height: 36).glassEffect(.regular.interactive())
      }
    }
    let host = await SerenaAppHost.start(
      root: view, width: 240, height: 80, theme: .dark, preferNativeWebGPU: false
    )
    _ = await host.commit(at: 0.0)
    // Hover near right side of Sibling 2 (B) -> union UV x should be > 0.8.
    try await host.dispatch(
      .pointer(
        PointerEvent(
          position: SIMD2(180, 18), button: nil, phase: .moved,
          clickCount: 0, modifiers: [], timestamp: 0.016
        )
      ),
      at: 0.016
    )
    _ = try await host.pipeline.renderFrame(at: 0.016)
    let payloads = await host.pipeline.lastEffectPayloads
    #expect(payloads.count == 1)
    #expect(payloads[0].siblingRect.z > 0.0)
    #expect(payloads[0].params.z > 0.8 && payloads[0].params.z <= 1.0)
  }
}
