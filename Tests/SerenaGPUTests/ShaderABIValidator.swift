import SerenaCore
import SerenaRender

@testable import SerenaGPU

/// Layout verification snapshot comparing a Swift ABI struct's `MemoryLayout` against expected
/// GPU shader byte size, stride, and alignment, with captured `SourceProvenance`.
internal struct ShaderABICheck: Sendable, Equatable {
  internal let typeName: String
  internal let expectedBytes: Int
  internal let expectedAlignment: Int
  internal let actualSize: Int
  internal let actualStride: Int
  internal let actualAlignment: Int
  internal let provenance: SourceProvenance

  internal var isValid: Bool {
    actualSize == expectedBytes
      && actualStride == expectedBytes
      && actualAlignment == expectedAlignment
  }

  internal var diagnostic: String? {
    guard !isValid else { return nil }
    var mismatches: [String] = []
    if actualSize != expectedBytes {
      mismatches.append("size \(actualSize) != expected \(expectedBytes)")
    }
    if actualStride != expectedBytes {
      mismatches.append("stride \(actualStride) != expected \(expectedBytes)")
    }
    if actualAlignment != expectedAlignment {
      mismatches.append("alignment \(actualAlignment) != expected \(expectedAlignment)")
    }
    return "\(typeName) shader ABI mismatch at \(provenance): \(mismatches.joined(separator: ", "))"
  }

  internal init(
    typeName: String,
    expectedBytes: Int,
    expectedAlignment: Int,
    actualSize: Int,
    actualStride: Int,
    actualAlignment: Int,
    provenance: SourceProvenance
  ) {
    self.typeName = typeName
    self.expectedBytes = expectedBytes
    self.expectedAlignment = expectedAlignment
    self.actualSize = actualSize
    self.actualStride = actualStride
    self.actualAlignment = actualAlignment
    self.provenance = provenance
  }

