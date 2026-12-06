import SerenaCore
public import SerenaMacros
import SerenaRender
import Synchronization
import Testing

// MARK: - Compiled Macro Fixtures

private let dynamicKnobMax: Double = 64.0

public struct CompiledKnobFixture {
  @SerenaKnob(
    id: "spring.stiffness",
    min: 10,
    max: 800,
    label: "Spring Stiffness"
  )
  public var stiffness: Float = 240

  @SerenaKnob(id: "opacity", min: 0.0, max: 1.0)
  var opacity = 0.75

  @SerenaKnob(id: "grid.columns", min: -4, max: 12, label: "Grid \"Columns\"")
  var columns = 4

  @SerenaKnob(id: "debug.wireframe", label: "Wireframe")
  var wireframe = false

  @SerenaKnob(id: "theme.title")
  var title = "Serena"

  @SerenaKnob(id: "blur.radius", min: 0, max: dynamicKnobMax, label: "Blur Radius")
  var blurRadius: Double = 8.0 {
    didSet {}
  }
}

@SerenaScene(name: "showcase", description: "Interactive SDF & spring showcase")
private struct ShowcaseScene {}

@SerenaScene(name: "typography")
private enum TypographyScene {}

@SerenaScene(name: "editor", description: "Rich text \"editor\"\nline 2")
private final class EditorScene {}

// MARK: - Pure-Swift RFC 8259 JSON Validator (zero Foundation)

private struct RFC8259Parser {
  private let bytes: [UInt8]
  private var index = 0

  init(_ text: String) {
    self.bytes = Array(text.utf8)
  }

  mutating func validateDocument() -> Bool {
    skipWhitespace()
    guard parseValue() else { return false }
    skipWhitespace()
    return index == bytes.count
  }

  private mutating func skipWhitespace() {
    while index < bytes.count {
      switch bytes[index] {
      case 0x20, 0x09, 0x0A, 0x0D:
        index += 1
      default:
        return
      }
    }
  }

  private mutating func parseValue() -> Bool {
    skipWhitespace()
    guard index < bytes.count else { return false }
    switch bytes[index] {
    case 0x7B:
      return parseObject()
    case 0x5B:
      return parseArray()
    case 0x22:
      return parseString()
    case 0x74:
      return matchLiteral("true")
    case 0x66:
      return matchLiteral("false")
    case 0x6E:
      return matchLiteral("null")
    case 0x2D, 0x30...0x39:
      return parseNumber()
    default:
      return false
    }
  }

  private mutating func parseObject() -> Bool {
    index += 1
    skipWhitespace()
    if index < bytes.count && bytes[index] == 0x7D {
      index += 1
      return true
    }
    while true {
      skipWhitespace()
      guard parseString() else { return false }
      skipWhitespace()
      guard index < bytes.count && bytes[index] == 0x3A else { return false }
      index += 1
      guard parseValue() else { return false }
      skipWhitespace()
      guard index < bytes.count else { return false }
      if bytes[index] == 0x7D {
        index += 1
        return true
      }
      guard bytes[index] == 0x2C else { return false }
      index += 1
    }
  }

  private mutating func parseArray() -> Bool {
    index += 1
    skipWhitespace()
    if index < bytes.count && bytes[index] == 0x5D {
      index += 1
      return true
    }
    while true {
      guard parseValue() else { return false }
      skipWhitespace()
      guard index < bytes.count else { return false }
      if bytes[index] == 0x5D {
        index += 1
        return true
      }
      guard bytes[index] == 0x2C else { return false }
      index += 1
    }
  }

