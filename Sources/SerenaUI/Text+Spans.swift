public import SerenaCore
public import SerenaText

/// Declarative styled segment used to construct rich multi-span `SerenaUI.Text` nodes.
public struct StyledTextRun: Sendable, Equatable, Hashable {
  public var text: String
  public var color: Color?
  public var fontSize: Float?
  public var weight: FontWeight?
  public var italic: Bool
  public var underline: Bool
  public var strikethrough: Bool
  public var letterSpacing: Float?

  public init(
    _ text: String,
    color: Color? = nil,
    fontSize: Float? = nil,
    weight: FontWeight? = nil,
    italic: Bool = false,
    underline: Bool = false,
    strikethrough: Bool = false,
    letterSpacing: Float? = nil
  ) {
    self.text = text
    self.color = color
    self.fontSize = fontSize.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    self.weight = weight
    self.italic = italic
    self.underline = underline
    self.strikethrough = strikethrough
    self.letterSpacing = letterSpacing.flatMap { $0.isFinite ? $0 : nil }
  }

  public init(
    text: String,
    color: Color? = nil,
    fontSize: Float? = nil,
    weight: FontWeight? = nil,
    italic: Bool = false,
    underline: Bool = false,
    strikethrough: Bool = false,
    letterSpacing: Float? = nil
  ) {
    self.init(
      text,
      color: color,
      fontSize: fontSize,
      weight: weight,
      italic: italic,
      underline: underline,
      strikethrough: strikethrough,
      letterSpacing: letterSpacing
    )
  }

  internal var sanitizedFontSize: Float? {
    fontSize.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
  }

  internal var sanitizedLetterSpacing: Float? {
    letterSpacing.flatMap { $0.isFinite ? $0 : nil }
  }

  internal var hasStyleOverrides: Bool {
    color != nil || sanitizedFontSize != nil || weight != nil || italic || underline
      || strikethrough || sanitizedLetterSpacing != nil
  }
}

extension Text {
  /// Creates a rich `Text` node with explicit UTF-8 byte-range `TextSpan` style overrides.
  public init(
    _ content: String,
    spans: [TextSpan],
    style: TextStyle? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(content, style: style, fileID: fileID, line: line, column: column)
    self.spans = Self.clampedSpans(spans, byteCount: content.utf8.count, offset: 0)
  }

  /// Creates a rich `Text` node by concatenating styled runs into one string with exact UTF-8
  /// byte-range `TextSpan`s.
  public init(
    styledRuns: [StyledTextRun],
    style: TextStyle? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    var combined = ""
    var builtSpans: [TextSpan] = []
    builtSpans.reserveCapacity(styledRuns.count)
    var byteOffset = 0

    for run in styledRuns {
      let byteLength = run.text.utf8.count
      guard byteLength > 0 else { continue }
      combined.append(run.text)
      let range = byteOffset..<(byteOffset + byteLength)
      byteOffset += byteLength
      if run.hasStyleOverrides {
        builtSpans.append(
          TextSpan(
            range: range,
            color: run.color,
            fontSize: run.sanitizedFontSize,
            weight: run.weight,
            style: run.italic ? .italic : nil,
            underline: run.underline ? true : nil,
            strikethrough: run.strikethrough ? true : nil,
            letterSpacing: run.sanitizedLetterSpacing
          )
        )
      }
    }

    self.init(combined, style: style, fileID: fileID, line: line, column: column)
    self.spans = builtSpans
  }

  /// Sets an inline text color override while preserving the `Text` type for `+` concatenation.
  public func color(_ color: Color) -> Text {
    var copy = self
    copy.colorOverride = color
    return copy
  }

  /// Sets an inline font weight override while preserving the `Text` type for `+` concatenation.
  public func weight(_ weight: FontWeight) -> Text {
    var copy = self
    copy.weightOverride = weight
    return copy
  }

  /// Sets bold or regular weight while preserving the `Text` type for `+` concatenation.
  public func bold(_ enabled: Bool = true) -> Text {
    var copy = self
    copy.weightOverride = enabled ? .bold : .regular
    return copy
  }

  /// Sets italic or normal slant while preserving the `Text` type for `+` concatenation.
  public func italic(_ enabled: Bool = true) -> Text {
    var copy = self
    copy.fontStyleOverride = enabled ? .italic : .normal
    return copy
  }

  /// Sets an inline font size override while preserving the `Text` type for `+` concatenation.
  public func size(_ fontSize: Float) -> Text {
    guard fontSize.isFinite && fontSize > 0 else {
      return self
    }
    var copy = self
    copy.fontSizeOverride = fontSize
    return copy
  }

