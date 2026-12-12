import SerenaCore
import SerenaLayout
import SerenaText

extension AppTextEmitter {
  @discardableResult
  internal func setReadOnlySelectionHighlights(
    _ highlights: [NodeID: (range: Range<Int>, color: Color)]
  ) -> Bool {
    if readOnlySelectionHighlights.count == highlights.count {
      var identical = true
      for (id, entry) in highlights {
        guard let prev = readOnlySelectionHighlights[id],
          prev.range == entry.range && prev.color == entry.color
        else {
          identical = false
          break
        }
      }
      if identical { return false }
    }
    readOnlySelectionHighlights = highlights
    selectionHighlightEpoch &+= 1
    return true
  }

  @discardableResult
  internal func clearReadOnlySelectionHighlights() -> Bool {
    guard !readOnlySelectionHighlights.isEmpty else { return false }
    readOnlySelectionHighlights.removeAll(keepingCapacity: true)
    selectionHighlightEpoch &+= 1
    return true
  }

  internal func retainedTextSpec(
    for nodeID: NodeID,
    layoutIDByNodeID: [NodeID: LayoutNodeID]
  ) -> CachedTextSpec? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return textByLayoutID[layoutID]
  }

  internal func hitTestTextCharacter(
    nodeID: NodeID,
    localPoint: SIMD2<Float>,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> Int? {
    guard
      let (_, laidOut, defaultLineHeight) = resolvedTextLayout(
        for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
      )
    else {
      return nil
    }
    return laidOut.characterByteOffset(at: localPoint, defaultLineHeight: defaultLineHeight)
  }

  internal func hitTestText(
    nodeID: NodeID,
    localPoint: SIMD2<Float>,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> TextCaret? {
    guard
      let (_, laidOut, defaultLineHeight) = resolvedTextLayout(
        for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
      )
    else {
      return nil
    }
    return laidOut.hitTestCaret(point: localPoint, defaultLineHeight: defaultLineHeight)
  }

  internal func textCaretRect(
    nodeID: NodeID,
    byteOffset: Int,
    caretWidth: Float,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> LayoutRect? {
    guard
      let (_, laidOut, defaultLineHeight) = resolvedTextLayout(
        for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
      )
    else {
      return nil
    }
    let rect = laidOut.caretRect(
      forByteOffset: byteOffset, caretWidth: caretWidth, defaultLineHeight: defaultLineHeight
    )
    return LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  internal func textSelectionRects(
    nodeID: NodeID,
    range: Range<Int>,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> [LayoutRect] {
    guard
      let (_, laidOut, defaultLineHeight) = resolvedTextLayout(
        for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
      )
    else {
      return []
    }
    return laidOut.selectionRects(for: range, defaultLineHeight: defaultLineHeight).map { rect in
      LayoutRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }
  }

  internal func textLineRange(
    nodeID: NodeID,
    caret: TextCaret,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> Range<Int>? {
    guard
      let (_, laidOut, _) = resolvedTextLayout(
        for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
        layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
      )
    else {
      return nil
    }
    return laidOut.lineRange(for: caret)
  }

  internal func textWordRange(
    nodeID: NodeID,
    byteOffset: Int,
    layoutIDByNodeID: [NodeID: LayoutNodeID]
  ) -> Range<Int>? {
    guard let spec = retainedTextSpec(for: nodeID, layoutIDByNodeID: layoutIDByNodeID) else {
      return nil
    }
    return TextLayout.wordRange(atByteOffset: byteOffset, in: spec.text)
  }

  internal func textWrapWidth(
    for nodeID: NodeID,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?
  ) -> Float {
    let rect = lastLayoutRect ?? .zero
    let horizontalInset: Float
    if let layoutID = layoutIDByNodeID[nodeID], let style = layoutStore.style(of: layoutID) {
      horizontalInset =
        AppSession.finiteNonNegative(style.padding.leading)
        + AppSession.finiteNonNegative(style.padding.trailing)
        + AppSession.finiteNonNegative(style.border.leading)
        + AppSession.finiteNonNegative(style.border.trailing)
    } else {
      horizontalInset = 0
    }
    let contentWidth = max(0, AppSession.finiteNonNegative(rect.width) - horizontalInset)
    return contentWidth > 0 ? (contentWidth + 0.01) : 0.0
  }

  internal func resolvedTextLayout(
    for nodeID: NodeID,
    layoutIDByNodeID: [NodeID: LayoutNodeID],
    layoutStore: borrowing LayoutStore,
    lastLayoutRect: LayoutRect?,
    editing text: String? = nil,
    spans: [TextSpan] = []
  ) -> (spec: CachedTextSpec, layout: TextLayout, defaultLineHeight: Float)? {
    guard let spec = retainedTextSpec(for: nodeID, layoutIDByNodeID: layoutIDByNodeID) else {
      return nil
    }
    let wrapWidth = textWrapWidth(
      for: nodeID, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect
    )
    // A pending single-line edit can outgrow the width of its committed text leaf.
    let unbounded = text != nil && spec.style.maxLines == 1
    let laidOut = textSystem.layout(
      text: text ?? spec.text, spans: text == nil ? spec.spans : spans, style: spec.style,
      maxWidth: unbounded ? nil : wrapWidth
    )
    let face = textSystem.resolveFont(for: spec.style)
    let computedLineH = face.metrics.lineHeight(
      forFontSize: spec.style.fontSize, multiple: spec.style.lineHeightMultiple
    )
    let safeFontSize =
      (spec.style.fontSize.isFinite && spec.style.fontSize > 0) ? spec.style.fontSize : 16.0
    let safeMult =
      (spec.style.lineHeightMultiple.isFinite && spec.style.lineHeightMultiple > 0)
      ? max(spec.style.lineHeightMultiple, 1.0) : 1.0
    let rawFallback = safeFontSize * safeMult
    let fallbackH: Float = (rawFallback.isFinite && rawFallback > 0) ? rawFallback : 16.0
    let defaultLineHeight =
      (computedLineH.isFinite && computedLineH > 0) ? computedLineH : fallbackH
    return (spec, laidOut, defaultLineHeight)
  }
}
