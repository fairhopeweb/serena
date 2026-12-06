import SerenaMacrosPlugin
import SwiftDiagnostics
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

struct ExpansionDiagnostic: Equatable {
  let id: MessageID
  let message: String
  let line: Int
  let column: Int

  init(id: String, message: String, line: Int, column: Int) {
    self.id = MessageID(domain: "SerenaMacrosPlugin", id: id)
    self.message = message
    self.line = line
    self.column = column
  }

  init(id: MessageID, message: String, line: Int, column: Int) {
    self.id = id
    self.message = message
    self.line = line
    self.column = column
  }

  func hasID(_ rawID: String) -> Bool {
    id == MessageID(domain: "SerenaMacrosPlugin", id: rawID)
  }
}

struct ExpansionResult {
  let source: String
  let diagnostics: [ExpansionDiagnostic]
}

enum MacroExpansionHarness {
  private static let allMacroSpecs: [String: MacroSpec] = [
    "SerenaKnob": MacroSpec(type: SerenaKnobMacro.self),
    "SerenaScene": MacroSpec(type: SerenaSceneMacro.self),
    "shaderABI": MacroSpec(type: ShaderABIMacro.self),
  ]

  static func expand(_ source: String) -> ExpansionResult {
    let parsed = Parser.parse(source: source)
    let context = BasicMacroExpansionContext(
      sourceFiles: [
        parsed: .init(moduleName: "TestModule", fullFilePath: "test.swift")
      ]
    )
    let expanded = parsed.expand(
      macroSpecs: allMacroSpecs,
      contextGenerator: { syntax in
        BasicMacroExpansionContext(
          sharingWith: context,
          lexicalContext: syntax.allMacroLexicalContexts()
        )
      },
      indentationWidth: .spaces(2)
    )
    let diagnostics = context.diagnostics.map { diag in
      let location = context.location(
        for: diag.position,
        anchoredAt: diag.node,
        fileName: "test.swift"
      )
      return ExpansionDiagnostic(
        id: diag.diagnosticID,
        message: diag.message,
        line: location.line,
        column: location.column
      )
    }
    return ExpansionResult(
      source: expanded.description.trimmingCharacters(where: \.isNewline),
      diagnostics: diagnostics
    )
  }
}

