import SerenaCore
import SerenaGPU
import SerenaMotion
import SerenaRender
import Testing

@Suite("SerenaGPU Shaders, Variant State Machine & Analytic Springs")
struct SerenaGPUTests {
  // MARK: - Shader ABI & Composition

  @Test("ShaderABIValidator proves exact Swift/WGSL ABI lockstep across all GPU structs")
  func shaderABIValidation() {
    let report = ShaderABIValidator.validateAll()
    #expect(report.isValid, "ABI failures: \(report.failures)")
    #expect(report.failures.isEmpty)

    #expect(MemoryLayout<GPUInstance>.size == 128)
    #expect(MemoryLayout<GPUInstance>.stride == 128)
    #expect(MemoryLayout<GlobalsUniform>.size == 32)
    #expect(MemoryLayout<GlobalsUniform>.stride == 32)
    #expect(MemoryLayout<GPUSpringTrack>.size == 48)
    #expect(MemoryLayout<GPUSpringTrack>.stride == 48)
    #expect(MemoryLayout<GPUSpringNode>.size == 144)
    #expect(MemoryLayout<GPUSpringNode>.stride == 144)
  }

  @Test("ShaderABICheck.verify validates GPUInstance, GlobalsUniform, and reports mismatches")
  func shaderABICheckVerificationAndDiagnostics() {
    let instanceCheck = ShaderABICheck.verify(
      GPUInstance.self,
      expectedBytes: 128,
      expectedAlignment: 16
    )
    #expect(instanceCheck.isValid)
    #expect(instanceCheck.diagnostic == nil)
    #expect(instanceCheck.typeName == "GPUInstance")
    #expect(instanceCheck.actualSize == 128)
    #expect(instanceCheck.actualStride == 128)
    #expect(instanceCheck.actualAlignment == 16)
    #expect(instanceCheck.provenance.fileID.contains("SerenaGPUTests.swift"))
    #expect(instanceCheck.provenance.line > 0)

    let globalsCheck = ShaderABICheck.verify(
      GlobalsUniform.self,
      expectedBytes: 32,
      expectedAlignment: 16
    )
    #expect(globalsCheck.isValid)
    #expect(globalsCheck.diagnostic == nil)

    let sizeMismatch = ShaderABICheck.verify(
      GPUInstance.self,
      expectedBytes: 64,
      expectedAlignment: 16
    )
    #expect(!sizeMismatch.isValid)
    let sizeDiag = sizeMismatch.diagnostic ?? ""
    #expect(sizeDiag.contains("GPUInstance"))
    #expect(sizeDiag.contains("size 128 != expected 64"))
    #expect(sizeDiag.contains("stride 128 != expected 64"))
    #expect(sizeDiag.contains("SerenaGPUTests.swift"))

    let alignMismatch = ShaderABICheck.verify(
      GlobalsUniform.self,
      expectedBytes: 32,
      expectedAlignment: 32
    )
    #expect(!alignMismatch.isValid)
    let alignDiag = alignMismatch.diagnostic ?? ""
    #expect(alignDiag.contains("GlobalsUniform"))
    #expect(alignDiag.contains("alignment 16 != expected 32"))
  }

  @Test("ShaderComposer builds Classic, Windfoil, LCD dual-source, and kind-pinned variants")
  func shaderComposerVariants() {
    let classic = ShaderComposer.classicWGSL()
    #expect(classic.contains("fn clip_alpha_stops("))
    #expect(classic.contains("fn base_vs(i: In) -> Out"))
    #expect(!classic.contains("fn outline_coverage("))

    let windfoil = ShaderComposer.windfoilWGSL()
    #expect(windfoil.contains("fn outline_coverage("))
    #expect(windfoil.contains("cov = outline_glyph(i, screen);"))
    #expect(windfoil.contains("const OUTLINE_SUBPIXEL: bool = false;"))
    #expect(!windfoil.contains("enable dual_source_blending;"))

    let lcd = ShaderComposer.lcdDualSourceWGSL()
    #expect(lcd.hasPrefix("enable dual_source_blending;\n"))
    #expect(lcd.contains("const OUTLINE_SUBPIXEL: bool = true;"))
    #expect(lcd.contains("fn fs_premul(i: Out) -> vec4<f32> {"))
    #expect(lcd.contains("fn fs(i: Out) -> DualOut {"))

    for kind in [PrimitiveKind.rect, .shadow, .glyph] {
      let pinned = ShaderComposer.pinnedKindWGSL(for: kind)
      #expect(pinned != nil)
      #expect(pinned?.contains("const PINNED_KIND: f32 = \(Int(kind.rawValue)).0;") == true)
      #expect(pinned?.contains("const PINNED_KIND: f32 = -1.0;") == false)
    }
    #expect(ShaderComposer.pinnedKindWGSL(for: .triangle) == nil)
    #expect(ShaderComposer.pinnedKindWGSL(for: .layer) == nil)

    let withSprings = ShaderComposer.withSpringsWGSL()
    #expect(withSprings.contains("fn vs_springs("))
    #expect(withSprings.contains("g.split_time"))

    let backdrop = ShaderComposer.backdropCompositeWGSL()
    #expect(backdrop.contains("fn sd_rounded("))
    #expect(backdrop.contains("var blurred: texture_2d<f32>;"))
  }

