import SerenaCore
import SerenaGPU
import SerenaRender
import Testing

@Suite("SerenaGPU Shaders & Variant State Machine")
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
}
