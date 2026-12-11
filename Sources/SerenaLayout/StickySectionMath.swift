/// Vertical span of a scrollable section with a sticky header in virtual content coordinates.
@frozen
package struct StickySectionSpan: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var sectionIndex: Int
  package var headerHeight: Double
  package var sectionStart: Double
  package var sectionEnd: Double

  @inlinable
  package init(
    sectionIndex: Int,
    headerHeight: Double,
    sectionStart: Double,
    sectionEnd: Double
  ) {
    self.sectionIndex = sectionIndex
    self.headerHeight = headerHeight
    self.sectionStart = sectionStart
    self.sectionEnd = sectionEnd
  }
}

/// Resolved sticky header placement and push-out transition progress for a section.
@frozen
package struct ResolvedStickyHeader: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var sectionIndex: Int
  package var pinnedOffset: Double
  package var isPinned: Bool
  package var pushProgress: Double

  @inlinable
  package init(
    sectionIndex: Int,
    pinnedOffset: Double,
    isPinned: Bool,
    pushProgress: Double
  ) {
    self.sectionIndex = sectionIndex
    self.pinnedOffset = pinnedOffset
    self.isPinned = isPinned
    self.pushProgress = pushProgress
  }
}

/// Pure-math sticky section header resolution in `Double`-precision virtual scroll coordinates.
package enum StickySectionMath {
  /// Resolves the pinned coordinate, active pinning flag, and push-out progress (`0...1`) for a
  /// single `StickySectionSpan` at `scrollOffset + pinInset`.
  package static func resolvePinnedOffset(
    span: StickySectionSpan,
    scrollOffset: Double,
    pinInset: Double = 0.0
  ) -> ResolvedStickyHeader {
    let start = span.sectionStart.isFinite ? span.sectionStart : 0.0
    let rawEnd = span.sectionEnd.isFinite ? span.sectionEnd : start
    let end = max(start, rawEnd)
    let headerHeight = span.headerHeight.isFinite ? max(0.0, span.headerHeight) : 0.0

    let safeScroll = scrollOffset.isFinite ? scrollOffset : 0.0
    let safeInset = pinInset.isFinite ? pinInset : 0.0
    let rawAnchor = safeScroll + safeInset
    let anchor = rawAnchor.isFinite ? rawAnchor : safeScroll

    let hasPinSurface = end > start && headerHeight > 0.0
    guard hasPinSurface else {
      return ResolvedStickyHeader(
        sectionIndex: span.sectionIndex,
        pinnedOffset: start,
        isPinned: false,
        pushProgress: anchor >= end ? 1.0 : 0.0
      )
    }

    let minPinned = start
    let maxPinned = max(start, end - headerHeight)
    let pinnedOffset = min(max(anchor, minPinned), maxPinned)
    let isPinned = anchor >= start && anchor < end

    let pushSpan = end - maxPinned
    let pushProgress: Double
    if anchor <= maxPinned {
      pushProgress = 0.0
    } else if anchor >= end {
      pushProgress = 1.0
    } else if pushSpan > 0.0 {
      pushProgress = min(max((anchor - maxPinned) / pushSpan, 0.0), 1.0)
    } else {
      pushProgress = 1.0
    }

    return ResolvedStickyHeader(
      sectionIndex: span.sectionIndex,
      pinnedOffset: pinnedOffset,
      isPinned: isPinned,
      pushProgress: pushProgress
    )
  }

  /// Finds and resolves the active sticky section header covering `scrollOffset + pinInset` in
  /// `O(log S)` via binary search over sorted, non-overlapping `spans`.
  package static func activePinnedHeader(
    in spans: [StickySectionSpan],
    scrollOffset: Double,
    pinInset: Double = 0.0
  ) -> ResolvedStickyHeader? {
    Self.activePinnedHeader(
      in: spans.span,
      scrollOffset: scrollOffset,
      pinInset: pinInset
    )
  }

  /// Zero-allocation overload searching a contiguous `Span<StickySectionSpan>` in `O(log S)`.
  package static func activePinnedHeader(
    in spans: Span<StickySectionSpan>,
    scrollOffset: Double,
    pinInset: Double = 0.0
  ) -> ResolvedStickyHeader? {
    guard !spans.isEmpty && scrollOffset.isFinite && pinInset.isFinite else {
      return nil
    }
    let anchor = scrollOffset + pinInset
    guard anchor.isFinite else {
      return nil
    }

    var low = 0
    var high = spans.count
    while low < high {
      let mid = low + ((high - low) >> 1)
      let start = spans[mid].sectionStart
      guard start.isFinite else {
        return Self.linearActivePinnedHeader(
          in: spans,
          range: max(0, low - 1)..<high,
          anchor: anchor,
          scrollOffset: scrollOffset,
          pinInset: pinInset
        )
      }
      if start <= anchor {
        low = mid + 1
      } else {
        high = mid
      }
    }

    let candidateIndex = low - 1
    guard candidateIndex >= 0 else {
      return nil
    }
    return Self.resolveIfActive(
      span: spans[candidateIndex],
      anchor: anchor,
      scrollOffset: scrollOffset,
      pinInset: pinInset
    )
  }

  private static func linearActivePinnedHeader(
    in spans: Span<StickySectionSpan>,
    range: Range<Int>,
    anchor: Double,
    scrollOffset: Double,
    pinInset: Double
  ) -> ResolvedStickyHeader? {
    var matched: StickySectionSpan?
    for idx in range {
      let span = spans[idx]
      if Self.isActive(span: span, anchor: anchor) {
        matched = span
      }
    }
    guard let span = matched else {
      return nil
    }
    return Self.resolvePinnedOffset(
      span: span,
      scrollOffset: scrollOffset,
      pinInset: pinInset
    )
  }

  private static func resolveIfActive(
    span: StickySectionSpan,
    anchor: Double,
    scrollOffset: Double,
    pinInset: Double
  ) -> ResolvedStickyHeader? {
    guard Self.isActive(span: span, anchor: anchor) else {
      return nil
    }
    return Self.resolvePinnedOffset(
      span: span,
      scrollOffset: scrollOffset,
      pinInset: pinInset
    )
  }

  private static func isActive(span: StickySectionSpan, anchor: Double) -> Bool {
    span.sectionStart.isFinite
      && span.sectionEnd.isFinite
      && span.headerHeight.isFinite
      && span.headerHeight > 0.0
      && span.sectionEnd > span.sectionStart
      && anchor >= span.sectionStart
      && anchor < span.sectionEnd
  }
}