  // MARK: - ShaderVariantMachine & PinnedSpanPlanner

  @Test("ShaderVariantMachine transitions classic -> windfoil -> lcd and rejects stale attempts")
  func shaderVariantMachineTransitionsAndFencing() {
    var state: ShaderVariantMachine.State = .classic
    var seq = AttemptSequence()

    // Request outlines -> starts Windfoil build with attempt 1.
    let e1 = ShaderVariantMachine.step(state: &state, sequence: &seq, event: .outlinesRequested)
    let attempt1 = Attempt(rawValue: 1)
    #expect(state == .buildingWindfoil(attempt: attempt1, pendingLCD: false))
    #expect(e1 == .one(.compileWindfoil(attempt: attempt1)))
    #expect(state.activeVariant == .classic)
    #expect(state.outlineSupport == .untried)

    // Stale attempt 99 must be ignored cleanly without changing state.
    let stale = ShaderVariantMachine.step(
      state: &state, sequence: &seq,
      event: .windfoilBuilt(attempt: Attempt(rawValue: 99), source: .compiledWGSL)
    )
    #expect(stale == .none)
    #expect(state == .buildingWindfoil(attempt: attempt1, pendingLCD: false))

    // Matching attempt promotes to Windfoil.
    let e2 = ShaderVariantMachine.step(
      state: &state, sequence: &seq,
      event: .windfoilBuilt(attempt: attempt1, source: .precompiled)
    )
    #expect(state == .windfoil(source: .precompiled, lcdRefused: false))
    #expect(e2 == .one(.adoptWindfoil(source: .precompiled)))
    #expect(state.activeVariant == .windfoil)
    #expect(state.outlineSupport == .drawn)

    // Request LCD -> compiles under attempt 2.
    let e3 = ShaderVariantMachine.step(state: &state, sequence: &seq, event: .lcdRequested)
    let attempt2 = Attempt(rawValue: 2)
    #expect(state == .buildingLCD(source: .precompiled, attempt: attempt2))
    #expect(e3 == .one(.compileLCD(attempt: attempt2)))

    // Stale LCD failure with attempt 1 is ignored.
    let staleLCD = ShaderVariantMachine.step(
      state: &state, sequence: &seq, event: .lcdFailed(attempt: attempt1, reason: "stale")
    )
    #expect(staleLCD == .none)
    #expect(state == .buildingLCD(source: .precompiled, attempt: attempt2))

    // Matching attempt 2 promotes to LCD.
    let e4 = ShaderVariantMachine.step(
      state: &state, sequence: &seq, event: .lcdBuilt(attempt: attempt2)
    )
    #expect(state == .lcd(source: .precompiled))
    #expect(e4 == .one(.adoptLCD))
    #expect(state.activeVariant == .lcdDualSource)
  }

