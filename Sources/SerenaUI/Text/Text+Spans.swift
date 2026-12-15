internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime
public import SerenaText

/// A run's non-shaping metadata, indexed by UTF-8 source range.
package struct TextLinkRange: Sendable, Equatable {
  var range: Range<Int>
  var url: String
  var linkID: String?
  var isDestination = true
  var isURL = true
  var selection: TextSelectionGranularity = .character
  var copyReplacement: String?
  var image: Image?
  var attachment: InlineAttachmentMetrics?
  var hasHoverPaint = false
  var open: InlineAction<@AppActor (String) -> Void>?
  var hover: InlineAction<@AppActor (Bool, LayoutRect, Bool) -> Void>?
  var menu: InlineAction<@AppActor () -> AnyView>?
  var showMenu: InlineAction<@AppActor (SIMD2<Float>) -> Void>?

  var onOpen: (@AppActor (String) -> Void)? {
    get { open?.value }
    set { open = newValue.map(InlineAction.init) }
  }

  init(range: Range<Int>, url: String, onOpen: (@AppActor (String) -> Void)? = nil) {
    self.range = range
    self.url = url
    self.onOpen = onOpen
  }

  init?(
    run: StyledTextRun, range: Range<Int>, allowedSchemes: Set<String>,
    fallback: (@AppActor (String) -> Void)?
  ) {
    let safe = run.link.flatMap { SerenaURLSanitizer.sanitize($0, allowedSchemes: allowedSchemes) }
    let identifier = run.link == nil ? run.linkID : nil
    self.range = range
    self.linkID = run.linkID
    self.url = safe ?? identifier ?? ""
    self.isURL = safe != nil
    self.isDestination = safe != nil || (identifier != nil && (run.open != nil || fallback != nil))
    self.selection = run.selectionGranularity
    self.copyReplacement = run.copyReplacement
    self.image = run.attachmentImage
    self.attachment = run.attachment
    self.hasHoverPaint = run.background?.hoverFill != nil || run.background?.hoverBorderColor != nil
    self.open = isDestination ? (run.open ?? fallback.map(InlineAction.init)) : nil
    self.hover = run.hover
    self.menu = run.menu
    guard isInteractive || selection != .character || copyReplacement != nil || image != nil
    else { return nil }
  }

  var isInteractive: Bool { isDestination || hover != nil || menu != nil || hasHoverPaint }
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
    for span in self.spans {
      guard let paint = span.background, paint.hoverFill != nil || paint.hoverBorderColor != nil
      else { continue }
      var interaction = TextLinkRange(range: span.range, url: "")
      interaction.isDestination = false
      interaction.hasHoverPaint = true
      self.linkRanges.append(interaction)
    }
  }

  /// Creates a rich `Text` node by concatenating styled runs into one string with exact UTF-8
  /// byte-range `TextSpan`s and optional glyph-accurate inline `TextLinkRange`s.
  public init(
    styledRuns: [StyledTextRun],
    style: TextStyle? = nil,
    allowedSchemes: Set<String> = [],
    onOpenLink: (@AppActor (String) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    var combined = ""
    var builtSpans: [TextSpan] = []
    var builtLinks: [TextLinkRange] = []
    builtSpans.reserveCapacity(styledRuns.count)
    var byteOffset = 0
    var activeGroup: Int?

    for run in styledRuns {
      let byteLength = run.text.utf8.count
      guard byteLength > 0 else { continue }
      combined.append(run.text)
      let range = byteOffset..<(byteOffset + byteLength)
      byteOffset += byteLength
      let span = run.span(range: range)
      if let group = run.linkGroup, activeGroup == group, let previous = builtLinks.last {
        builtLinks[builtLinks.count - 1].range = previous.range.lowerBound..<byteOffset
        builtSpans.append(span)
        continue
      }
      let metadata = TextLinkRange(
        run: run, range: range, allowedSchemes: allowedSchemes, fallback: onOpenLink
      )
      activeGroup = metadata?.isDestination == true ? run.linkGroup : nil
      if let metadata { builtLinks.append(metadata) }
      if metadata != nil || span != TextSpan(range: range) { builtSpans.append(span) }
    }

    self.init(combined, style: style, fileID: fileID, line: line, column: column)
    self.spans = builtSpans
    self.linkRanges = builtLinks
  }

  /// Expose the validated destination only for a single link covering the whole paragraph.
  package var standaloneLink: (url: String, hasHandler: Bool)? {
    guard linkRanges.count == 1, let link = linkRanges.first, link.isDestination, link.isURL,
      link.range == 0..<content.utf8.count
    else { return nil }
    return (link.url, link.onOpen != nil)
  }

  /// Attaches an explicit handler invoked when any inline link inside this `Text` is clicked.
  public func onOpenLink(_ action: @escaping @AppActor (String) -> Void) -> Text {
    var copy = self
    for idx in copy.linkRanges.indices where copy.linkRanges[idx].isDestination {
      copy.linkRanges[idx].onOpen = action
    }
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
  /// ranges and preserving each side's explicit inline style, weight, slant, size, and decoration.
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
    var mergedPending: [PendingStyleSpan] = []
    mergedSpans.reserveCapacity(lhs.spans.count + rhs.spans.count + 4)
    Self.appendMergedSpans(
      from: lhs,
      byteCount: lhsBytes,
      offset: 0,
      liftExplicitStyle: liftLhsExplicit,
      into: &mergedSpans,
      pending: &mergedPending
    )
    Self.appendMergedSpans(
      from: rhs,
      byteCount: rhsBytes,
      offset: lhsBytes,
      liftExplicitStyle: liftRhsExplicit,
      into: &mergedSpans,
      pending: &mergedPending
    )

    let pick: ((Text) -> String?) -> String? = {
      Self.selectNonEmpty(lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: $0)
    }
    let inheritedFontFamily = pick {
      $0.fontFamilyOverride ?? (baseExplicitStyle == nil ? $0.explicitStyle?.fontFamily : nil)
    }
    let inheritedAlignment = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes
    ) { $0.alignmentOverride ?? (baseExplicitStyle == nil ? $0.explicitStyle?.alignment : nil) }
    let inheritedMaxLines = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes
    ) { $0.maxLinesOverride ?? (baseExplicitStyle == nil ? $0.explicitStyle?.maxLines : nil) }
    let hasExplicitLimit =
      lhs.hasExplicitLineLimit || rhs.hasExplicitLineLimit || inheritedMaxLines != nil
    let inheritedFont = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: \.explicitFont
    )
    let inheritedDesign = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: \.fontDesignOverride
    )
    let inheritedWidth = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: \.fontWidthOverride
    )
    let inheritedTruncation = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: \.truncationModeOverride
    )
    let inheritedScale = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes,
      extract: \.minimumScaleFactorOverride
    )
    let inheritedBaselineOffset = Self.selectNonEmpty(
      lhs: lhs, lhsBytes: lhsBytes, rhs: rhs, rhsBytes: rhsBytes, extract: \.baselineOffsetOverride
    )
    let mergedLinks = Self.mergeLinkRanges(
      lhs: lhs.linkRanges, lhsBytes: lhsBytes, rhs: rhs.linkRanges, rhsBytes: rhsBytes
    )
    return Self(
      content: combinedContent, spans: mergedSpans, pendingStyleSpans: mergedPending,
      linkRanges: mergedLinks, explicitStyle: baseExplicitStyle,
      explicitFont: baseExplicitStyle == nil ? inheritedFont : nil,
      fontDesignOverride: inheritedDesign, fontWidthOverride: inheritedWidth,
      fontFamilyOverride: inheritedFontFamily, alignmentOverride: inheritedAlignment,
      maxLinesOverride: inheritedMaxLines, hasExplicitLineLimit: hasExplicitLimit,
      truncationModeOverride: inheritedTruncation, minimumScaleFactorOverride: inheritedScale,
      baselineOffsetOverride: inheritedBaselineOffset, provenance: lhs.provenance
    )
  }

  private static func mergeLinkRanges(
    lhs: [TextLinkRange],
    lhsBytes: Int,
    rhs: [TextLinkRange],
    rhsBytes: Int
  ) -> [TextLinkRange] {
    guard !lhs.isEmpty || !rhs.isEmpty else { return [] }
    var merged: [TextLinkRange] = []
    merged.reserveCapacity(lhs.count + rhs.count)
    for var link in lhs {
      let lo = min(max(link.range.lowerBound, 0), lhsBytes)
      let hi = min(max(link.range.upperBound, lo), lhsBytes)
      if lo < hi {
        link.range = lo..<hi
        merged.append(link)
      }
    }
    for var link in rhs {
      let lo = min(max(link.range.lowerBound, 0), rhsBytes)
      let hi = min(max(link.range.upperBound, lo), rhsBytes)
      if lo < hi {
        link.range = (lo + lhsBytes)..<(hi + lhsBytes)
        merged.append(link)
      }
    }
    return merged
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
    if lhsBytes == 0 { return (rhs.explicitStyle, false, false) }
    if rhsBytes == 0 { return (lhs.explicitStyle, false, false) }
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
    if lhsBytes > 0 && rhsBytes > 0 { return extract(lhs) ?? extract(rhs) }
    if lhsBytes > 0 { return extract(lhs) }
    if rhsBytes > 0 { return extract(rhs) }
    return extract(lhs) ?? extract(rhs)
  }

  private static func appendMergedSpans(
    from text: Text,
    byteCount: Int,
    offset: Int,
    liftExplicitStyle: Bool,
    into out: inout [TextSpan],
    pending: inout [PendingStyleSpan]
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
          letterSpacing: Self.sanitizeLetterSpacing(explicit.letterSpacing),
          fontFamily: explicit.fontFamily, fontFeatures: explicit.fontFeatures
        )
      )
    }
    let safeSize = Self.sanitizeFontSize(text.fontSizeOverride)
    let concreteColor = text.foregroundStyleOverride?.concreteColor
    let hasInlineSpan =
      concreteColor != nil || safeSize != nil || text.weightOverride != nil
      || text.fontStyleOverride != nil || text.underlineOverride != nil
      || text.strikethroughOverride != nil
    if hasInlineSpan {
      out.append(
        TextSpan(
          range: fullRange,
          color: concreteColor,
          fontSize: safeSize,
          weight: text.weightOverride,
          style: text.fontStyleOverride,
          underline: text.underlineOverride,
          strikethrough: text.strikethroughOverride
        )
      )
    }
    if let fgStyle = text.foregroundStyleOverride, concreteColor == nil {
      pending.append(PendingStyleSpan(range: fullRange, style: fgStyle))
    }
    out.append(contentsOf: Self.clampedSpans(text.spans, byteCount: byteCount, offset: offset))
    for item in text.pendingStyleSpans {
      let lo = min(max(item.range.lowerBound, 0), byteCount)
      let hi = min(max(item.range.upperBound, lo), byteCount)
      guard lo < hi else { continue }
      pending.append(PendingStyleSpan(range: (lo + offset)..<(hi + offset), style: item.style))
    }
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

