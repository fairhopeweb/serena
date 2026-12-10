public import SerenaCore
public import SerenaLayout
import SerenaText

/// `@AppActor` interactive text hit-testing, caret geometry, selection highlights, and custom
/// layout container helpers.
extension AppSession {
  /// Returns the computed first text baseline of `nodeID` relative to its border-box top, if any.
  public func firstBaseline(for nodeID: NodeID) -> Float? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return layoutStore.firstBaseline(of: layoutID)
  }

  /// Returns the computed last text baseline of `nodeID` relative to its border-box top, if any.
  public func lastBaseline(for nodeID: NodeID) -> Float? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return layoutStore.lastBaseline(of: layoutID)
  }

  /// Marks `childLayoutID` as hidden (unplaced) by `containerID` during the active
  /// `DisplayMode.custom` `.performLayout` pass so unchosen candidates emit zero pixels and hits.
  public static func markCustomChildHidden(
    _ childLayoutID: LayoutNodeID,
    in containerID: NodeID
  ) {
    guard let session = activeLayoutSession,
      let childNodeID = session.nodeID(forLayoutID: childLayoutID)
    else {
      return
    }
    session.hiddenCustomChildNodeIDsByContainer[containerID, default: []].insert(childNodeID)
  }

  /// Returns `true` when `nodeID` (or an ancestor) was hidden by an enclosing `DisplayMode.custom`
  /// container such as `ViewThatFits` during the latest commit.
  public func isCustomChildHidden(_ nodeID: NodeID) -> Bool {
    hiddenCustomNodeIDs.contains(nodeID)
  }

  /// Replaces the active read-only text selection highlights rendered behind text on committed
  /// `NodeID`s, returning `true` if the highlight map changed.
  @discardableResult
  public func setReadOnlySelectionHighlights(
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

  /// Clears all active read-only text selection highlights, returning `true` if any were present.
  @discardableResult
  public func clearReadOnlySelectionHighlights() -> Bool {
    guard !readOnlySelectionHighlights.isEmpty else { return false }
    readOnlySelectionHighlights.removeAll(keepingCapacity: true)
    selectionHighlightEpoch &+= 1
    return true
  }

  internal func reconcileCustomLayout(
    _ nextBox: CustomLayoutBox?,
    nodeID: NodeID,
    layoutID: LayoutNodeID
  ) {
    if let nextBox {
      let prev = customLayoutByLayoutID[layoutID]
      customLayoutByLayoutID[layoutID] = nextBox
      let unchanged = prev != nil && nextBox.cacheKey != 0 && prev?.cacheKey == nextBox.cacheKey
      if !unchanged {
        layoutStore.markDirty(layoutID)
      }
    } else if customLayoutByLayoutID.removeValue(forKey: layoutID) != nil {
      hiddenCustomChildNodeIDsByContainer.removeValue(forKey: nodeID)
      layoutStore.markDirty(layoutID)
    }
  }

  internal func rebuildAllHiddenCustomNodeIDs() {
    if hiddenCustomChildNodeIDsByContainer.isEmpty {
      if !allHiddenCustomDirectNodeIDs.isEmpty {
        allHiddenCustomDirectNodeIDs.removeAll(keepingCapacity: true)
        hiddenCustomEpoch &+= 1
      }
      return
    }
    scratchHiddenCustomNodeIDs.removeAll(keepingCapacity: true)
    for hiddenSet in hiddenCustomChildNodeIDsByContainer.values {
      for id in hiddenSet {
        scratchHiddenCustomNodeIDs.insert(id)
      }
    }
    if scratchHiddenCustomNodeIDs != allHiddenCustomDirectNodeIDs {
      swap(&allHiddenCustomDirectNodeIDs, &scratchHiddenCustomNodeIDs)
      hiddenCustomEpoch &+= 1
    }
  }

  /// Maps `localPoint` (in `nodeID`'s inner text-content coordinates) to the UTF-8 byte start
  /// offset of the exact glyph cluster containing `localPoint`, or `nil` when outside all glyphs.
  public func hitTestTextCharacter(nodeID: NodeID, localPoint: SIMD2<Float>) -> Int? {
    guard let (_, laidOut, defaultLineHeight) = resolvedTextLayout(for: nodeID) else {
      return nil
    }
    return laidOut.characterByteOffset(at: localPoint, defaultLineHeight: defaultLineHeight)
  }
  /// Returns the committed text string retained for `nodeID`, or `nil` when `nodeID` is not a
  /// committed text node.
  public func committedText(for nodeID: NodeID) -> String? {
    retainedTextSpec(for: nodeID)?.text
  }

  internal func retainedTextSpec(for nodeID: NodeID) -> CachedTextSpec? {
    guard let layoutID = layoutIDByNodeID[nodeID] else { return nil }
    return textByLayoutID[layoutID]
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
    let isRTL = style.layoutDirection.isRTL
    let insetX =
      isRTL
      ? (Self.finiteNonNegative(style.padding.trailing)
        + Self.finiteNonNegative(style.border.trailing))
      : (Self.finiteNonNegative(style.padding.leading)
        + Self.finiteNonNegative(style.border.leading))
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
    guard let spec = retainedTextSpec(for: nodeID) else {
      return nil
    }
    return TextLayout.wordRange(atByteOffset: byteOffset, in: spec.text)
  }

  private func resolvedTextLayout(
    for nodeID: NodeID
  ) -> (spec: CachedTextSpec, layout: TextLayout, defaultLineHeight: Float)? {
    guard let spec = retainedTextSpec(for: nodeID) else {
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