  @Test("ShaderVariantMachine handles chained LCD build, sticky refusal, and device reset fencing")
  func shaderVariantMachineFallbacksAndReset() {
    var state: ShaderVariantMachine.State = .classic
    var seq = AttemptSequence()

    // Request LCD straight from Classic: builds Windfoil with pendingLCD = true.
    let e1 = ShaderVariantMachine.step(state: &state, sequence: &seq, event: .lcdRequested)
    let windfoilAttempt = Attempt(rawValue: 1)
    #expect(state == .buildingWindfoil(attempt: windfoilAttempt, pendingLCD: true))
    #expect(e1 == .one(.compileWindfoil(attempt: windfoilAttempt)))

    // Device reset invalidates in-flight attempt 1.
    let resetEffects = ShaderVariantMachine.step(state: &state, sequence: &seq, event: .deviceReset)
    #expect(state == .classic)
    #expect(resetEffects == .one(.resetPipelines))

    // Late arrival from pre-reset attempt 1 is ignored.
    let postReset = ShaderVariantMachine.step(
      state: &state, sequence: &seq,
      event: .windfoilBuilt(attempt: windfoilAttempt, source: .compiledWGSL)
    )
    #expect(postReset == .none)
    #expect(state == .classic)

    // Refused Windfoil transitions to `.unavailable` and stays sticky until reset.
    let e2 = ShaderVariantMachine.step(state: &state, sequence: &seq, event: .outlinesRequested)
    guard case .one(.compileWindfoil(let failAttempt)) = e2 else {
      Issue.record("Expected compileWindfoil effect")
      return
    }
    let e3 = ShaderVariantMachine.step(
      state: &state, sequence: &seq,
      event: .windfoilFailed(attempt: failAttempt, reason: "driver rejected")
    )
    #expect(state == .unavailable(reason: "driver rejected"))
    #expect(state.outlineSupport == .unavailable)
    #expect(e3 == .one(.fallbackToClassic(reason: "driver rejected")))
    #expect(
      ShaderVariantMachine.step(state: &state, sequence: &seq, event: .outlinesRequested) == .none)
  }

  @Test("PinnedSpanPlanner splits long homogeneous spans and keeps alternating spans single-draw")
  func pinnedSpanPlannerHeuristics() {
    let rect = GPUInstance.roundedRect(rect: SIMD4(0, 0, 20, 20), fill: .white)
    let shadow = GPUInstance.shadow(rect: SIMD4(0, 0, 20, 20), color: .black, sigma: 4)
    let glyph = GPUInstance(
      rect: SIMD4(0, 0, 12, 16),
      fill: Color.white.simd,
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1)
    )

    // 1. Homogeneous run of 10 rects + 10 shadows + 10 glyphs (3 runs, avg 10 >= 8) -> split!
    let grouped =
      Array(repeating: rect, count: 10) + Array(repeating: shadow, count: 10)
      + Array(repeating: glyph, count: 10)
    let groupedFew = PinnedSpanPlanner.fewRuns(instances: grouped.span, range: 0..<grouped.count)
    #expect(groupedFew)
    let groupedPlan = PinnedSpanPlanner.plan(instances: grouped.span, range: 0..<grouped.count)
    #expect(groupedPlan.usesPinnedSplit)
    #expect(groupedPlan.drawCallCount == 3)
    if case .pinnedRuns(let runs) = groupedPlan {
      #expect(runs[0] == PinnedDrawRun(start: 0, end: 10, pipeline: .pinned(.rect)))
      #expect(runs[1] == PinnedDrawRun(start: 10, end: 20, pipeline: .pinned(.shadow)))
      #expect(runs[2] == PinnedDrawRun(start: 20, end: 30, pipeline: .pinned(.glyph)))
    }

    // 2. Alternating rect/glyph tokens (30 runs, avg 1 < 8) -> single general uber draw!
    var alternating: [GPUInstance] = []
    for _ in 0..<15 {
      alternating.append(rect)
      alternating.append(glyph)
    }
    let altFew = PinnedSpanPlanner.fewRuns(
      instances: alternating.span, range: 0..<alternating.count)
    #expect(!altFew)
    let altPlan = PinnedSpanPlanner.plan(instances: alternating.span, range: 0..<alternating.count)
    #expect(!altPlan.usesPinnedSplit)
    #expect(altPlan == .singleUber(0..<30))

    // 3. Layer targets and LCD dual-source never split onto pinned pipelines.
    let layerPlan = PinnedSpanPlanner.plan(
      instances: grouped.span, range: 0..<grouped.count, isMainFrameTarget: false
    )
    #expect(layerPlan == .singleUber(0..<grouped.count))
    let lcdPlan = PinnedSpanPlanner.plan(
      instances: grouped.span, range: 0..<grouped.count, isLCDDualSource: true
    )
    #expect(lcdPlan == .singleUber(0..<grouped.count))
  }

  // MARK: - Analytic GPU Springs

  @Test("GPUSpringTrack matches SerenaMotion.Spring across all 3 damping regimes and large uptime")
  func gpuSpringTrackDampingRegimeParity() {
    let cases: [(name: String, bounce: Double, expectedKind: UInt32, tolerance: Double)] = [
      ("underdamped", 0.35, 1, 1e-3),
      ("critical", 0.0, 2, 1e-3),
      ("overdamped", -0.45, 3, 2e-3),
      ("near-critical-overdamped", -0.05, 3, 5e-3),
    ]
    let startTime = 86_400.125  // 24 hours of uptime tests splitTime precision!

    for item in cases {
      let spring = Spring(duration: 0.42, bounce: item.bounce)
      let track = GPUSpringTrack(
        spring: spring,
        startTime: startTime,
        from: -120.0,
        target: 80.0,
        initialVelocity: 340.0,
        epsilon: 0.001
      )
      #expect(track.kind == item.expectedKind, "Regime \(item.name) kind mismatch")
      #expect(track.duration > 0.0)
      #expect(track.settleAt > startTime)

      // Compare CPU `Spring.sample` vs GPU `GPUSpringTrack.sample` across the active curve.
      for step in 0...24 {
        let elapsed = Double(step) * 0.035
        let t = startTime + elapsed
        let gpu = track.sample(at: t)
        let cpu = spring.sample(from: -120.0, to: 80.0, initialVelocity: 340.0, elapsed: elapsed)
        if elapsed < Double(track.duration) - 1e-3 {
          #expect(
            abs(gpu.value - cpu.value) <= item.tolerance,
            "\(item.name) value drift at elapsed \(elapsed): gpu=\(gpu.value) cpu=\(cpu.value)"
          )
          #expect(
            abs(gpu.velocity - cpu.velocity) <= item.tolerance * 25.0,
            "\(item.name) velocity drift at elapsed \(elapsed): gpu=\(gpu.velocity) cpu=\(cpu.velocity)"
          )
        }
      }

      // Past settleAt, GPU track clamps exactly to target with zero velocity, and CPU is within tail eps.
      let settled = track.sample(at: track.settleAt + 0.05)
      #expect(settled.value == 80.0)
      #expect(settled.velocity == 0.0)
      let cpuTail = spring.sample(
        from: -120.0, to: 80.0, initialVelocity: 340.0, elapsed: Double(track.duration) + 0.01
      )
      #expect(abs(cpuTail.value - 80.0) <= 0.002)
      #expect(abs(cpuTail.velocity) <= 0.02)
    }

    let constant = GPUSpringTrack.constant(42.0)
    #expect(constant.kind == 0)
    #expect(constant.settleAt == 0.0)
    #expect(constant.sample(at: 10.0).value == 42.0)
  }

  @Test("GPUSpringNode translates geometry and scales only color-bearing fields per PrimitiveKind")
  func gpuSpringNodeApplySemantics() {
    let node = GPUSpringNode(
      x: .constant(15.0),
      y: .constant(-8.0),
      opacity: .constant(0.5)
    )
    #expect(!node.isAnimating(at: 0.0))

    // Rect scales fill, border, and params.w (border_over opacity).
    var rect = GPUInstance.roundedRect(
      rect: SIMD4(10, 20, 100, 50),
      radius: 8,
      fill: Color(red: 1, green: 0, blue: 0, alpha: 1),
      border: Color(red: 0, green: 1, blue: 0, alpha: 1),
      borderWidth: 2
    )
    node.apply(to: &rect, at: 1.0)
    #expect(rect.rect == SIMD4(25, 12, 100, 50))
    #expect(rect.fill == SIMD4(0.5, 0, 0, 0.5))
    #expect(rect.border == SIMD4(0, 0.5, 0, 0.5))
    #expect(rect.params.w == 0.5)

    // Outline glyph shifts pen `radii.xy` and preserves non-color outline metadata in `border`!
    var outlineGlyph = GPUInstance(
      rect: SIMD4(40, 60, 16, 20),
      radii: SIMD4(42, 76, 0.02, 2.0),
      fill: SIMD4(1, 1, 1, 1),
      border: SIMD4(7, 0, 0.25, 0),
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0)
    )
    node.apply(to: &outlineGlyph, at: 1.0)
    #expect(outlineGlyph.rect.x == 55 && outlineGlyph.rect.y == 52)
    #expect(outlineGlyph.radii.x == 57 && outlineGlyph.radii.y == 68)
    #expect(outlineGlyph.border == SIMD4(7, 0, 0.25, 0))
    #expect(outlineGlyph.fill == SIMD4(0.5, 0.5, 0.5, 0.5))
  }
}
