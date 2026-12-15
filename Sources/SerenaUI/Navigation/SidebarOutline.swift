private import SerenaA11y
private import SerenaCore
private import SerenaHostSPI
private import SerenaMotion
private import SerenaRuntime

/// A keyboard-navigable outline for a sidebar. A folded branch retains one visible
/// stand-in for its selected descendant. Activating that row reveals its entire path.
/// Use unique IDs across the tree so the active row retains its identity as it moves.
public struct SidebarOutline<
  Data: RandomAccessCollection, ID: Hashable & Sendable, Label: View
>: View, DirectStateBindable {
  private let roots: Data
  private let id: KeyPath<Data.Element, ID>
  private let children: KeyPath<Data.Element, Data?>
  private let selection: Binding<ID?>
  private let expanded: Binding<Set<ID>>?
  private let label: @AppActor (Data.Element) -> Label
  @State private var localExpansion: Set<ID> = []
  @FocusState private var focus: ID?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.layoutDirection) private var direction

  public init(
    _ data: Data, children: KeyPath<Data.Element, Data?>,
    selection: Binding<ID?>, expanded: Binding<Set<ID>>? = nil,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Label
  ) where Data.Element: Identifiable, ID == Data.Element.ID {
    self.init(
      data, id: \.id, children: children, selection: selection, expanded: expanded, content: content
    )
  }

  public init(
    _ data: Data, id: KeyPath<Data.Element, ID>, children: KeyPath<Data.Element, Data?>,
    selection: Binding<ID?>, expanded: Binding<Set<ID>>? = nil,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> Label
  ) {
    self.roots = data
    self.id = id
    self.children = children
    self.selection = selection
    self.expanded = expanded
    self.label = content
  }

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_localExpansion)
    binder.bind(_focus)
  }

  @AppActor
  public var body: some View {
    let selectionID = selection.wrappedValue
    let expansion = expanded ?? $localExpansion
    let rows = visibleRows(selected: selectionID, expanded: expansion.wrappedValue)
    VStack(alignment: .leading, spacing: 2) {
      ForEach(rows, id: \.id) { row in
        rowView(row, rows: rows, selected: selectionID == row.id, expansion: expansion)
      }
    }
    .fillCrossAxis()
    .accessibilityRole(.list)
    .accessibilityLabel("Sidebar")
  }

  private struct Row {
    let element: Data.Element
    let id: ID
    let index: Int
    let depth: Int
    let parent: Int?
    let branch: Bool
    let open: Bool
    let reveal: [ID]

    var pinned: Bool { !reveal.isEmpty }
    var status: String {
      if pinned { return "Pinned selection" }
      return branch ? (open ? "Expanded" : "Collapsed") : ""
    }
  }

  /// Walk iteratively and stop visiting folded subtrees once the selected ID is found.
  /// A repeated ID (including a cycle) contributes at most one visible row.
  private func visibleRows(selected: ID?, expanded: Set<ID>) -> [Row] {
    typealias Visit = (element: Data.Element, parent: Int?, fold: Int?)
    var stack: [Visit] = roots.reversed().map { ($0, nil, nil) }
    // Share ancestor chains across siblings. Only the pinned row needs a materialized path.
    var folds: [(id: ID, ancestor: Int?)] = []
    var seen = Set<ID>()
    var rows: [Row] = []
    var seeking = selected != nil
    while let visit = stack.popLast() {
      let hidden = visit.fold != nil
      if hidden && !seeking { continue }
      let key = visit.element[keyPath: id]
      guard seen.insert(key).inserted else { continue }
      let descendants = visit.element[keyPath: children]
      let branch = descendants?.isEmpty == false
      let open = branch && expanded.contains(key)
      var parent = visit.parent
      var fold = visit.fold
      if !hidden || selected == key {
        var reveal: [ID] = []
        var ancestor = fold
        while let index = ancestor {
          reveal.append(folds[index].id)
          ancestor = folds[index].ancestor
        }
        let depth = parent.map { rows[$0].depth + 1 } ?? 0
        let index = rows.count
        rows.append(
          Row(
            element: visit.element, id: key, index: index, depth: depth, parent: parent,
            branch: branch, open: open, reveal: reveal
          )
        )
        parent = index
        if selected == key { seeking = false }
      }
      guard let descendants, branch else { continue }
      if !open || hidden {
        guard seeking else { continue }
        if !open {
          folds.append((key, fold))
          fold = folds.count - 1
        }
      }
      for child in descendants.reversed() { stack.append((child, parent, fold)) }
    }
    return rows
  }

  @AppActor
  private func rowView(
    _ row: Row, rows: [Row], selected: Bool, expansion: Binding<Set<ID>>
  ) -> some View {
    let content = label(row.element)
    let title = (content as? Text)?.content ?? String(describing: row.id)
    let right = direction.isRTL ? "chevron-left" : "chevron-right"
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      if row.pinned || row.branch {
        Image(systemName: row.pinned ? "pin" : (row.open ? "chevron-down" : right), size: 12)
          .foregroundStyle(theme.palette.foregroundMuted)
          .frame(width: 14, height: 14)
      } else {
        Box().frame(width: 14, height: 14)
      }
      content
      Spacer()
    }
    .padding(top: 4, leading: 4 + Float(row.depth) * 16, bottom: 4, trailing: 6)
    .fillCrossAxis()
    .background(selected ? theme.palette.accentSubtle : .clear)
    .cornerRadius(theme.radii.sm)
    .optionSemantics(
      role: .listItem, label: title, selected: selected, disabled: !isEnabled,
      index: row.index, count: rows.count,
      onPress: {
        focus = row.id
        if row.pinned {
          expansion.wrappedValue.formUnion(row.reveal)
        } else if row.branch {
          expansion.wrappedValue.formSymmetricDifference([row.id])
        } else {
          selection.wrappedValue = row.id
        }
      },
      onKeyDown: { key in
        handle(key, row: row, rows: rows, expansion: expansion)
      }
    )
    .accessibilityValue(row.status)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .focused($focus, equals: row.id)
    .id("sidebar.row.\(row.id)")
    .motion(.spring(.snappy))
    .transition(AnyTransition.scale(x: 1, y: 0.01, anchor: .top).combined(with: .opacity))
  }

  @AppActor
  private func handle(
    _ event: KeyEvent, row: Row, rows: [Row], expansion: Binding<Set<ID>>
  ) -> Bool {
    guard isEnabled, event.isDown, event.modifiers.isEmpty else { return false }
    func move(to index: Int) {
      guard rows.indices.contains(index) else { return }
      let next = rows[index]
      focus = next.id
      if !next.branch { selection.wrappedValue = next.id }
    }
    switch event.code {
    case .arrowUp: move(to: row.index - 1)
    case .arrowDown: move(to: row.index + 1)
    case .home: move(to: 0)
    case .end: move(to: rows.count - 1)
    case .arrowLeft, .arrowRight:
      let forward = (event.code == .arrowRight) != direction.isRTL
      if forward {
        if row.pinned {
          expansion.wrappedValue.formUnion(row.reveal)
        } else if row.open {
          if row.index + 1 < rows.count, rows[row.index + 1].parent == row.index {
            move(to: row.index + 1)
          }
        } else if row.branch {
          expansion.wrappedValue.insert(row.id)
        }
      } else if row.open && !row.pinned {
        expansion.wrappedValue.remove(row.id)
      } else if let parent = row.parent {
        move(to: parent)
      }
    default: return false
    }
    return true
  }
}
