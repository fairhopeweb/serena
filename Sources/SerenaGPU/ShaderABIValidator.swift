import SerenaRender

/// Result of validating Swift memory layouts against embedded WGSL declarations and constants.
package struct ShaderABIReport: Sendable, Equatable {
  package let failures: [String]
  package var isValid: Bool { failures.isEmpty }

  package init(failures: [String]) {
    self.failures = failures
  }
}

/// Validates compile-time/runtime lockstep between Swift ABI structs and embedded WGSL shaders.
package enum ShaderABIValidator {
  /// Runs all ABI layout, WGSL `@location(0..7)`, `KIND_*`, and composer anchor checks.
  package static func validateAll() -> ShaderABIReport {
    var failures: [String] = []
    validateGPUInstanceLayout(into: &failures)
    validateGlobalsUniformLayout(into: &failures)
    validateSpringLayouts(into: &failures)
    validateWGSLVertexLocations(into: &failures)
    validateWGSLKindConstants(into: &failures)
    validateComposerAnchors(into: &failures)
    return ShaderABIReport(failures: failures)
  }

  private static func check(_ condition: Bool, _ message: String, into failures: inout [String]) {
    if !condition {
      failures.append(message)
    }
  }

  private static func validateGPUInstanceLayout(into failures: inout [String]) {
    check(MemoryLayout<GPUInstance>.size == 128, "GPUInstance size != 128", into: &failures)
    check(MemoryLayout<GPUInstance>.stride == 128, "GPUInstance stride != 128", into: &failures)
    check(MemoryLayout<GPUInstance>.alignment == 16, "GPUInstance align != 16", into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.rect) == 0, "GPUInstance.rect != 0", into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.radii) == 16, "GPUInstance.radii != 16",
      into: &failures
    )
    check(
      MemoryLayout<GPUInstance>.offset(of: \.fill) == 32, "GPUInstance.fill != 32", into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.border) == 48, "GPUInstance.border != 48",
      into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.params) == 64, "GPUInstance.params != 64",
      into: &failures)
    check(MemoryLayout<GPUInstance>.offset(of: \.uv) == 80, "GPUInstance.uv != 80", into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.clip) == 96, "GPUInstance.clip != 96", into: &failures)
    check(
      MemoryLayout<GPUInstance>.offset(of: \.fade) == 112, "GPUInstance.fade != 112",
      into: &failures)
  }

  private static func validateGlobalsUniformLayout(into failures: inout [String]) {
    check(MemoryLayout<GlobalsUniform>.size == 32, "GlobalsUniform size != 32", into: &failures)
    check(MemoryLayout<GlobalsUniform>.stride == 32, "GlobalsUniform stride != 32", into: &failures)
    check(
      MemoryLayout<GlobalsUniform>.offset(of: \.viewport) == 0, "GlobalsUniform.viewport != 0",
      into: &failures)
    check(
      MemoryLayout<GlobalsUniform>.offset(of: \.splitTime) == 8, "GlobalsUniform.splitTime != 8",
      into: &failures)
    check(
      MemoryLayout<GlobalsUniform>.offset(of: \.flags) == 16, "GlobalsUniform.flags != 16",
      into: &failures)
  }

  private static func validateSpringLayouts(into failures: inout [String]) {
    check(MemoryLayout<GPUSpringTrack>.size == 48, "GPUSpringTrack size != 48", into: &failures)
    check(MemoryLayout<GPUSpringTrack>.stride == 48, "GPUSpringTrack stride != 48", into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.abcd) == 0, "GPUSpringTrack.abcd != 0",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.rates) == 16, "GPUSpringTrack.rates != 16",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.target) == 24, "GPUSpringTrack.target != 24",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.kind) == 28, "GPUSpringTrack.kind != 28",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.start) == 32, "GPUSpringTrack.start != 32",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.duration) == 40, "GPUSpringTrack.duration != 40",
      into: &failures)
    check(
      MemoryLayout<GPUSpringTrack>.offset(of: \.pad) == 44, "GPUSpringTrack.pad != 44",
      into: &failures)
    check(MemoryLayout<GPUSpringNode>.size == 144, "GPUSpringNode size != 144", into: &failures)
    check(MemoryLayout<GPUSpringNode>.stride == 144, "GPUSpringNode stride != 144", into: &failures)
    check(
      MemoryLayout<GPUSpringNode>.offset(of: \.x) == 0, "GPUSpringNode.x != 0", into: &failures)
    check(
      MemoryLayout<GPUSpringNode>.offset(of: \.y) == 48, "GPUSpringNode.y != 48", into: &failures)
    check(
      MemoryLayout<GPUSpringNode>.offset(of: \.opacity) == 96, "GPUSpringNode.opacity != 96",
      into: &failures)
  }

  private static func validateWGSLVertexLocations(into failures: inout [String]) {
    let expectedDecls: [(Int, String)] = [
      (0, "@location(0) rect: vec4<f32>,"),
      (1, "@location(1) radii: vec4<f32>,"),
      (2, "@location(2) fill: vec4<f32>,"),
      (3, "@location(3) border: vec4<f32>,"),
      (4, "@location(4) params: vec4<f32>,"),
      (5, "@location(5) uv: vec4<f32>,"),
      (6, "@location(6) clip: vec4<f32>,"),
      (7, "@location(7) fade: vec4<u32>,"),
    ]
    for (loc, decl) in expectedDecls {
      let count = ShaderComposer.countOccurrences(of: decl, in: ShadersWGSL.uberBaseWGSL)
      check(
        count == 1, "uberBaseWGSL missing unique @location(\(loc)) decl: \(decl)", into: &failures)
    }
    let globalsExpected = [
      "viewport: vec2<f32>,",
      "split_time: vec2<f32>,",
      "flags: vec4<f32>,",
    ]
    for field in globalsExpected {
      let count = ShaderComposer.countOccurrences(of: field, in: ShadersWGSL.uberBaseWGSL)
      check(count == 1, "uberBaseWGSL Globals missing \(field)", into: &failures)
    }
    let springTrackExpected = [
      "abcd: vec4<f32>,",
      "rates: vec2<f32>,",
      "goal: f32,",
      "kind: u32,",
      "start: vec2<f32>,",
      "duration: f32,",
      "pad: f32,",
    ]
    for field in springTrackExpected {
      let count = ShaderComposer.countOccurrences(of: field, in: ShadersWGSL.springsWGSL)
      check(count == 1, "springsWGSL SpringTrack missing \(field)", into: &failures)
    }
  }

  private static func validateWGSLKindConstants(into failures: inout [String]) {
    let table: [(String, PrimitiveKind)] = [
      ("KIND_RECT", .rect),
      ("KIND_SHADOW", .shadow),
      ("KIND_GLYPH", .glyph),
      ("KIND_INSET_SHADOW", .insetShadow),
      ("KIND_VERTICAL_GRADIENT", .verticalGradient),
      ("KIND_SEGMENT", .segment),
      ("KIND_TRIANGLE", .triangle),
      ("KIND_IMAGE", .image),
      ("KIND_LAYER", .layer),
      ("KIND_LAYER_END", .layerEnd),
      ("KIND_DASHED_BORDER", .dashedBorder),
      ("KIND_RADIAL_GRADIENT", .radialGradient),
      ("KIND_EFFECT", .effect),
      ("KIND_BACKDROP_BLUR", .backdropBlur),
    ]
    for (name, kind) in table {
      let decl = "const \(name): f32 = \(Int(kind.rawValue)).0;"
      let count = ShaderComposer.countOccurrences(of: decl, in: ShadersWGSL.uberBaseWGSL)
      check(count == 1, "uberBaseWGSL missing exact constant: \(decl)", into: &failures)
    }
  }

  private static func validateComposerAnchors(into failures: inout [String]) {
    let uber = ShadersWGSL.uberBaseWGSL
    check(
      ShaderComposer.countOccurrences(of: ShadersWGSL.glyphBranchAnchor, in: uber) == 1,
      "uberBaseWGSL missing unique glyphBranchAnchor",
      into: &failures
    )
    check(
      ShaderComposer.countOccurrences(of: ShadersWGSL.pinnedKindOffDecl, in: uber) == 1,
      "uberBaseWGSL missing unique pinnedKindOffDecl",
      into: &failures
    )
    check(
      ShaderComposer.countOccurrences(of: ShadersWGSL.fragmentEntryDecl, in: uber) == 1,
      "uberBaseWGSL missing unique fragmentEntryDecl",
      into: &failures
    )
    check(
      ShaderComposer.countOccurrences(
        of: ShadersWGSL.outlineSubpixelOffDecl, in: ShadersWGSL.outlineWGSL) == 1,
      "outlineWGSL missing unique outlineSubpixelOffDecl",
      into: &failures
    )
    for kind in ShaderComposer.pinnedKinds {
      check(
        ShaderComposer.pinnedKindWGSL(for: kind) != nil,
        "ShaderComposer.pinnedKindWGSL failed for \(kind)",
        into: &failures
      )
    }
  }
}
