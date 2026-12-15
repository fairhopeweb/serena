/// Binary-search `.minimumScaleFactor` font-size resolution for `TextSystem`.
extension TextSystem {
  internal mutating func resolveMinimumScaleFactorIfNeeded(
    initial: TextLayout,
    text: String,
    spans: [TextSpan],
    style: TextStyle,
    maxWidth: Float?
  ) -> TextLayout {
    let minFactor = TextStyle.sanitizeMinimumScaleFactor(style.minimumScaleFactor)
    guard minFactor < 1.0, style.fontSize.isFinite && style.fontSize > 0.0 else {
      return initial
    }
    guard let rawW = maxWidth, rawW.isFinite else {
      return initial
    }
    let constrainedW = max(rawW, 0.0)
    let fits: (TextLayout) -> Bool = { candidate in
      !candidate.wasTruncated && candidate.width <= constrainedW + 1e-3
    }
    guard !fits(initial) else {
      return initial
    }

    let minSize = min(style.fontSize, max(style.fontSize * minFactor, 0.5))
    let minLayout = layoutAtScaledFontSize(
      minSize, baseFontSize: style.fontSize, text: text, spans: spans, style: style,
      maxWidth: maxWidth
    )
    guard fits(minLayout) else {
      return minLayout
    }

    var lo = minSize
    var hi = style.fontSize
    var best = minLayout
    for _ in 0..<6 {
      let mid = (lo + hi) * 0.5
      let candidate = layoutAtScaledFontSize(
        mid, baseFontSize: style.fontSize, text: text, spans: spans, style: style,
        maxWidth: maxWidth
      )
      if fits(candidate) {
        best = candidate
        lo = mid
      } else {
        hi = mid
      }
    }
    return best
  }

  private mutating func layoutAtScaledFontSize(
    _ fontSize: Float,
    baseFontSize: Float,
    text: String,
    spans: [TextSpan],
    style: TextStyle,
    maxWidth: Float?
  ) -> TextLayout {
    var scaledStyle = style
    scaledStyle.fontSize = fontSize
    scaledStyle.minimumScaleFactor = 1.0
    let ratio = fontSize / max(baseFontSize, 1e-4)
    let scaledSpans: [TextSpan] =
      spans.isEmpty
      ? []
      : spans.map { span in
        var updated = span
        if let spanSize = span.fontSize, spanSize.isFinite && spanSize > 0.0 {
          updated.fontSize = min(spanSize, max(spanSize * ratio, 0.5))
        }
        return updated
      }
    let face = resolveFontCached(for: scaledStyle)
    let shapeKey = ShapeCacheKey(
      text: text,
      spans: scaledSpans,
      style: scaledStyle,
      faceID: face.faceID,
      registryGeneration: registryGeneration,
      shaperBackendName: shaperBackend.backendName
    )
    let shaped = lookupOrShape(
      key: shapeKey, text: text, spans: scaledSpans, style: scaledStyle, face: face
    ).shaped
    return TextLayoutEngine.wrap(
      shaped: shaped, style: scaledStyle, maxWidth: maxWidth, face: face, faces: facesByID
    )
  }
}
