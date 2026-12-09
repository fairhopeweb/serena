private import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

internal final class StyledViewEnvironmentOverrides {
  let disables: Bool
  let focusEffectDisabled: (set: Bool, value: Bool)
  let foregroundStyle: (set: Bool, value: AnyShapeStyle?)
  let secondaryForegroundStyle: (set: Bool, value: AnyShapeStyle?)
  let tertiaryForegroundStyle: (set: Bool, value: AnyShapeStyle?)
  let font: (set: Bool, value: TextStyle?)
  let semanticFont: (set: Bool, value: Font?)
  let fontDesign: (set: Bool, value: FontDesign?)
  let fontWidth: (set: Bool, value: FontWidth?)
  let fontFamily: (set: Bool, value: String?)
  let fontWeight: (set: Bool, value: FontWeight?)
  let isBold: (set: Bool, value: Bool?)
  let isItalic: (set: Bool, value: Bool?)
  let isUnderlined: (set: Bool, value: Bool?)
  let isStrikethrough: (set: Bool, value: Bool?)
  let multilineAlignment: (set: Bool, value: TextAlignment?)
  let lineLimit: (set: Bool, value: Int?)
  let truncationMode: (set: Bool, value: TruncationMode?)
  let minimumScaleFactor: (set: Bool, value: Float?)
  let baselineOffset: (set: Bool, value: Float?)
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
    self.foregroundStyle = (f.contains(.foregroundStyle), patch.foregroundStyle)
    self.secondaryForegroundStyle = (
      f.contains(.secondaryForegroundStyle), patch.secondaryForegroundStyle
    )
    self.tertiaryForegroundStyle = (
      f.contains(.tertiaryForegroundStyle), patch.tertiaryForegroundStyle
    )
    self.font = (f.contains(.textFont), patch.textFont)
    self.semanticFont = (f.contains(.semanticFont), patch.semanticFont)
    self.fontDesign = (f.contains(.fontDesign), patch.fontDesign)
    self.fontWidth = (f.contains(.fontWidth), patch.fontWidth)
    self.fontFamily = (f.contains(.fontFamily), patch.fontFamily)
    self.fontWeight = (f.contains(.fontWeight), patch.fontWeight)
    self.isBold = (f.contains(.isBold), patch.isBold)
    self.isItalic = (f.contains(.isItalic), patch.isItalic)
    self.isUnderlined = (f.contains(.isUnderlined), patch.isUnderlined)
    self.isStrikethrough = (f.contains(.isStrikethrough), patch.isStrikethrough)
    self.multilineAlignment = (
      f.contains(.multilineTextAlignment), patch.multilineTextAlignment
    )
    self.lineLimit = (f.contains(.lineLimit), patch.lineLimit)
    self.truncationMode = (f.contains(.truncationMode), patch.truncationMode)
    self.minimumScaleFactor = (f.contains(.minimumScaleFactor), patch.minimumScaleFactor)
    self.baselineOffset = (f.contains(.baselineOffset), patch.baselineOffset)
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
    if disables {
      env.isEnabled = false
      shadowed?.append(.isEnabled)
    }
    if focusEffectDisabled.set {
      let keys = env.setTrackingKeys(\.isFocusEffectDisabled, to: focusEffectDisabled.value)
      shadowed?.append(contentsOf: keys)
    }
    if foregroundStyle.set {
      env.foregroundStyle = foregroundStyle.value
      shadowed?.append(.foregroundStyle)
    }
    if secondaryForegroundStyle.set {
      env.secondaryForegroundStyle = secondaryForegroundStyle.value
      shadowed?.append(.secondaryForegroundStyle)
    }
    if tertiaryForegroundStyle.set {
      env.tertiaryForegroundStyle = tertiaryForegroundStyle.value
      shadowed?.append(.tertiaryForegroundStyle)
    }
    applyFontOverrides(to: &env, shadowed: &shadowed)
    applyTextDecorationOverrides(to: &env, shadowed: &shadowed)
    if let containerCorner {
      let keys = env.setTrackingKeys(\.containerCornerStyle, to: containerCorner)
      shadowed?.append(contentsOf: keys)
    }
  }

  private func applyFontOverrides(
    to env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]?
  ) {
    if font.set {
      env.font = font.value
      env.semanticFont = nil
      shadowed?.append(contentsOf: [.font, .semanticFont])
      clearDesignAndFamily(in: &env, shadowed: &shadowed)
    }
    if semanticFont.set {
      env.semanticFont = semanticFont.value
      env.font = nil
      shadowed?.append(contentsOf: [.semanticFont, .font])
      let hasExplicitFace =
        (semanticFont.value?.hasExplicitCustomFamily ?? false)
        || (semanticFont.value?.hasExplicitDesign ?? false)
      if hasExplicitFace {
        clearDesignAndFamily(in: &env, shadowed: &shadowed)
      }
    }
    applyDesignWidthFamilyWeight(to: &env, shadowed: &shadowed)
  }

  private func clearDesignAndFamily(
    in env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]?
  ) {
    if !fontDesign.set {
      env.fontDesign = nil
      shadowed?.append(.fontDesign)
    }
    if !fontFamily.set {
      env.fontFamily = nil
      shadowed?.append(.fontFamily)
    }
  }

  private func applyDesignWidthFamilyWeight(
    to env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]?
  ) {
    if fontDesign.set {
      env.fontDesign = fontDesign.value
      shadowed?.append(.fontDesign)
      if !fontFamily.set {
        env.fontFamily = nil
        shadowed?.append(.fontFamily)
      }
    }
    if fontWidth.set {
      env.fontWidth = fontWidth.value
      shadowed?.append(.fontWidth)
    }
    if fontFamily.set {
      env.fontFamily = fontFamily.value
      shadowed?.append(.fontFamily)
      if !fontDesign.set {
        env.fontDesign = nil
        shadowed?.append(.fontDesign)
      }
    }
    if fontWeight.set {
      env.fontWeight = fontWeight.value
      shadowed?.append(.fontWeight)
      if !isBold.set {
        env.isBold = nil
        shadowed?.append(.isBold)
      }
    }
  }

  private func applyTextDecorationOverrides(
    to env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]?
  ) {
    if isBold.set {
      env.isBold = isBold.value
      shadowed?.append(.isBold)
      if let bold = isBold.value {
        env.fontWeight = bold ? .bold : .regular
        shadowed?.append(.fontWeight)
      }
    }
    if isItalic.set {
      env.isItalic = isItalic.value
      shadowed?.append(.isItalic)
    }
    if isUnderlined.set {
      env.isUnderlined = isUnderlined.value
      shadowed?.append(.isUnderlined)
    }
    if isStrikethrough.set {
      env.isStrikethrough = isStrikethrough.value
      shadowed?.append(.isStrikethrough)
    }
    if multilineAlignment.set {
      env.multilineTextAlignment = multilineAlignment.value
      shadowed?.append(.multilineTextAlignment)
    }
    if lineLimit.set {
      env.lineLimit = lineLimit.value
      shadowed?.append(.lineLimit)
    }
    if truncationMode.set {
      env.truncationMode = truncationMode.value
      shadowed?.append(.truncationMode)
    }
    if minimumScaleFactor.set {
      env.minimumScaleFactor = minimumScaleFactor.value
      shadowed?.append(.minimumScaleFactor)
    }
    if baselineOffset.set {
      env.baselineOffset = baselineOffset.value
      shadowed?.append(.baselineOffset)
    }
  }

  func apply(to env: inout EnvironmentValues) {
    var unused: [EnvironmentKeyID]? = nil
    apply(to: &env, shadowed: &unused)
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
