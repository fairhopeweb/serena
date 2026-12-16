internal import SerenaCore
internal import SerenaText

extension LoweringSession {
  /// Editable leaves use the same font, variation axes and accessibility scaling as Text.
  /// Keep the control's own foreground and placeholder colors independent of surrounding labels.
  @AppActor
  internal func editableTextStyle(
    patch: StylePatch, showingPlaceholder: Bool = false, lineHeight: Float? = nil
  ) -> TextStyle {
    var style = Text("").resolveTextStyle(environment: environment, patch: patch)
    let palette = environment.theme.palette
    style.color =
      showingPlaceholder
      ? palette.foregroundSubtle
      : (patch.foregroundStyle?.resolve(in: environment).primaryColor
        ?? patch.textColor ?? palette.foreground)
    if let weight = patch.fontWeight { style.weight = weight }
    // A point-height editor grows for taller runs without multiplying the face's line gap.
    if lineHeight != nil || environment.font == nil { style.lineHeightMultiple = 1 }
    style.editableLineHeight = lineHeight ?? 0
    return style
  }
}
