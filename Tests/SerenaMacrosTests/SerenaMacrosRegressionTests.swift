public import SerenaMacros
import SerenaRender
import Testing

// MARK: - Compiled Regression Fixtures

private struct RegressionKnobFixture {
  @SerenaKnob(id: "animation.repeat", label: "Repeat")
  var `repeat`: Bool = false

  @SerenaKnob(
    id: "multiline.label",
    label: """
      Line One
      Line Two
      """
  )
  var notes: String = ""

  @SerenaKnob(id: "combining.label", label: "Cafe\u{0301} \\ \"ok\"")
  var cafe: String = ""
}

@SerenaScene(name: "public.scene", description: "Public visibility")
public struct PublicRegressionScene {}

@SerenaScene(name: "package.scene", description: "Package visibility")
package struct PackageRegressionScene {}

@SerenaScene(name: "private.scene", description: "Private visibility")
private struct PrivateRegressionScene {}

@Suite("SerenaMacros Regressions")
struct SerenaMacrosRegressionTests {
  @Test("@SerenaScene matches enclosing type access level across public, package, and private")
  func sceneAccessLevelMatching() {
    let publicResult = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "pub")
      public struct PublicScene {}
      """
    )
    #expect(publicResult.diagnostics.isEmpty)
    #expect(publicResult.source.contains("public static var serenaSceneDescriptor:"))

    let openResult = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "open")
      open class OpenScene {}
      """
    )
    #expect(openResult.diagnostics.isEmpty)
    #expect(openResult.source.contains("public static var serenaSceneDescriptor:"))

    let packageResult = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "pkg")
      package struct PkgScene {}
      """
    )
    #expect(packageResult.diagnostics.isEmpty)
    #expect(packageResult.source.contains("package static var serenaSceneDescriptor:"))

    let privateResult = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "priv")
      private struct PrivScene {}
      """
    )
    #expect(privateResult.diagnostics.isEmpty)
    #expect(!privateResult.source.contains("public static var"))
    #expect(!privateResult.source.contains("package static var"))
    #expect(privateResult.source.contains("static var serenaSceneDescriptor:"))

    let internalResult = MacroExpansionHarness.expand(
      """
      @SerenaScene(name: "int")
      struct ImplicitInternalScene {}
      """
    )
    #expect(internalResult.diagnostics.isEmpty)
    #expect(!internalResult.source.contains("public static var"))
    #expect(internalResult.source.contains("static var serenaSceneDescriptor:"))

    // Compiled verification across all three access levels.
    #expect(PublicRegressionScene.serenaSceneDescriptor.name == "public.scene")
    #expect(PackageRegressionScene.serenaSceneDescriptor.name == "package.scene")
    #expect(PrivateRegressionScene.serenaSceneDescriptor.name == "private.scene")
  }

  @Test("@SerenaKnob strips backticks from keyword property names")
  func backtickedKnobIdentifier() {
    let result = MacroExpansionHarness.expand(
      """
      struct Keywords {
        @SerenaKnob(id: "animation.repeat")
        var `repeat`: Bool = false
      }
      """
    )
    #expect(result.diagnostics.isEmpty)
    #expect(result.source.contains("static var __serenaKnob_repeat: KnobDescriptor"))
    #expect(result.source.contains("propertyName: \"repeat\""))
    #expect(!result.source.contains("`repeat`: KnobDescriptor"))

    let compiled = RegressionKnobFixture.__serenaKnob_repeat
    #expect(compiled.propertyName == "repeat")
    #expect(compiled.id == "animation.repeat")
    #expect(compiled.kind == .bool)
  }

  @Test("@SerenaKnob defers multiline string schemas to runtime and handles scalar unescaping")
  func multilineAndScalarUnescaping() {
    let result = MacroExpansionHarness.expand(
      """
      struct Notes {
        @SerenaKnob(
          id: "multiline.label",
          label: \"\"\"
            Line One
            Line Two
            \"\"\"
        )
        var notes: String = ""
      }
      """
    )
    #expect(result.diagnostics.isEmpty)
    #expect(!result.source.contains("jsonSchemaSnippet:"))

    let compiled = RegressionKnobFixture.__serenaKnob_notes
    #expect(compiled.label == "Line One\nLine Two")
    #expect(compiled.jsonSchema() == "{\"type\":\"string\",\"title\":\"Line One\\nLine Two\"}")

    let cafe = RegressionKnobFixture.__serenaKnob_cafe
    #expect(cafe.label == "Cafe\u{0301} \\ \"ok\"")
    #expect(cafe.jsonSchema() == "{\"type\":\"string\",\"title\":\"Cafe\u{0301} \\\\ \\\"ok\\\"\"}")
  }

  @Test("@SerenaKnob diagnoses non-finite literal and member-access min/max bounds")
  func nonFiniteKnobBounds() {
    let cases = [
      "min: 1e999, max: 10",
      "min: 0, max: -1e999",
      "min: .nan, max: 1",
      "min: 0, max: .signalingNaN",
      "min: 0, max: .infinity",
      "min: -.infinity, max: 1",
      "min: Double.nan, max: 1",
      "min: 0, max: Double.infinity",
      "min: Float.nan, max: 1",
      "min: 0, max: Float.infinity",
    ]
    for boundClause in cases {
      let result = MacroExpansionHarness.expand(
        """
        struct Bad {
          @SerenaKnob(id: "bad.nonfinite", \(boundClause))
          var x: Double = 0
        }
        """
      )
      #expect(result.diagnostics.count == 1, "Expected 1 diagnostic for \(boundClause)")
      #expect(result.diagnostics.first?.hasID("knobNonFiniteBound") == true)
    }
  }

  @Test("#shaderABI validates syntactic metatypes, unwraps parens, and enforces power-of-two align")
  func shaderABIMetatypeAndAlignmentValidation() {
    let validParenthesized = MacroExpansionHarness.expand(
      """
      let check = #shaderABI(of: (GPUInstance).self, expectedBytes: 128, expectedAlignment: 16)
      """
    )
    #expect(validParenthesized.diagnostics.isEmpty)
    #expect(validParenthesized.source.contains("typeName: \"GPUInstance\""))
    #expect(validParenthesized.source.contains("MemoryLayout<GPUInstance>.size"))

    let validTuple = MacroExpansionHarness.expand(
      """
      let check = #shaderABI(of: (Float, Float).self, expectedBytes: 8, expectedAlignment: 4)
      """
    )
    #expect(validTuple.diagnostics.isEmpty)
    #expect(validTuple.source.contains("MemoryLayout<(Float, Float)>.size"))

    let invalidExpressions = [
      "type(of: v).self",
      "42.self",
      "\"GPUInstance\".self",
      "(a + b).self",
      "{ 0 }.self",
      "foo.bar().self",
    ]
    for badExpr in invalidExpressions {
      let result = MacroExpansionHarness.expand(
        """
        let bad = #shaderABI(of: \(badExpr), expectedBytes: 16, expectedAlignment: 16)
        """
      )
      #expect(result.diagnostics.count == 1, "Expected diagnostic for \(badExpr)")
      #expect(result.diagnostics.first?.hasID("shaderABIRequiresMetatype") == true)
    }

    // Compiled check with parenthesized metatype and runtime non-power-of-two alignment check.
    let compiledParen = #shaderABI(
      of: (GPUInstance).self,
      expectedBytes: 128,
      expectedAlignment: 16
    )
    #expect(compiledParen.isValid)
    #expect(compiledParen.typeName == "GPUInstance")

    let dynamicNonPow2 = 12
    let nonPow2Check = #shaderABI(
      of: GPUInstance.self,
      expectedBytes: 128,
      expectedAlignment: dynamicNonPow2
    )
    #expect(!nonPow2Check.isValid)
    #expect(nonPow2Check.diagnosticMessage.contains("positive power of two"))
  }

  @Test("Empty int intervals fail at compile/runtime and non-numeric JSON omits min/max")
  func emptyIntIntervalsAndNonNumericJSON() throws {
    let compileEmptyInt = MacroExpansionHarness.expand(
      """
      struct Bad {
        @SerenaKnob(id: "empty.int", min: 0.2, max: 0.8)
        var count: Int = 0
      }
      """
    )
    #expect(compileEmptyInt.diagnostics.count == 1)
    #expect(compileEmptyInt.diagnostics.first?.hasID("knobEmptyIntRange") == true)

    let registry = KnobRegistry()
    let emptyIntDescriptor = KnobDescriptor(
      id: "empty.int",
      propertyName: "count",
      typeName: "Int",
      kind: .int,
      min: 0.2,
      max: 0.8
    )
    #expect(throws: KnobRegistryError.invalidRange(id: "empty.int", min: 0.2, max: 0.8)) {
      try registry.register(emptyIntDescriptor, initialValue: .int(0))
    }

    // Manually constructed non-numeric descriptor with stray min/max must omit them in listJSON().
    let manualBool = KnobDescriptor(
      id: "manual.flag",
      propertyName: "flag",
      typeName: "Bool",
      kind: .bool,
      min: 0,
      max: 1
    )
    try registry.register(manualBool, initialValue: .bool(true))
    let json = registry.listJSON()
    #expect(!json.contains("\"min\":"))
    #expect(!json.contains("\"max\":"))
    #expect(!json.contains("\"minimum\":"))
    #expect(!json.contains("\"maximum\":"))
  }
}