@Suite("SerenaMacros Expansion & Diagnostics")
struct SerenaMacrosExpansionTests {
  @Test("@SerenaKnob expands explicit typed property with baked RFC 8259 JSON Schema")
  func expandSerenaKnobExplicitType() {
    let result = MacroExpansionHarness.expand(
      """
      struct Panel {
        @SerenaKnob(id: "spring.stiffness", min: 10, max: 800, label: "Stiffness")
        public var stiffness: Float = 240
      }
      """
    )
    let expected = ##"""
      struct Panel {
        public var stiffness: Float = 240

        public static var __serenaKnob_stiffness: KnobDescriptor {
          KnobDescriptor(
            id: "spring.stiffness",
            propertyName: "stiffness",
            typeName: "Float",
            kind: .float,
            min: 10,
            max: 800,
            label: "Stiffness",
            jsonSchemaSnippet: #"{"type":"number","title":"Stiffness","minimum":10,"maximum":800}"#,
            provenance: .serenaMacro(fileID: "TestModule/test.swift", line: 2, column: 3)
          )
        }
      }
      """##
    #expect(result.diagnostics.isEmpty)
    #expect(result.source == expected)
  }

  @Test("@SerenaKnob infers type from literal default when annotation is omitted")
  func expandSerenaKnobInferredLiteral() {
    let result = MacroExpansionHarness.expand(
      """
      struct Panel {
        @SerenaKnob(id: "debug.wireframe")
        var wireframe = false
      }
      """
    )
    let expected = ##"""
      struct Panel {
        var wireframe = false

        static var __serenaKnob_wireframe: KnobDescriptor {
          KnobDescriptor(
            id: "debug.wireframe",
            propertyName: "wireframe",
            typeName: "Bool",
            kind: .bool,
            min: nil,
            max: nil,
            label: nil,
            jsonSchemaSnippet: #"{"type":"boolean","title":"debug.wireframe"}"#,
            provenance: .serenaMacro(fileID: "TestModule/test.swift", line: 2, column: 3)
          )
        }
      }
      """##
    #expect(result.diagnostics.isEmpty)
    #expect(result.source == expected)
  }

  @Test("@SerenaKnob defers schema generation to runtime when bounds are dynamic expressions")
  func expandSerenaKnobDynamicBounds() {
    let result = MacroExpansionHarness.expand(
      """
      struct Panel {
        @SerenaKnob(id: "blur.radius", min: 0, max: dynamicMax)
        var radius: Double = 8
      }
      """
    )
    let expected = """
      struct Panel {
        var radius: Double = 8

        static var __serenaKnob_radius: KnobDescriptor {
          KnobDescriptor(
            id: "blur.radius",
            propertyName: "radius",
            typeName: "Double",
            kind: .double,
            min: 0,
            max: dynamicMax,
            label: nil,
            provenance: .serenaMacro(fileID: "TestModule/test.swift", line: 2, column: 3)
          )
        }
      }
      """
    #expect(result.diagnostics.isEmpty)
    #expect(result.source == expected)
  }

  @Test("@SerenaKnob diagnoses inverted numeric ranges and bounds on non-numeric types")
  func diagnoseInvalidSerenaKnobRangesAndBounds() {
    let inverted = MacroExpansionHarness.expand(
      """
      struct BadKnobs {
        @SerenaKnob(id: "bad.range", min: 100, max: 10)
        var inverted: Float = 50
      }
      """
    )
    #expect(
      inverted.diagnostics == [
        ExpansionDiagnostic(
          id: "knobInvalidRange",
          message: "@SerenaKnob 'min' (100) must be less than or equal to 'max' (10)",
          line: 2,
          column: 47
        )
      ]
    )

    let boolBounds = MacroExpansionHarness.expand(
      """
      struct BadKnobs {
        @SerenaKnob(id: "bad.bool", min: 0, max: 1)
        var flag: Bool = false
      }
      """
    )
    #expect(
      boolBounds.diagnostics == [
        ExpansionDiagnostic(
          id: "knobBoundsOnNonNumeric",
          message: "@SerenaKnob 'min' and 'max' bounds are only valid for numeric properties",
          line: 2,
          column: 36
        )
      ]
    )
  }

  @Test("@SerenaKnob diagnoses missing type/literal, computed properties, and non-properties")
  func diagnoseInvalidSerenaKnobDeclarations() {
    let missingType = MacroExpansionHarness.expand(
      """
      struct BadKnobs {
        @SerenaKnob(id: "no.type")
        var mystery = computeDefault()
      }
      """
    )
    #expect(
      missingType.diagnostics == [
        ExpansionDiagnostic(
          id: "knobMissingTypeOrLiteral",
          message:
            "@SerenaKnob property must declare an explicit type annotation "
            + "or a literal default value",
          line: 3,
          column: 7
        )
      ]
    )

    let computed = MacroExpansionHarness.expand(
      """
      struct BadKnobs {
        @SerenaKnob(id: "computed")
        var derived: Float { 1.0 }
      }
      """
    )
    #expect(
      computed.diagnostics == [
        ExpansionDiagnostic(
          id: "knobMustBeStored",
          message: "@SerenaKnob cannot be attached to a computed property",
          line: 3,
          column: 7
        )
      ]
    )

    let nonProperty = MacroExpansionHarness.expand(
      """
      @SerenaKnob(id: "bad.target")
      struct NotAProperty {}
      """
    )
    #expect(
      nonProperty.diagnostics == [
        ExpansionDiagnostic(
          id: "knobRequiresProperty",
          message: "@SerenaKnob can only be attached to a stored property declaration",
          line: 1,
          column: 1
        )
      ]
    )
  }

  @Test("@SerenaScene expands on struct/enum/class and diagnoses unsupported declarations")
  func expandAndDiagnoseSerenaScene() {
    let valid = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "demo", description: "Interactive demo")
      public struct DemoScene {}
      """
    )
    let expected = """
      public struct DemoScene {

        public static var serenaSceneDescriptor: SceneDescriptor {
          SceneDescriptor(
            name: "demo",
            description: "Interactive demo",
            provenance: .serenaMacro(fileID: "TestModule/test.swift", line: 1, column: 1)
          )
        }
      }
      """
    #expect(valid.diagnostics.isEmpty)
    #expect(valid.source == expected)

