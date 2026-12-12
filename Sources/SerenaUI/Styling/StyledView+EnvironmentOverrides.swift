private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

internal final class StyledViewEnvironmentOverrides {
  let disables: Bool
  let focusEffectDisabled: (set: Bool, value: Bool)
  let textFields: StylePatchFields
  let text: EnvironmentValues
  let containerCorner: ContainerCornerStyle?

  init(
    from patch: StylePatch,
    disablesSubtree: Bool,
    hasCornerEnv: Bool,
    baseCorner: ContainerCornerStyle
  ) {
    let f = patch.assigned
    self.disables = disablesSubtree
    self.focusEffectDisabled = (f.contains(.focusEffectDisabled), patch.focusEffectDisabled)
    self.textFields = f.intersection(.textEnvironmentGroup)
    self.text = patch.textEnvironment
    if hasCornerEnv {
      var style =
        f.contains(.cornerRadii)
        ? ContainerCornerStyle(signedRadii: patch.visual.cornerRadii)
        : baseCorner
      if f.contains(.padding) {
        style = style.inset(by: patch.layout.padding)
      }
      self.containerCorner = style
    } else {
      self.containerCorner = nil
    }
  }

  func apply(to env: inout EnvironmentValues, shadowed: inout [EnvironmentKeyID]?) {
    if shadowed != nil {
      let written = env.mutateTrackingKeys { self.apply(to: &$0) }
      shadowed?.append(contentsOf: written)
      return
    }
    apply(to: &env)
  }

  func apply(to env: inout EnvironmentValues) {
    if disables { env.isEnabled = false }
    if focusEffectDisabled.set { env.isFocusEffectDisabled = focusEffectDisabled.value }
    if !textFields.isEmpty {
      env.mergeText(from: text, fields: textFields)
      applyFontPrecedence(to: &env)
    }
    if let containerCorner { env.containerCornerStyle = containerCorner }
  }

  /// Font conflicts are resolved only at the subtree boundary, not when merging flat patches.
  private func applyFontPrecedence(to env: inout EnvironmentValues) {
    let f = textFields
    let hasFont = f.contains(.textFont)
    let hasSemantic = f.contains(.semanticFont)
    if hasSemantic {
      env.font = nil
    } else if hasFont {
      env.semanticFont = nil
    }
    let face = hasSemantic ? text.rawSemanticFont : nil
    let clearFace =
      hasFont || face?.hasExplicitCustomFamily == true || face?.hasExplicitDesign == true
    if !f.contains(.fontDesign) && (clearFace || f.contains(.fontFamily)) { env.fontDesign = nil }
    if !f.contains(.fontFamily) && (clearFace || f.contains(.fontDesign)) { env.fontFamily = nil }
    if f.contains(.isBold) {
      if let bold = env.isBold { env.fontWeight = bold ? .bold : .regular }
    } else if f.contains(.fontWeight) {
      env.isBold = nil
    }
  }
}

extension StyledView {
  internal static func captureEnvironmentOverrides(
    from patch: StylePatch,
    disablesSubtree: Bool,
    hasCornerEnv: Bool,
    into env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]
  ) -> StyledViewEnvironmentOverrides {
    let overrides = StyledViewEnvironmentOverrides(
      from: patch,
      disablesSubtree: disablesSubtree,
      hasCornerEnv: hasCornerEnv,
      baseCorner: env.containerCornerStyle
    )
    var keys: [EnvironmentKeyID]? = shadowed
    overrides.apply(to: &env, shadowed: &keys)
    if let keys { shadowed = keys }
    return overrides
  }
}
