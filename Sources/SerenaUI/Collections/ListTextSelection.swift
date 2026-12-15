internal import SerenaCore
internal import SerenaRuntime

/// The selection owns its pins. A controller can outlive a window without keeping stale rows.
@AppActor
internal final class ListSelectionPins {
  weak var controller: ListController?
  var keys: Set<AnyHashable> = []

  init(_ controller: ListController) { self.controller = controller }
}

extension ListController {
  internal func pinnedTextRows(outside range: Range<Int>) -> [Int] {
    guard let keys = selectionPins?.keys else { return [] }
    return keys.compactMap(rowIndex(for:)).filter { !range.contains($0) }.sorted()
  }

  internal func bindSelectionPins(_ pins: ListSelectionPins?) {
    guard selectionPins?.keys != pins?.keys else {
      selectionPins = pins
      return
    }
    let old = pinnedTextRows(outside: mounted)
    selectionPins = pins
    if old != pinnedTextRows(outside: mounted) {
      withMutation(keyPath: \.materializedRange) {}
    }
  }
}

/// One viewport's text nodes. Resolve keys through the current data source after a splice.
@AppActor
internal final class ListSelectionRows {
  let controller: ListController
  let data: ListRowSource?
  let copy: (@AppActor (Int) -> String?)?
  private(set) var index: [NodeID: Int] = [:]

  init?(
    nodes: [LoweredNode], data: ListRowSource?, controller: ListController,
    copy: (@AppActor (Int) -> String?)?, session: LoweringSession
  ) {
    self.controller = controller
    self.data = data
    self.copy = copy
    for row in nodes {
      guard let position = row.semantic.setIndex else { continue }
      record(row, position: position, cache: session.cache)
    }
    if index.isEmpty { return nil }
  }

  private func record(_ node: LoweredNode, position: Int, cache: SubtreeCacheStore) {
    if node.subtreeCacheID != 0, let tables = cache.tablesByToken[node.subtreeCacheID] {
      for id in tables.selectableTextNodeIDs { index[id] = position }
      return
    }
    if node.action?.isTextSelectable == true { index[node.descriptor.id] = position }
    guard !node.descriptor.scrollEnabled else { return }
    for child in node.children { record(child, position: position, cache: cache) }
  }
}

extension TextSelectionCoordinator {
  internal func syncSelectionPins() {
    var next: [ListSelectionPins] = []
    if let scrollHost, let selection = readOnlySelection,
      selection.isDragging || selection.anchor != selection.focus
    {
      for list in scrollHost.textSelectionLists.values {
        let pins = ListSelectionPins(list.controller)
        for id in [selection.anchor.nodeID, selection.focus.nodeID] {
          guard let row = list.index[id] else { continue }
          pins.keys.insert(list.data?.key(row) ?? AnyHashable(row))
        }
        if !pins.keys.isEmpty {
          list.controller.bindSelectionPins(pins)
          next.append(pins)
        }
      }
    }
    for pins in selectionPins where pins.controller?.selectionPins === pins {
      pins.controller?.bindSelectionPins(nil)
    }
    selectionPins = next
  }

  internal func selectedReadOnlyText(
    orderedSelectableNodeIDs: [NodeID],
    session: AppSession
  ) -> String? {
    guard let state = readOnlySelection,
      let anchor = orderedSelectableNodeIDs.firstIndex(of: state.anchor.nodeID),
      let focus = orderedSelectableNodeIDs.firstIndex(of: state.focus.nodeID)
    else { return nil }
    let ranges = resolvedReadOnlySelectionRanges(
      orderedSelectableNodeIDs: orderedSelectableNodeIDs, session: session
    )
    var text = ""
    var remaining = ranges[...]
    var last: NodeID?
    // Include empty endpoints in the walk. A drag from the end of one row to the start
    // of another can consist entirely of text supplied by the intervening virtual rows.
    for id in orderedSelectableNodeIDs[min(anchor, focus)...max(anchor, focus)] {
      if let last { appendUncommittedRows(from: last, to: id, into: &text) }
      var line = ""
      while let entry = remaining.first, entry.nodeID == id {
        if let slice = session.readOnlyTextSlice(for: id, range: entry.range) { line += slice }
        remaining = remaining.dropFirst()
      }
      if !line.isEmpty {
        if !text.isEmpty { text += "\n" }
        text += line
      }
      last = id
    }
    return text.isEmpty ? nil : text
  }

  private func appendUncommittedRows(from previous: NodeID, to id: NodeID, into text: inout String)
  {
    guard let lists = scrollHost?.textSelectionLists else { return }
    for list in lists.values {
      guard let copy = list.copy, let lo = list.index[previous], let hi = list.index[id],
        hi > lo + 1
      else { continue }
      let mounted = list.controller.mounted
      for row in (lo + 1)..<hi where !mounted.contains(row) {
        if let source = copy(row) {
          if !text.isEmpty { text += "\n" }
          text += source
        }
      }
      return
    }
  }
}