extension Text {
  @AppActor
  internal func resolveTextStyle(
    environment: EnvironmentValues,
    patch: StylePatch
  ) -> TextStyle {
    var style = resolveBaseTextStyle(environment: environment)
    if let envStyle = environment.foregroundStyle {
      style.color = envStyle.resolve(in: environment).primaryColor
    }
    let allowsEnvFamily =
      explicitStyle == nil
      && !(explicitFont?.hasExplicitCustomFamily ?? false)
      && !(explicitFont?.hasExplicitDesign ?? false)
      && fontDesignOverride == nil
      && environment.font == nil
      && !(environment.semanticFont?.hasExplicitCustomFamily ?? false)
      && !(environment.semanticFont?.hasExplicitDesign ?? false)
    if let envFamily = environment.fontFamily, allowsEnvFamily {
      style.fontFamily = envFamily
    }
    if let envWeight = environment.fontWeight { style.weight = envWeight }
    if let envBold = environment.isBold { style.weight = envBold ? .bold : .regular }
    if let envItalic = environment.isItalic { style.style = envItalic ? .italic : .normal }
    if let envUnderline = environment.isUnderlined { style.underline = envUnderline }
    if let envStrike = environment.isStrikethrough { style.strikethrough = envStrike }
    if let envAlign = environment.multilineTextAlignment { style.alignment = envAlign }
    if let envLimit = environment.lineLimit { style.maxLines = envLimit }
    if let envTrunc = environment.truncationMode { style.truncationMode = envTrunc }
    if let envMinScale = environment.minimumScaleFactor { style.minimumScaleFactor = envMinScale }
    if let envBaseline = environment.baselineOffset { style.baselineOffset = envBaseline }
    if environment.layoutDirection == .rightToLeft && style.direction == .auto {
      style.direction = .rtl
    }

    if let fontFamilyOverride { style.fontFamily = fontFamilyOverride }
    if let fontSizeOverride { style.fontSize = fontSizeOverride }
    if let weightOverride { style.weight = weightOverride }
    if let fontStyleOverride { style.style = fontStyleOverride }
    if let foregroundStyleOverride {
      style.color = foregroundStyleOverride.resolve(in: environment).primaryColor
    }
    if let alignmentOverride { style.alignment = alignmentOverride }
    if hasExplicitLineLimit { style.maxLines = maxLinesOverride }
    if let truncationModeOverride { style.truncationMode = truncationModeOverride }
    if let minimumScaleFactorOverride { style.minimumScaleFactor = minimumScaleFactorOverride }
    if let baselineOffsetOverride { style.baselineOffset = baselineOffsetOverride }
    if let underlineOverride { style.underline = underlineOverride }
    if let strikethroughOverride { style.strikethrough = strikethroughOverride }

    if let patchColor = patch.textColor, foregroundStyleOverride == nil {
      style.color = patchColor
    }
    if let patchSize = patch.fontSize, fontSizeOverride == nil {
      style.fontSize = patchSize
    }
    style.fontSize *= effectiveTextScale(in: environment)
    return style
  }