  private mutating func parseString() -> Bool {
    guard index < bytes.count && bytes[index] == 0x22 else { return false }
    index += 1
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x22 {
        index += 1
        return true
      }
      if byte < 0x20 {
        return false
      }
      if byte == 0x5C {
        index += 1
        guard index < bytes.count else { return false }
        let escaped = bytes[index]
        index += 1
        switch escaped {
        case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
          continue
        case 0x75:
          guard index + 4 <= bytes.count else { return false }
          for offset in 0..<4 {
            let hex = bytes[index + offset]
            let isHex =
              (hex >= 0x30 && hex <= 0x39)
              || (hex >= 0x41 && hex <= 0x46)
              || (hex >= 0x61 && hex <= 0x66)
            if !isHex { return false }
          }
          index += 4
        default:
          return false
        }
      } else {
        index += 1
      }
    }
    return false
  }

  private mutating func parseNumber() -> Bool {
    if bytes[index] == 0x2D { index += 1 }
    guard index < bytes.count else { return false }
    if bytes[index] == 0x30 {
      index += 1
    } else if bytes[index] >= 0x31 && bytes[index] <= 0x39 {
      while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        index += 1
      }
    } else {
      return false
    }
    if index < bytes.count && bytes[index] == 0x2E {
      index += 1
      guard index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 else {
        return false
      }
      while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        index += 1
      }
    }
    if index < bytes.count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
      index += 1
      if index < bytes.count && (bytes[index] == 0x2B || bytes[index] == 0x2D) {
        index += 1
      }
      guard index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 else {
        return false
      }
      while index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        index += 1
      }
    }
    return true
  }

  private mutating func matchLiteral(_ text: String) -> Bool {
    let expected = Array(text.utf8)
    guard index + expected.count <= bytes.count else { return false }
    for offset in 0..<expected.count where bytes[index + offset] != expected[offset] {
      return false
    }
    index += expected.count
    return true
  }
}

private func isValidRFC8259(_ text: String) -> Bool {
  var parser = RFC8259Parser(text)
  return parser.validateDocument()
}

// MARK: - End-to-End Compiled Macro & Registry Tests

@Suite("SerenaMacros")
struct SerenaMacrosTests {
  @Test("@SerenaKnob generates typed descriptors with schemas and provenance")
  func compiledSerenaKnobDescriptors() {
    let stiffness = CompiledKnobFixture.__serenaKnob_stiffness
    #expect(stiffness.id == "spring.stiffness")
    #expect(stiffness.propertyName == "stiffness")
    #expect(stiffness.typeName == "Float")
    #expect(stiffness.kind == .float)
    #expect(stiffness.min == 10.0)
    #expect(stiffness.max == 800.0)
    #expect(stiffness.label == "Spring Stiffness")
    #expect(
      stiffness.jsonSchema()
        == "{\"type\":\"number\",\"title\":\"Spring Stiffness\",\"minimum\":10,\"maximum\":800}"
    )
    #expect(stiffness.provenance.fileID == #fileID)
    #expect(stiffness.provenance.line > 0)
    #expect(isValidRFC8259(stiffness.jsonSchema()))

    let opacity = CompiledKnobFixture.__serenaKnob_opacity
    #expect(opacity.typeName == "Double")
    #expect(opacity.kind == .double)
    #expect(opacity.min == 0.0)
    #expect(opacity.max == 1.0)
    #expect(isValidRFC8259(opacity.jsonSchema()))

    let columns = CompiledKnobFixture.__serenaKnob_columns
    #expect(columns.typeName == "Int")
    #expect(columns.kind == .int)
    #expect(columns.min == -4.0)
    #expect(columns.max == 12.0)
    #expect(columns.label == "Grid \"Columns\"")
    #expect(isValidRFC8259(columns.jsonSchema()))

    let wireframe = CompiledKnobFixture.__serenaKnob_wireframe
    #expect(wireframe.kind == .bool)
    #expect(wireframe.jsonSchema() == "{\"type\":\"boolean\",\"title\":\"Wireframe\"}")

    let title = CompiledKnobFixture.__serenaKnob_title
    #expect(title.kind == .string)
    #expect(title.jsonSchema() == "{\"type\":\"string\",\"title\":\"theme.title\"}")

