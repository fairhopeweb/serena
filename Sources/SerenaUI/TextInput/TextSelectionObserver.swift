internal import SerenaCore
public import SerenaLayout
internal import SerenaRuntime

internal typealias TextSelectionObserver = @AppActor (String, LayoutRect) -> Void

internal struct ReportedTextSelection: Equatable {
  let id: NodeID
  let text: String
  let bounds: LayoutRect
}

extension View {
  /// Reports the read-only selection and the visible part of its bounds in window points.
  /// Clearing the selection sends an empty string and a zero rectangle.
  public func onTextSelectionChange(
    _ action: @escaping @AppActor (String, LayoutRect) -> Void
  ) -> some View {
    LifecycleModifierView(kind: .selectionChanged(action)) { self }
  }
}

extension SerenaAppHost {
  internal func reportTextSelection() async {
    lifecycle.selectionCommit = session.commitCount
    guard !lifecycle.selectionObservers.isEmpty else {
      lifecycle.lastSelection = nil
      return
    }
    let selection = textSelection.readOnlySelection
    guard let selection,
      let owner = firstAncestor(
        from: selection.anchor.nodeID,
        matching: { id in
          lifecycle.selectionObservers[id] != nil ? id : nil
        }),
      let text = selectedReadOnlyText
    else {
      publishSelection(nil)
      return
    }
    let entries = await session.pipeline.hitEntries
    guard selection == textSelection.readOnlySelection else { return }
    var presented: [NodeID: HitEntry] = [:]
    for entry in entries { presented[entry.nodeID] = entry }
    let ranges = textSelection.resolvedReadOnlySelectionRanges(
      orderedSelectableNodeIDs: tables.orderedSelectableTextNodeIDs, session: session
    )
    var bounds: LayoutRect?
    for entry in ranges {
      guard let hit = presented[entry.nodeID],
        let origin = session.textContentOrigin(for: entry.nodeID),
        let base = session.lastLayoutRect(for: entry.nodeID)
      else { continue }
      let offset = origin + hit.rect.origin - base.origin
      for rect in session.textSelectionRects(nodeID: entry.nodeID, range: entry.range) {
        if let visible = Self.visibleSelection(rect, offset: offset, in: hit) {
          bounds = Self.unionSelection(bounds, visible)
        }
      }
    }
    publishSelection(.init(id: owner, text: text, bounds: bounds ?? .zero))
  }

  private func publishSelection(_ selection: ReportedTextSelection?) {
    let old = lifecycle.lastSelection
    guard old != selection else { return }
    lifecycle.lastSelection = selection
    if let old, old.id != selection?.id {
      lifecycle.selectionObservers[old.id]?("", .zero)
    }
    if let selection {
      lifecycle.selectionObservers[selection.id]?(selection.text, selection.bounds)
    }
  }

  private static func visibleSelection(
    _ rect: LayoutRect, offset: SIMD2<Float>, in hit: HitEntry
  ) -> LayoutRect? {
    let point = rect.origin + offset
    let clip = hit.clipRect
    let x = max(point.x, clip.x)
    let y = max(point.y, clip.y)
    let w = min(point.x + rect.width, clip.x + clip.width) - x
    let h = min(point.y + rect.height, clip.y + clip.height) - y
    guard w > 0 && h > 0 else { return nil }
    let t = hit.transform
    let center = t.apply(to: SIMD2(x + w * 0.5, y + h * 0.5))
    let width = abs(t.a) * w + abs(t.c) * h
    let height = abs(t.b) * w + abs(t.d) * h
    return LayoutRect(
      x: center.x - width * 0.5, y: center.y - height * 0.5, width: width, height: height
    )
  }

  private static func unionSelection(_ previous: LayoutRect?, _ rect: LayoutRect) -> LayoutRect {
    guard let old = previous else { return rect }
    let x = min(old.x, rect.x)
    let y = min(old.y, rect.y)
    return LayoutRect(
      x: x, y: y, width: max(old.x + old.width, rect.x + rect.width) - x,
      height: max(old.y + old.height, rect.y + rect.height) - y
    )
  }
}