  /// Verifies `type`'s `MemoryLayout` size, stride, and alignment against expected shader ABI
  /// expectations without requiring Swift macros.
  internal static func verify<T>(
    _ type: T.Type,
    expectedBytes: Int,
    expectedAlignment: Int,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> ShaderABICheck {
    ShaderABICheck(
      typeName: String(describing: type),
      expectedBytes: expectedBytes,
      expectedAlignment: expectedAlignment,
      actualSize: MemoryLayout<T>.size,
      actualStride: MemoryLayout<T>.stride,
      actualAlignment: MemoryLayout<T>.alignment,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }
}

/// Result of validating Swift memory layouts against embedded WGSL declarations and constants.
internal struct ShaderABIReport: Sendable, Equatable {
  internal let failures: [String]
  internal var isValid: Bool { failures.isEmpty }

  internal init(failures: [String]) {
    self.failures = failures
  }
}

/// Validates compile-time/runtime lockstep between Swift ABI structs and embedded WGSL shaders.
internal enum ShaderABIValidator {
  /// Runs all ABI layout, WGSL `@location(0..7)`, `KIND_*`, and composer anchor checks.
  internal static func validateAll() -> ShaderABIReport {
    var failures: [String] = []
    validateGPUInstanceLayout(into: &failures)
    validateGlobalsUniformLayout(into: &failures)
    validateEffectPayloadLayout(into: &failures)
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

  private static func validateEffectPayloadLayout(into failures: inout [String]) {
    check(
      MemoryLayout<GPUEffectPayload>.size == 256, "GPUEffectPayload size != 256", into: &failures)
    check(
      MemoryLayout<GPUEffectPayload>.stride == 256, "GPUEffectPayload stride != 256",
      into: &failures)
    check(
      MemoryLayout<GPUEffectPayload>.alignment == 16, "GPUEffectPayload align != 16",
      into: &failures)
    let offsets: [(String, Int?, Int)] = [
      ("rect", MemoryLayout<GPUEffectPayload>.offset(of: \.rect), 0),
      ("radii", MemoryLayout<GPUEffectPayload>.offset(of: \.radii), 16),
      ("clip", MemoryLayout<GPUEffectPayload>.offset(of: \.clip), 32),
      ("header", MemoryLayout<GPUEffectPayload>.offset(of: \.header), 48),
      ("timing", MemoryLayout<GPUEffectPayload>.offset(of: \.timing), 64),
      ("params", MemoryLayout<GPUEffectPayload>.offset(of: \.params), 80),
      ("color0", MemoryLayout<GPUEffectPayload>.offset(of: \.color0), 96),
      ("color1", MemoryLayout<GPUEffectPayload>.offset(of: \.color1), 112),
      ("color2", MemoryLayout<GPUEffectPayload>.offset(of: \.color2), 128),
      ("color3", MemoryLayout<GPUEffectPayload>.offset(of: \.color3), 144),
      ("siblingRect", MemoryLayout<GPUEffectPayload>.offset(of: \.siblingRect), 160),
      ("siblingRadii", MemoryLayout<GPUEffectPayload>.offset(of: \.siblingRadii), 176),
      ("bars0", MemoryLayout<GPUEffectPayload>.offset(of: \.bars0), 192),
      ("bars1", MemoryLayout<GPUEffectPayload>.offset(of: \.bars1), 208),
      ("bars2", MemoryLayout<GPUEffectPayload>.offset(of: \.bars2), 224),
      ("bars3", MemoryLayout<GPUEffectPayload>.offset(of: \.bars3), 240),
    ]
    for (name, actual, expected) in offsets {
      check(actual == expected, "GPUEffectPayload.\(name) != \(expected)", into: &failures)
    }
    check(
      MemoryLayout<EffectPassUniform>.size == 80, "EffectPassUniform size != 80", into: &failures)
    check(
      MemoryLayout<EffectPassUniform>.stride == 80, "EffectPassUniform stride != 80",
      into: &failures)
    check(
      MemoryLayout<EffectPassUniform>.alignment == 16, "EffectPassUniform alignment != 16",
      into: &failures)
    let passOffsets: [(String, Int?, Int)] = [
      ("viewportTime", MemoryLayout<EffectPassUniform>.offset(of: \.viewportTime), 0),
      ("flags", MemoryLayout<EffectPassUniform>.offset(of: \.flags), 16),
      ("projection", MemoryLayout<EffectPassUniform>.offset(of: \.projection), 32),
      ("backdropPlace", MemoryLayout<EffectPassUniform>.offset(of: \.backdropPlace), 48),
      ("fade", MemoryLayout<EffectPassUniform>.offset(of: \.fade), 64),
    ]
    for (name, actual, expected) in passOffsets {
      check(actual == expected, "EffectPassUniform.\(name) != \(expected)", into: &failures)
    }
    let passWGSLFields = [
      "  viewport_time: vec4<f32>,", "  flags: vec4<f32>,", "  projection: vec4<f32>,",
      "  backdrop_place: vec4<f32>,", "  fade: vec4<u32>,",
    ]
    for field in passWGSLFields {
      let count = ShaderComposer.countOccurrences(of: field, in: ShadersWGSL.effectBodyWGSL)
      check(count == 1, "effectBodyWGSL EffectPassUniform missing \(field)", into: &failures)
    }
    let wgslFields = [
      "  rect: vec4<f32>,", "  radii: vec4<f32>,", "  clip: vec4<f32>,", "  header: vec4<u32>,",
      "  timing: vec4<f32>,", "  params: vec4<f32>,", "  color0: vec4<f32>,",
      "  color1: vec4<f32>,", "  color2: vec4<f32>,", "  color3: vec4<f32>,",
      "  sibling_rect: vec4<f32>,", "  sibling_radii: vec4<f32>,",
      "  bars0: vec4<f32>,", "  bars1: vec4<f32>,", "  bars2: vec4<f32>,",
      "  bars3: vec4<f32>,",
    ]
    for field in wgslFields {
      let count = ShaderComposer.countOccurrences(of: field, in: ShadersWGSL.effectBodyWGSL)
      check(count == 1, "effectBodyWGSL EffectPayload missing \(field)", into: &failures)
    }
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