  @AppActor
  internal func effectiveTextScale(in environment: EnvironmentValues) -> Float {
    if explicitStyle == nil {
      let font = explicitFont ?? (environment.font == nil ? environment.semanticFont : nil)
      if font?.isFixedSize == true { return 1 }
    }
    return environment.textScale
  }

  @AppActor
  private func resolveBaseTextStyle(environment: EnvironmentValues) -> TextStyle {
    let effectiveDesign = fontDesignOverride ?? environment.fontDesign
    let effectiveWidth = fontWidthOverride ?? environment.fontWidth
    if let explicitStyle {
      var style = explicitStyle
      if let fontDesignOverride {
        style.fontFamily = fontDesignOverride.resolvedFontFamily(
          defaultFamily: style.fontFamily,
          monospacedFamily: environment.theme.typography.mono.fontFamily
        )
      }
      if let fontWidthOverride {
        style.fontWidth = fontWidthOverride.widthPercentage
      }
      return style
    }
    if let explicitFont {
      return explicitFont.resolvedTextStyle(
        in: environment.theme,
        designOverride: effectiveDesign,
        widthOverride: effectiveWidth
      )
    }
    if let envStyle = environment.font {
      var style = envStyle
      if let fontDesignOverride {
        style.fontFamily = fontDesignOverride.resolvedFontFamily(
          defaultFamily: style.fontFamily,
          monospacedFamily: environment.theme.typography.mono.fontFamily
        )
      }
      if let effectiveWidth {
        style.fontWidth = effectiveWidth.widthPercentage
      }
      return style
    }
    if let envFont = environment.semanticFont {
      return envFont.resolvedTextStyle(
        in: environment.theme,
        designOverride: effectiveDesign,
        widthOverride: effectiveWidth
      )
    }
    var style = environment.theme.typography.body
    if let effectiveDesign {
      style.fontFamily = effectiveDesign.resolvedFontFamily(
        defaultFamily: style.fontFamily,
        monospacedFamily: environment.theme.typography.mono.fontFamily
      )
    }
    if let effectiveWidth {
      style.fontWidth = effectiveWidth.widthPercentage
    }
    return style
  }
}