    let actorCase = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "invalid")
      actor NotAScene {}
      """
    )
    #expect(
      actorCase.diagnostics == [
        ExpansionDiagnostic(
          id: "sceneRequiresNominalType",
          message: "@SerenaScene can only be attached to a struct, enum, or class declaration",
          line: 1,
          column: 1
        )
      ]
    )

    let emptyName = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "")
      struct EmptyNameScene {}
      """
    )
    #expect(
      emptyName.diagnostics == [
        ExpansionDiagnostic(
          id: "sceneEmptyName",
          message: "@SerenaScene 'name' must be a non-empty string",
          line: 1,
          column: 20
        )
      ]
    )
  }

  @Test("#shaderABI expands to ShaderABICheck and diagnoses non-positive expectedBytes")
  func expandAndDiagnoseShaderABI() {
    let valid = MacroExpansionHarness.expand(
      """
      let check = #shaderABI(of: GPUInstance.self, expectedBytes: 128, expectedAlignment: 16)
      """
    )
    let expected = """
      let check = ShaderABICheck(
        typeName: "GPUInstance",
        actualSize: MemoryLayout<GPUInstance>.size,
        actualStride: MemoryLayout<GPUInstance>.stride,
        actualAlignment: MemoryLayout<GPUInstance>.alignment,
        expectedBytes: 128,
        expectedAlignment: 16,
        provenance: .serenaMacro(fileID: "TestModule/test.swift", line: 1, column: 13)
      )
      """
    #expect(valid.diagnostics.isEmpty)
    #expect(valid.source == expected)

    let zeroBytes = MacroExpansionHarness.expand(
      """
      let bad = #shaderABI(of: GPUInstance.self, expectedBytes: 0, expectedAlignment: 16)
      """
    )
    #expect(
      zeroBytes.diagnostics == [
        ExpansionDiagnostic(
          id: "shaderABINonPositiveBytes",
          message: "#shaderABI 'expectedBytes' must be a positive integer",
          line: 1,
          column: 59
        )
      ]
    )

    let negativeBytes = MacroExpansionHarness.expand(
      """
      let bad = #shaderABI(of: GPUInstance.self, expectedBytes: -16, expectedAlignment: 16)
      """
    )
    #expect(
      negativeBytes.diagnostics == [
        ExpansionDiagnostic(
          id: "shaderABINonPositiveBytes",
          message: "#shaderABI 'expectedBytes' must be a positive integer",
          line: 1,
          column: 59
        )
      ]
    )

    let badAlignment = MacroExpansionHarness.expand(
      """
      let bad = #shaderABI(of: GPUInstance.self, expectedBytes: 128, expectedAlignment: 12)
      """
    )
    #expect(
      badAlignment.diagnostics == [
        ExpansionDiagnostic(
          id: "shaderABIInvalidAlignment",
          message: "#shaderABI 'expectedAlignment' must be a positive power of two",
          line: 1,
          column: 83
        )
      ]
    )
  }
}

extension String {
  fileprivate func trimmingCharacters(where predicate: (Character) -> Bool) -> String {
    var start = startIndex
    while start < endIndex && predicate(self[start]) {
      start = index(after: start)
    }
    var end = endIndex
    while end > start {
      let prev = index(before: end)
      if !predicate(self[prev]) { break }
      end = prev
    }
    return String(self[start..<end])
  }
}
