public import SerenaCore

/// Attaches a compile-time `KnobDescriptor` peer (`static var __serenaKnob_<property>`) to a
/// stored property so the live agent inspector can discover, validate, and mutate tuning knobs.
@attached(peer, names: prefixed(__serenaKnob_))
public macro SerenaKnob(
  id: String,
  min: Double? = nil,
  max: Double? = nil,
  label: String? = nil
) = #externalMacro(module: "SerenaMacrosPlugin", type: "SerenaKnobMacro")

/// Attaches a `static var serenaSceneDescriptor: SceneDescriptor` member (matching the enclosing
/// type's visibility) to a `struct`, `enum`, or `class` scene declaration for deterministic
/// `--scene` and `--list-scenes` discovery without platform-specific linker sections.
@attached(member, names: named(serenaSceneDescriptor))
public macro SerenaScene(
  name: String,
  description: String = ""
) = #externalMacro(module: "SerenaMacrosPlugin", type: "SerenaSceneMacro")

/// Expands to a `ShaderABICheck` verifying a Swift type's `MemoryLayout` size, stride, and
/// alignment against expected WGSL ABI requirements, capturing exact call-site provenance.
@freestanding(expression)
public macro shaderABI<T>(
  of type: T.Type,
  expectedBytes: Int,
  expectedAlignment: Int
) -> ShaderABICheck = #externalMacro(module: "SerenaMacrosPlugin", type: "ShaderABIMacro")

extension SourceProvenance {
  /// Factory defined inside `SerenaMacros` so macro call sites only need `import SerenaMacros`
  /// under Swift 6 `MemberImportVisibility`.
  @inlinable
  public static func serenaMacro(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> SourceProvenance {
    SourceProvenance(fileID: fileID, line: line, column: column)
  }
}
