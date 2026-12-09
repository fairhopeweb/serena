private import SerenaA11y
public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Column specification for `VirtualizedTable`.
public struct VirtualizedTableColumn: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let title: String
  public let width: Dimension
  public let alignment: AlignItems
  public let isSortable: Bool

  public init(
    id: String,
    title: String,
    width: Dimension = .auto,
    alignment: AlignItems = .start,
    isSortable: Bool = false
  ) {
    self.id = id
    self.title = title
    self.width = width
    self.alignment = alignment
    self.isSortable = isSortable
  }

  public init(
    id: String,
    title: String,
    width: Float,
    alignment: AlignItems = .start,
    isSortable: Bool = false
  ) {
    self.init(
      id: id,
      title: title,
      width: width.isFinite ? .points(max(width, 24)) : .auto,
      alignment: alignment,
      isSortable: isSortable
    )
  }
}

/// Sort direction indicator rendered in a `VirtualizedTable` column header.
@frozen
public enum SortDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case ascending = 0
  case descending = 1

  /// Returns the opposite sort direction.
  @inlinable
  public var toggled: Self {
    self == .ascending ? .descending : .ascending
  }
}

/// Active sort column and direction for `VirtualizedTable`.
public struct TableSort: Sendable, Equatable, Hashable {
  public let columnID: String
  public let direction: SortDirection

  public init(columnID: String, direction: SortDirection = .ascending) {
    self.columnID = columnID
    self.direction = direction
  }
}

/// Sticky-header O(1) virtualized data table scaling smoothly to 1,000,000+ rows.
public struct VirtualizedTable<Cell: View>: View {
  public let columns: [VirtualizedTableColumn]
  public let rowCount: Int
  public let rowHeight: Float
  public let headerHeight: Float
  public let viewportHeight: Float
  public let scrollOffset: Double
  public let overscan: Int
  public let sort: TableSort?
  public let selectedRowIndex: Int?
  public let keyPrefix: String?
  public let onSort: (@AppActor (String) -> Void)?
  public let onSelectRow: (@AppActor (Int) -> Void)?
  public let onScroll: (@AppActor (Float) -> Void)?
  public let provenance: SourceProvenance
  internal let cellBuilder: @AppActor (Int, VirtualizedTableColumn) -> Cell
  @Environment(\.theme) private var theme

  public init(
    columns: [VirtualizedTableColumn],
    rowCount: Int,
    rowHeight: Float = 32,
    headerHeight: Float = 36,
    viewportHeight: Float = 400,
    scrollOffset: Double = 0,
    overscan: Int = 3,
    sort: TableSort? = nil,
    selectedRowIndex: Int? = nil,
    keyPrefix: String? = nil,
    onSort: (@AppActor (String) -> Void)? = nil,
    onSelectRow: (@AppActor (Int) -> Void)? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder cellBuilder: @escaping @AppActor (Int, VirtualizedTableColumn) -> Cell
  ) {
    self.columns = columns
    self.rowCount = max(rowCount, 0)
    self.rowHeight = (rowHeight.isFinite && rowHeight > 0) ? rowHeight : 32
    self.headerHeight = (headerHeight.isFinite && headerHeight > 0) ? headerHeight : 36
    self.viewportHeight = viewportHeight.isFinite ? max(viewportHeight, 0) : 400
    self.scrollOffset = scrollOffset.isFinite ? max(scrollOffset, 0.0) : 0.0
    self.overscan = max(overscan, 0)
    self.sort = sort
    self.selectedRowIndex = selectedRowIndex
    self.keyPrefix = keyPrefix
    self.onSort = onSort
    self.onSelectRow = onSelectRow
    self.onScroll = onScroll
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.cellBuilder = cellBuilder
  }

  /// Creates a virtualized table whose cells display themed plain text.
  public static func textTable(
    columns: [VirtualizedTableColumn],
    rowCount: Int,
    rowHeight: Float = 32,
    headerHeight: Float = 36,
    viewportHeight: Float = 400,
    scrollOffset: Double = 0,
    overscan: Int = 3,
    sort: TableSort? = nil,
    selectedRowIndex: Int? = nil,
    keyPrefix: String? = nil,
    onSort: (@AppActor (String) -> Void)? = nil,
    onSelectRow: (@AppActor (Int) -> Void)? = nil,
    onScroll: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    cellText: @escaping @AppActor (Int, VirtualizedTableColumn) -> String
  ) -> VirtualizedTable<StyledView> where Cell == StyledView {
    VirtualizedTable<StyledView>(
      columns: columns,
      rowCount: rowCount,
      rowHeight: rowHeight,
      headerHeight: headerHeight,
      viewportHeight: viewportHeight,
      scrollOffset: scrollOffset,
      overscan: overscan,
      sort: sort,
      selectedRowIndex: selectedRowIndex,
      keyPrefix: keyPrefix,
      onSort: onSort,
      onSelectRow: onSelectRow,
      onScroll: onScroll,
      fileID: fileID,
      line: line,
      column: column
    ) { row, col in
      let theme = EnvironmentValues.current.theme
      Text(cellText(row, col))
        .font(theme.typography.callout)
        .foregroundStyle(theme.palette.foreground)
        .updatingStyle { _ in }
    }
  }

