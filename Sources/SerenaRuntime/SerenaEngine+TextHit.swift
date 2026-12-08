public import SerenaLayout
import SerenaText

/// `@AppActor` interactive text hit-testing, caret geometry, and word/line selection helpers.
extension AppSession {
  /// Returns the committed text string retained for `nodeID`, or `nil` when `nodeID` is not a
  /// committed text node.
  public func committedText(for nodeID: NodeID) -> String? {
    previousTextByNodeID[nodeID]?.text
  }

  /// Returns the absolute top-left origin of `nodeID`'s inner text content box in logical points
  /// (accounting for the node's own padding and border insets).
  public func textContentOrigin(for nodeID: NodeID) -> SIMD2<Float>? {
    guard let rect = lastLayoutRect(for: nodeID) else {
      return nil
    }
    guard let layoutID = layoutNodeID(for: nodeID), let style = layoutStore.style(of: layoutID)
    else {
      return SIMD2(rect.x, rect.y)
    }
    let insetX =
      Self.finiteNonNegative(style.padding.leading)
      + Self.finiteNonNegative(style.border.leading)
    let insetY =
      Self.finiteNonNegative(style.padding.top) + Self.finiteNonNegative(style.border.top)
    return SIMD2(rect.x + insetX, rect.y + insetY)
  }

  /// Maps `localPoint` (in `nodeID`'s inner text-content coordinates) to the closest valid UTF-8
  /// cluster byte offset, or `nil` when `nodeID` is not a committed text node.
  public func hitTestText(nodeID: NodeID, localPoint: SIMD2<Float>) -> Int? {
    guard let (_, laidOut, defaultLineHeight) = resolvedTextLayout(for: nodeID) else {
      return nil
    }
    return laidOut.hitTest(point: localPoint, defaultLineHeight: defaultLineHeight)
  }

  /// Returns the visual caret rectangle in `nodeID`'s local text-content coordinates for
  /// `byteOffset`, or `nil` when `nodeID` is not a committed text node.
  public func textCaretRect(
    nodeID: NodeID,
    byteOffset: Int,
    caretWidth: Float = 1.5
  ) -> LayoutRect? {
    guard let (_, laidOut, defaultLineHeight) = resolvedTextLayout(for: nodeID) else {
      return nil
    }
    let rect = laidOut.caretRect(
      forByteOffset: byteOffset,
      caretWidth: caretWidth,
      defaultLineHeight: defaultLineHeight
    )
    return LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  /// Returns visual selection highlight rectangles in `nodeID`'s local text-content coordinates
  /// covering `range`, or an empty array when `nodeID` is not a committed text node.
  public func textSelectionRects(nodeID: NodeID, range: Range<Int>) -> [LayoutRect] {
    guard let (_, laidOut, defaultLineHeight) = resolvedTextLayout(for: nodeID) else {
      return []
    }
    return laidOut.selectionRects(for: range, defaultLineHeight: defaultLineHeight).map { rect in
      LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
  }

  /// Returns the UTF-8 byte range of the laid-out visual line containing `byteOffset`, or `nil`
  /// when `nodeID` is not a committed text node.
  public func textLineRange(nodeID: NodeID, byteOffset: Int) -> Range<Int>? {
    guard let (_, laidOut, _) = resolvedTextLayout(for: nodeID) else {
      return nil
    }
    return laidOut.lineRange(atByteOffset: byteOffset)
  }

  /// Returns the UTF-8 byte range of the word at `byteOffset` in `nodeID`'s retained text, or
  /// `nil` when `nodeID` is not a committed text node.
  public func textWordRange(nodeID: NodeID, byteOffset: Int) -> Range<Int>? {
    guard let spec = previousTextByNodeID[nodeID] else {
      return nil
    }
    return TextLayout.wordRange(atByteOffset: byteOffset, in: spec.text)
  }

  private func resolvedTextLayout(
    for nodeID: NodeID
  ) -> (spec: CachedTextSpec, layout: TextLayout, defaultLineHeight: Float)? {
    guard let spec = previousTextByNodeID[nodeID] else {
      return nil
    }
    let rect = lastLayoutRect(for: nodeID) ?? .zero
    let horizontalInset: Float
    if let layoutID = layoutNodeID(for: nodeID), let style = layoutStore.style(of: layoutID) {
      horizontalInset =
        Self.finiteNonNegative(style.padding.leading)
        + Self.finiteNonNegative(style.padding.trailing)
        + Self.finiteNonNegative(style.border.leading)
        + Self.finiteNonNegative(style.border.trailing)
    } else {
      horizontalInset = 0
    }
    let contentWidth = max(0, Self.finiteNonNegative(rect.width) - horizontalInset)
    let wrapWidth: Float = contentWidth > 0 ? (contentWidth + 0.01) : 0.0
    let laidOut = textSystem.layout(
      text: spec.text,
      spans: spec.spans,
      style: spec.style,
      maxWidth: wrapWidth
    )
    let face = textSystem.resolveFont(for: spec.style)
    let computedLineH = face.metrics.lineHeight(
      forFontSize: spec.style.fontSize,
      multiple: spec.style.lineHeightMultiple
    )
    let safeFontSize =
      (spec.style.fontSize.isFinite && spec.style.fontSize > 0) ? spec.style.fontSize : 16.0
    let safeMult =
      (spec.style.lineHeightMultiple.isFinite && spec.style.lineHeightMultiple > 0)
      ? max(spec.style.lineHeightMultiple, 1.0)
      : 1.0
    let rawFallback = safeFontSize * safeMult
    let fallbackH: Float = (rawFallback.isFinite && rawFallback > 0) ? rawFallback : 16.0
    let defaultLineHeight =
      (computedLineH.isFinite && computedLineH > 0) ? computedLineH : fallbackH
    return (spec, laidOut, defaultLineHeight)
  }
}
