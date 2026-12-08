private import SerenaA11y
public import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Hierarchical data node rendered by `TreeView`.
public struct TreeNode: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let label: String
  public let badge: String?
  public let children: [TreeNode]
  public let isExpanded: Bool

  public init(
    id: String,
    label: String,
    badge: String? = nil,
    children: [TreeNode] = [],
    isExpanded: Bool = false
  ) {
    self.id = id
    self.label = label
    self.badge = badge
    self.children = children
    self.isExpanded = isExpanded
  }
}

/// Flattened visible row produced deterministically by `TreeView.flatten(...)`.
public struct FlattenedTreeRow: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let node: TreeNode
  public let depth: Int
  public let hasChildren: Bool
  public let isExpanded: Bool
  public let rowIndex: Int

  public init(
    id: String,
    node: TreeNode,
    depth: Int,
    hasChildren: Bool,
    isExpanded: Bool,
    rowIndex: Int
  ) {
    self.id = id
    self.node = node
    self.depth = depth
    self.hasChildren = hasChildren
    self.isExpanded = isExpanded
    self.rowIndex = rowIndex
  }
}

/// Hierarchical tree view with deterministic cycle/depth-capped flattening, indent guides, and
/// toggle/select callbacks.
public struct TreeView: View {
  public let roots: [TreeNode]
  public let expandedIDs: Set<String>?
  public let selectedID: String?
  public let maxDepth: Int
  public let indentWidth: Float
  public let rowHeight: Float
  public let viewportHeight: Float?
  public let scrollOffset: Double
  public let keyPrefix: String?
  public let onToggle: (@AppActor (String) -> Void)?
  public let onSelect: (@AppActor (String) -> Void)?
  public let onScroll: (@AppActor (Float) -> Void)?
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    roots: [TreeNode],
    expandedIDs: Set<String>? = nil,
    selectedID: String? = nil,
    maxDepth: Int = 32,
    indentWidth: Float = 16,
    rowHeight: Float = 28,
    viewportHeight: Float? = nil,
    scrollOffset: Double = 0,
    keyPrefix: String? = nil,
    onToggle: (@AppActor (String) -> Void)? = nil,
    onSelect: (@AppActor (String) -> Void)? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.roots = roots
    self.expandedIDs = expandedIDs
    self.selectedID = selectedID
    self.maxDepth = max(maxDepth, 1)
    self.indentWidth = indentWidth.isFinite ? max(indentWidth, 8) : 16
    self.rowHeight = (rowHeight.isFinite && rowHeight > 0) ? rowHeight : 28
    self.viewportHeight = viewportHeight
    self.scrollOffset = scrollOffset.isFinite ? max(scrollOffset, 0.0) : 0.0
    self.keyPrefix = keyPrefix
    self.onToggle = onToggle
    self.onSelect = onSelect
    self.onScroll = onScroll
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Iteratively flattens visible nodes with cycle protection and a hard `maxDepth` / `maxNodes`
  /// cap.
  public static func flatten(
    _ roots: [TreeNode],
    expandedIDs: Set<String>? = nil,
    maxDepth: Int = 32,
    maxNodes: Int = 100_000
  ) -> [FlattenedTreeRow] {
    let safeMaxDepth = max(maxDepth, 1)
    let safeMaxNodes = max(maxNodes, 0)
    guard !roots.isEmpty && safeMaxNodes > 0 else { return [] }

    var rows: [FlattenedTreeRow] = []
    var visited: Set<String> = []
    var stack: [(node: TreeNode, depth: Int)] = []
    stack.reserveCapacity(roots.count)
    for root in roots.reversed() {
      stack.append((root, 0))
    }

    while let entry = stack.popLast(), rows.count < safeMaxNodes {
      guard entry.depth < safeMaxDepth else { continue }
      guard visited.insert(entry.node.id).inserted else { continue }
      let hasChildren = !entry.node.children.isEmpty
      let expanded =
        if let expandedIDs {
          hasChildren && expandedIDs.contains(entry.node.id)
        } else {
          hasChildren && entry.node.isExpanded
        }
      rows.append(
        FlattenedTreeRow(
          id: entry.node.id,
          node: entry.node,
          depth: entry.depth,
          hasChildren: hasChildren,
          isExpanded: expanded,
          rowIndex: rows.count
        )
      )
      if expanded && entry.depth + 1 < safeMaxDepth {
        for child in entry.node.children.reversed() where !visited.contains(child.id) {
          stack.append((child, entry.depth + 1))
        }
      }
    }
    return rows
  }