  /// Height allocated to the virtualized body below the sticky header.
  public var bodyViewportHeight: Float {
    max(viewportHeight - headerHeight - 1, 0)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "table"
    let cols = columns
    let builder = cellBuilder
    let selected = selectedRowIndex
    let selectAction = onSelectRow

    VStack(alignment: .leading, spacing: 0) {
      headerRow(theme: theme, prefix: prefix)
      Divider()
      List(
        count: rowCount,
        estimatedRowHeight: Double(rowHeight),
        overscan: overscan,
        scrollOffset: scrollOffset,
        onScroll: onScroll
      ) { rowIndex in
        Self.dataRow(
          rowIndex: rowIndex,
          columns: cols,
          isSelected: selected == rowIndex,
          theme: theme,
          prefix: prefix,
          onSelect: selectAction,
          cellBuilder: builder
        )
      }
      .frame(width: .percent(1.0), height: .points(bodyViewportHeight))
      .alignSelf(.stretch)
      .id("\(prefix).list")
    }
    .frame(width: .percent(1.0), height: .points(viewportHeight))
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .role(.table)
    .accessibilityLabel("Table")
  }

  @AppActor
  private func headerRow(theme: Theme, prefix: String) -> some View {
    HStack(alignment: .center, spacing: 0) {
      ForEach(columns) { col in
        headerCell(column: col, theme: theme, prefix: prefix)
      }
    }
    .frame(width: .percent(1.0), height: .points(headerHeight))
    .background(theme.palette.surfaceSubtle)
    .role(.row)
    .id("\(prefix).header")
  }

  @AppActor
  private func headerCell(
    column: VirtualizedTableColumn,
    theme: Theme,
    prefix: String
  ) -> StyledView {
    let isSorted = sort?.columnID == column.id
    let indicator =
      if let sort, isSorted {
        sort.direction == .ascending ? " ^" : " v"
      } else {
        ""
      }
    let justify = Self.justify(for: column.alignment)
    let title = "\(column.title)\(indicator)"

    var cell = HStack(alignment: .center, spacing: theme.spacing.xs, justify: justify) {
      Text(title)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(isSorted ? theme.palette.accent : theme.palette.foregroundMuted)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .role(column.isSortable ? .button : .cell)
    .accessibilityLabel(column.title)
    .id("\(prefix).col.\(column.id)")

    cell = Self.applyColumnWidth(column.width, to: cell)

    if column.isSortable, let onSort {
      let colID = column.id
      cell = cell.focusable(true).onPress {
        onSort(colID)
      }
    }
    return cell
  }

  @AppActor
  private static func dataRow(
    rowIndex: Int,
    columns: [VirtualizedTableColumn],
    isSelected: Bool,
    theme: Theme,
    prefix: String,
    onSelect: (@AppActor (Int) -> Void)?,
    cellBuilder: @escaping @AppActor (Int, VirtualizedTableColumn) -> Cell
  ) -> StyledView {
    let rowFill: Color =
      if isSelected {
        theme.palette.selection
      } else if rowIndex % 2 == 1 {
        theme.palette.surfaceSubtle
      } else {
        theme.palette.surface
      }

    let base = HStack(alignment: .center, spacing: 0) {
      ForEach(columns) { col in
        let justify = Self.justify(for: col.alignment)
        let cell = HStack(alignment: .center, spacing: 0, justify: justify) {
          cellBuilder(rowIndex, col)
        }
        .padding(horizontal: theme.spacing.sm, vertical: 2)
        .role(.cell)
        Self.applyColumnWidth(col.width, to: cell)
          .clipToBounds(true)
      }
    }
    .frame(width: .percent(1.0))
    .background(rowFill)
    .role(.row)
    .checked(isSelected)
    .id("\(prefix).row.\(rowIndex)")

    guard let onSelect else {
      return base
    }
    return
      base
      .focusable(true)
      .onPress {
        onSelect(rowIndex)
      }
  }

  private static func applyColumnWidth(_ width: Dimension, to view: StyledView) -> StyledView {
    switch width {
    case .auto:
      return view.frame(width: .points(0)).flexGrow(1).flexShrink(1)
    case .points(let pts):
      return view.frame(width: .points(pts)).flexShrink(0)
    case .percent(let pct):
      return view.frame(width: .percent(pct)).flexShrink(1)
    }
  }

  private static func justify(for alignment: AlignItems) -> JustifyContent {
    switch alignment {
    case .start, .stretch, .firstBaseline, .lastBaseline: return .start
    case .center: return .center
    case .end: return .end
    }
  }
}