  /// Concatenates two `Text` views into a single rich `Text` node, shifting UTF-8 `TextSpan`
  /// ranges and preserving each side's explicit inline color, weight, slant, size, and decoration.
  public static func + (lhs: Text, rhs: Text) -> Text {
    let lhsBytes = lhs.content.utf8.count
    let rhsBytes = rhs.content.utf8.count
    let combinedContent = lhs.content + rhs.content

    let (baseExplicitStyle, liftLhsExplicit, liftRhsExplicit) = Self.resolveExplicitStyleMerge(
      lhs: lhs,
      lhsBytes: lhsBytes,
      rhs: rhs,
      rhsBytes: rhsBytes
    )

    var mergedSpans: [TextSpan] = []
    mergedSpans.reserveCapacity(lhs.spans.count + rhs.spans.count + 4)
    Self.appendMergedSpans(
      from: lhs,
      byteCount: lhsBytes,
      offset: 0,
      liftExplicitStyle: liftLhsExplicit,
      into: &mergedSpans
    )
    Self.appendMergedSpans(
      from: rhs,
      byteCount: rhsBytes,
      offset: lhsBytes,
      liftExplicitStyle: liftRhsExplicit,
      into: &mergedSpans
    )

    let inheritedFontFamily = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes
    ) { text in
      text.fontFamilyOverride ?? (baseExplicitStyle == nil ? text.explicitStyle?.fontFamily : nil)
    }
    let inheritedAlignment = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes
    ) { text in
      text.alignmentOverride ?? (baseExplicitStyle == nil ? text.explicitStyle?.alignment : nil)
    }
    let inheritedMaxLines = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes
    ) { text in
      text.maxLinesOverride ?? (baseExplicitStyle == nil ? text.explicitStyle?.maxLines : nil)
    }

    return Self(
      content: combinedContent,
      spans: mergedSpans,
      explicitStyle: baseExplicitStyle,
      fontFamilyOverride: inheritedFontFamily,
      alignmentOverride: inheritedAlignment,
      maxLinesOverride: inheritedMaxLines,
      provenance: lhs.provenance
    )
  }

  private static func resolveExplicitStyleMerge(
    lhs: Text,
    lhsBytes: Int,
    rhs: Text,
    rhsBytes: Int
  ) -> (base: TextStyle?, liftLhs: Bool, liftRhs: Bool) {
    if lhsBytes == 0 && rhsBytes == 0 {
      return (lhs.explicitStyle ?? rhs.explicitStyle, false, false)
    }
    if lhsBytes == 0 {
      return (rhs.explicitStyle, false, false)
    }
    if rhsBytes == 0 {
      return (lhs.explicitStyle, false, false)
    }
    if lhs.explicitStyle == rhs.explicitStyle {
      return (lhs.explicitStyle, false, false)
    }
    return (nil, lhs.explicitStyle != nil, rhs.explicitStyle != nil)
  }

  private static func selectNonEmpty<T>(
    lhs: Text,
    lhsBytes: Int,
    rhs: Text,
    rhsBytes: Int,
    extract: (Text) -> T?
  ) -> T? {
    if lhsBytes > 0 && rhsBytes > 0 {
      return extract(lhs) ?? extract(rhs)
    }
    if lhsBytes > 0 {
      return extract(lhs)
    }
    if rhsBytes > 0 {
      return extract(rhs)
    }
    return extract(lhs) ?? extract(rhs)
  }

  private static func appendMergedSpans(
    from text: Text,
    byteCount: Int,
    offset: Int,
    liftExplicitStyle: Bool,
    into out: inout [TextSpan]
  ) {
    guard byteCount > 0 else { return }
    let fullRange = offset..<(offset + byteCount)
    if liftExplicitStyle, let explicit = text.explicitStyle {
      out.append(
        TextSpan(
          range: fullRange,
          color: explicit.color,
          fontSize: Self.sanitizeFontSize(explicit.fontSize),
          weight: explicit.weight,
          style: explicit.style,
          underline: explicit.underline,
          strikethrough: explicit.strikethrough,
          letterSpacing: Self.sanitizeLetterSpacing(explicit.letterSpacing)
        )
      )
    }
    let safeSize = Self.sanitizeFontSize(text.fontSizeOverride)
    let hasOverrides =
      text.colorOverride != nil || safeSize != nil || text.weightOverride != nil
      || text.fontStyleOverride != nil || text.underlineOverride != nil
      || text.strikethroughOverride != nil
    if hasOverrides {
      out.append(
        TextSpan(
          range: fullRange,
          color: text.colorOverride,
          fontSize: safeSize,
          weight: text.weightOverride,
          style: text.fontStyleOverride,
          underline: text.underlineOverride,
          strikethrough: text.strikethroughOverride
        )
      )
    }
    out.append(contentsOf: Self.clampedSpans(text.spans, byteCount: byteCount, offset: offset))
  }

  private static func sanitizeFontSize(_ value: Float?) -> Float? {
    value.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
  }

  private static func sanitizeLetterSpacing(_ value: Float?) -> Float? {
    value.flatMap { $0.isFinite ? $0 : nil }
  }

  private static func clampedSpans(
    _ spans: [TextSpan],
    byteCount: Int,
    offset: Int
  ) -> [TextSpan] {
    guard byteCount > 0, !spans.isEmpty else { return [] }
    var result: [TextSpan] = []
    result.reserveCapacity(spans.count)
    for var span in spans {
      let lo = min(max(span.range.lowerBound, 0), byteCount)
      let hi = min(max(span.range.upperBound, lo), byteCount)
      guard lo < hi else { continue }
      span.range = (lo + offset)..<(hi + offset)
      span.fontSize = Self.sanitizeFontSize(span.fontSize)
      span.letterSpacing = Self.sanitizeLetterSpacing(span.letterSpacing)
      result.append(span)
    }
    return result
  }
}