    let blur = CompiledKnobFixture.__serenaKnob_blurRadius
    #expect(blur.kind == .double)
    #expect(blur.max == 64.0)
    #expect(
      blur.jsonSchema()
        == "{\"type\":\"number\",\"title\":\"Blur Radius\",\"minimum\":0,\"maximum\":64}"
    )
    #expect(isValidRFC8259(blur.jsonSchema()))
  }

  @Test("@SerenaScene attaches descriptors to struct, enum, and class declarations")
  func compiledSerenaSceneDescriptors() {
    let showcase = ShowcaseScene.serenaSceneDescriptor
    #expect(showcase.name == "showcase")
    #expect(showcase.description == "Interactive SDF & spring showcase")
    #expect(showcase.provenance.fileID == #fileID)
    #expect(showcase.provenance.line > 0)

    let typography = TypographyScene.serenaSceneDescriptor
    #expect(typography.name == "typography")
    #expect(typography.description.isEmpty)
    #expect(typography.provenance.fileID == #fileID)

    let editor = EditorScene.serenaSceneDescriptor
    #expect(editor.name == "editor")
    #expect(editor.description == "Rich text \"editor\"\nline 2")
    #expect(editor.provenance.fileID == #fileID)
  }

  @Test("#shaderABI verifies GPUInstance and GlobalsUniform layouts with exact provenance")
  func compiledShaderABIChecks() {
    let gpuLine = #line + 1
    let gpuCheck = #shaderABI(of: GPUInstance.self, expectedBytes: 128, expectedAlignment: 16)
    #expect(gpuCheck.typeName == "GPUInstance")
    #expect(gpuCheck.actualSize == 128)
    #expect(gpuCheck.actualStride == 128)
    #expect(gpuCheck.actualAlignment == 16)
    #expect(gpuCheck.expectedBytes == 128)
    #expect(gpuCheck.expectedAlignment == 16)
    #expect(gpuCheck.isValid)
    #expect(gpuCheck.provenance.fileID == #fileID)
    #expect(gpuCheck.provenance.line == UInt32(gpuLine))
    #expect(gpuCheck.diagnosticMessage.contains("OK"))

    let globalsCheck = #shaderABI(
      of: GlobalsUniform.self,
      expectedBytes: 32,
      expectedAlignment: 16
    )
    #expect(globalsCheck.typeName == "GlobalsUniform")
    #expect(globalsCheck.actualSize == 32)
    #expect(globalsCheck.actualStride == 32)
    #expect(globalsCheck.actualAlignment == 16)
    #expect(globalsCheck.isValid)

    let mismatch = #shaderABI(of: GlobalsUniform.self, expectedBytes: 64, expectedAlignment: 8)
    #expect(!mismatch.isValid)
    #expect(mismatch.diagnosticMessage.contains("ABI MISMATCH"))
    #expect(mismatch.diagnosticMessage.contains("size=32 != expected 64"))
    #expect(mismatch.diagnosticMessage.contains("alignment=16 != expected 8"))
  }

  @Test("KnobRegistry clamps ranges, fires onChange outside lock, and emits RFC 8259 JSON")
  func knobRegistryClampingCallbacksAndJSON() throws {
    let registry = KnobRegistry()
    let observed = Mutex<[KnobValue]>([])

    let initialStiffness = try registry.register(
      CompiledKnobFixture.__serenaKnob_stiffness,
      initialValue: .float(1_200)
    ) { updated in
      // Re-entrancy check: reading from registry inside onChange must not deadlock.
      _ = registry.get(id: "spring.stiffness")
      observed.withLock { $0.append(updated) }
    }
    #expect(initialStiffness == .float(800))
    #expect(registry.get(id: "spring.stiffness") == .float(800))

    try registry.register(CompiledKnobFixture.__serenaKnob_columns, initialValue: .int(-99))
    #expect(registry.get(id: "grid.columns") == .int(-4))

    try registry.register(CompiledKnobFixture.__serenaKnob_opacity, initialValue: .double(-0.0))
    #expect(registry.get(id: "opacity") == .double(0.0))

    try registry.register(CompiledKnobFixture.__serenaKnob_wireframe, initialValue: .bool(false))
    try registry.register(
      CompiledKnobFixture.__serenaKnob_title,
      initialValue: .string("Serena\t\"Live\"\u{0007}\u{2028}OK")
    )

    // Lower-bound clamp fires callback.
    let lowApplied = try registry.set(id: "spring.stiffness", value: .float(-50))
    #expect(lowApplied == .float(10))
    #expect(registry.get(id: "spring.stiffness") == .float(10))

    // Second out-of-range write clamping to the same value does not emit a duplicate change.
    let duplicateLow = try registry.set(id: "spring.stiffness", value: .float(5))
    #expect(duplicateLow == .float(10))

    // Mid-range write fires callback.
    let midApplied = try registry.set(id: "spring.stiffness", value: .float(320.5))
    #expect(midApplied == .float(320.5))

    let recorded = observed.withLock { $0 }
    #expect(recorded == [.float(10), .float(320.5)])

    // Int upper-bound clamp and boolean/string updates.
    #expect(try registry.set(id: "grid.columns", value: .int(50)) == .int(12))
    #expect(try registry.set(id: "debug.wireframe", value: .bool(true)) == .bool(true))

    // Deterministic sorted listing.
    let ids = registry.list().map(\.id)
    #expect(
      ids == ["debug.wireframe", "grid.columns", "opacity", "spring.stiffness", "theme.title"]
    )

    // RFC 8259 JSON export validation.
    let json = registry.listJSON()
    #expect(isValidRFC8259(json))
    #expect(json.contains("\"id\":\"spring.stiffness\""))
    #expect(json.contains("\"value\":320.5"))
    #expect(json.contains("\\u0007\\u2028"))
    #expect(json.contains("\"schema\":{\"type\":\"number\""))
  }

  @Test("KnobRegistry rejects unknown IDs, type mismatches, non-finite numbers, and bad ranges")
  func knobRegistryErrorHandling() throws {
    let registry = KnobRegistry()
    try registry.register(CompiledKnobFixture.__serenaKnob_stiffness, initialValue: .float(100))

    #expect(throws: KnobRegistryError.unknownKnob(id: "missing")) {
      try registry.set(id: "missing", value: .float(1))
    }
    #expect(
      throws: KnobRegistryError.typeMismatch(
        id: "spring.stiffness",
        expected: .float,
        actual: .bool
      )
    ) {
      try registry.set(id: "spring.stiffness", value: .bool(true))
    }
    #expect(throws: KnobRegistryError.nonFiniteValue(id: "spring.stiffness")) {
      try registry.set(id: "spring.stiffness", value: .float(.nan))
    }
    #expect(throws: KnobRegistryError.nonFiniteValue(id: "spring.stiffness")) {
      try registry.set(id: "spring.stiffness", value: .float(.infinity))
    }

    let invalidDesc = KnobDescriptor(
      id: "broken",
      propertyName: "broken",
      typeName: "Double",
      kind: .double,
      min: 20,
      max: 10
    )
    #expect(throws: KnobRegistryError.invalidRange(id: "broken", min: 20, max: 10)) {
      try registry.register(invalidDesc, initialValue: .double(15))
    }
  }

  @Test("SceneRegistry registers, looks up, sorts deterministically, and emits RFC 8259 JSON")
  func sceneRegistryOperations() {
    let registry = SceneRegistry()
    #expect(registry.register(TypographyScene.serenaSceneDescriptor) == true)
    #expect(registry.register(ShowcaseScene.serenaSceneDescriptor) == true)
    #expect(registry.register(EditorScene.serenaSceneDescriptor) == true)
    #expect(registry.register(ShowcaseScene.serenaSceneDescriptor) == false)
    #expect(registry.count == 3)

    #expect(registry.scene(named: "showcase") == ShowcaseScene.serenaSceneDescriptor)
    #expect(registry.get(name: "editor") == EditorScene.serenaSceneDescriptor)
    #expect(registry.scene(named: "nonexistent") == nil)

    let sortedNames = registry.list().map(\.name)
    #expect(sortedNames == ["editor", "showcase", "typography"])

    let json = registry.listJSON()
    #expect(isValidRFC8259(json))
    #expect(json.contains("\"name\":\"editor\""))
    #expect(json.contains("Rich text \\\"editor\\\"\\nline 2"))

    let removed = registry.unregister(name: "typography")
    #expect(removed == TypographyScene.serenaSceneDescriptor)
    #expect(registry.list().map(\.name) == ["editor", "showcase"])
  }

  @Test("KnobRegistry and SceneRegistry remain safe under concurrent TaskGroup access")
  func concurrentRegistryAccess() async throws {
    let knobs = KnobRegistry()
    try knobs.register(CompiledKnobFixture.__serenaKnob_stiffness, initialValue: .float(100))
    let scenes = SceneRegistry()

    try await withThrowingTaskGroup(of: Void.self) { group in
      for worker in 0..<8 {
        group.addTask {
          for step in 0..<25 {
            let candidate = Float(worker * 100 + step)
            _ = try knobs.set(id: "spring.stiffness", value: .float(candidate))
            _ = knobs.listJSON()
            scenes.register(
              SceneDescriptor(name: "scene.\(worker)", description: "Worker \(worker)")
            )
            _ = scenes.listJSON()
          }
        }
      }
      try await group.waitForAll()
    }

    if case .float(let finalValue)? = knobs.get(id: "spring.stiffness") {
      #expect(finalValue >= 10.0 && finalValue <= 800.0)
    } else {
      Issue.record("Expected float knob value after concurrent writes")
    }
    #expect(scenes.count == 8)
    #expect(isValidRFC8259(knobs.listJSON()))
    #expect(isValidRFC8259(scenes.listJSON()))
  }
}
