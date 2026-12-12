extension TextLayout {
  /// Standalone edit commands have no viewport or registered faces. Shape against the bundled
  /// default face without constructing the renderer's atlas or cache hierarchy.
  package static func unwrapped(_ text: String, spans: [TextSpan]) -> TextLayout {
    let style = TextStyle()
    let face = BundledFonts.interRegular
    let shaped = TextShaper.shape(
      text: text, spans: spans, style: style, face: face, backend: TextSystem.defaultShaperBackend()
    )
    return TextLayoutEngine.wrap(shaped: shaped, style: style, maxWidth: nil, face: face)
  }
}