  public var body: some View {
    let prefix = keyPrefix ?? "tree"
    let rows = Self.flatten(roots, expandedIDs: expandedIDs, maxDepth: maxDepth)

    if let viewportHeight {
      List(
        count: rows.count,
        estimatedRowHeight: Double(rowHeight),
        overscan: 3,
        scrollOffset: scrollOffset,
        onScroll: onScroll
      ) { index in
        treeRowView(row: rows[index], theme: theme, prefix: prefix)
      }
      .frame(width: .percent(1.0), height: .points(viewportHeight))
      .background(theme.palette.surface)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .role(.list)
      .accessibilityLabel("Tree")
    } else {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(rows) { row in
          treeRowView(row: row, theme: theme, prefix: prefix)
            .alignSelf(.stretch)
        }
      }
      .padding(theme.spacing.xs)
      .background(theme.palette.surface)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.md)
      .role(.list)
      .accessibilityLabel("Tree")
    }
  }

  @AppActor
  private func treeRowView(
    row: FlattenedTreeRow,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    let isSelected = selectedID == row.id
    let rowFill: Color = isSelected ? theme.palette.selection : .clear
    let selectAction = onSelect
    let rowID = row.id

    let content = HStack(alignment: .center, spacing: theme.spacing.xs) {
      if row.depth > 0 {
        HStack(alignment: .center, spacing: 0) {
          ForEach(0..<row.depth, id: \.self) { _ in
            HStack(alignment: .center, spacing: 0) {
              Box()
                .frame(width: 1, height: max(rowHeight - 6, 12))
                .background(theme.palette.border)
              Spacer()
            }
            .frame(width: indentWidth)
          }
        }
      }
      disclosureControl(row: row, theme: theme, prefix: prefix)
      Text(row.node.label)
        .font(theme.typography.callout)
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      if let badge = row.node.badge, !badge.isEmpty {
        Badge(badge, variant: isSelected ? .accent : .neutral)
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: 4)
    .frame(minHeight: rowHeight)
    .background(rowFill)
    .cornerRadius(theme.radii.sm)
    .role(.listItem)
    .accessibilityLabel(row.node.label)
    .checked(isSelected)
    .id("\(prefix).row.\(row.id)")

    guard let selectAction else {
      return content
    }
    return
      content
      .focusable(true)
      .onPress {
        selectAction(rowID)
      }
  }

  @AppActor
  private func disclosureControl(
    row: FlattenedTreeRow,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    guard row.hasChildren else {
      return Box().frame(width: 18, height: 18)
    }
    let glyph = row.isExpanded ? "v" : ">"
    let base = HStack(alignment: .center, spacing: 0, justify: .center) {
      Text(glyph)
        .font(theme.typography.mono)
        .fontSize(11)
        .fontWeight(.bold)
        .foregroundStyle(theme.palette.foregroundMuted)
    }
    .frame(width: 18, height: 18)
    .cornerRadius(theme.radii.xs)
    .role(.button)
    .accessibilityLabel(row.isExpanded ? "Collapse \(row.node.label)" : "Expand \(row.node.label)")
    .checked(row.isExpanded)
    .id("\(prefix).toggle.\(row.id)")

    guard let onToggle else {
      return base
    }
    let nodeID = row.id
    return
      base
      .focusable(true)
      .onPress {
        onToggle(nodeID)
      }
  }
}
