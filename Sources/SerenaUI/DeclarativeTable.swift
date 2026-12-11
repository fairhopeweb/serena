private import SerenaA11y
private import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Zero-Copy Virtual Row Slice

internal struct TableRowSlice<RowValue: Identifiable>: RandomAccessCollection {
  internal let count: Int
  internal let elementAt: (Int) -> RowValue
  internal let sortedIndices: [Int]?

  internal var startIndex: Int { 0 }
  internal var endIndex: Int { count }

  internal subscript(position: Int) -> RowValue {
    if let sortedIndices {
      return elementAt(sortedIndices[position])
    }
    return elementAt(position)
  }
}

// MARK: - Declarative Table

/// Declarative multi-column data table backed by `List` / `VariableHeightIndex` for O(log N)
/// 1M-row virtualization, clickable sortable column headers, and single/multi-row selection.
public struct Table<RowValue: Identifiable>: View, DirectStateBindable {
  private static var maxAutoSortRows: Int { 100_000 }

  private let rowCount: Int
  private let rowAt: (Int) -> RowValue
  public let columns: [AnyTableColumn<RowValue>]
  public let selection: Binding<Set<RowValue.ID>>?
  public let singleSelection: Binding<RowValue.ID?>?
  public let sortOrder: Binding<[KeyPathComparator<RowValue>]>?
  public let controller: ListController?
  public let rowHeight: Float
  public let headerHeight: Float
  @State private var internalSortOrder: [KeyPathComparator<RowValue>] = []
  @Environment(\.theme) private var theme

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_internalSortOrder)
  }

  public init<Data: RandomAccessCollection>(
    _ rows: Data,
    selection: Binding<Set<RowValue.ID>>? = nil,
    singleSelection: Binding<RowValue.ID?>? = nil,
    sortOrder: Binding<[KeyPathComparator<RowValue>]>? = nil,
    controller: ListController? = nil,
    rowHeight: Float = 34,
    headerHeight: Float = 36,
    @TableColumnBuilder<RowValue> columns: () -> [AnyTableColumn<RowValue>]
  ) where Data.Element == RowValue {
    self.rowCount = rows.count
    self.rowAt = { index in rows[rows.index(rows.startIndex, offsetBy: index)] }
    self.columns = columns()
    self.selection = selection
    self.singleSelection = singleSelection
    self.sortOrder = sortOrder
    self.controller = controller
    self.rowHeight = (rowHeight.isFinite && rowHeight > 0) ? rowHeight : 34
    self.headerHeight = (headerHeight.isFinite && headerHeight > 0) ? headerHeight : 36
  }

  public init<Data: RandomAccessCollection>(
    _ rows: Data,
    selection: Binding<RowValue.ID?>,
    sortOrder: Binding<[KeyPathComparator<RowValue>]>? = nil,
    controller: ListController? = nil,
    rowHeight: Float = 34,
    headerHeight: Float = 36,
    @TableColumnBuilder<RowValue> columns: () -> [AnyTableColumn<RowValue>]
  ) where Data.Element == RowValue {
    self.init(
      rows,
      selection: nil,
      singleSelection: selection,
      sortOrder: sortOrder,
      controller: controller,
      rowHeight: rowHeight,
      headerHeight: headerHeight,
      columns: columns
    )
  }

  @AppActor
  public var body: some View {
    let sortBinding = sortOrder ?? $internalSortOrder
    let activeSort = sortBinding.wrappedValue
    let slice = makeRowSlice(activeSort: activeSort)
    let cols = columns
    let activeTheme = theme

    VStack(alignment: .leading, spacing: 0) {
      headerRow(sortBinding: sortBinding, activeSort: activeSort)
      Divider()
      bodyList(slice: slice, columns: cols, theme: activeTheme)
    }
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .clipToBounds(true)
    .role(.table)
    .accessibilityLabel("Table")
  }

  private func makeRowSlice(
    activeSort: [KeyPathComparator<RowValue>]
  ) -> TableRowSlice<RowValue> {
    guard !activeSort.isEmpty && rowCount > 1 && rowCount <= Self.maxAutoSortRows else {
      return TableRowSlice(count: rowCount, elementAt: rowAt, sortedIndices: nil)
    }
    var indices = Array(0..<rowCount)
    let fetch = rowAt
    indices.sort { lhsIdx, rhsIdx in
      let lhs = fetch(lhsIdx)
      let rhs = fetch(rhsIdx)
      for comparator in activeSort {
        let cmp = comparator.compare(lhs, rhs)
        if cmp != 0 { return cmp < 0 }
      }
      return lhsIdx < rhsIdx
    }
    return TableRowSlice(count: rowCount, elementAt: rowAt, sortedIndices: indices)
  }

  @AppActor
  private func headerRow(
    sortBinding: Binding<[KeyPathComparator<RowValue>]>,
    activeSort: [KeyPathComparator<RowValue>]
  ) -> some View {
    HStack(alignment: .center, spacing: 0) {
      ForEach(Array(columns.enumerated()), id: \.offset) { pair in
        headerCell(
          column: pair.element,
          index: pair.offset,
          sortBinding: sortBinding,
          activeSort: activeSort
        )
      }
    }
    .frame(height: headerHeight)
    .alignSelf(.stretch)
    .flexShrink(0)
    .background(theme.palette.surfaceSubtle)
    .role(.row)
    .id("table.header")
  }

  @AppActor
  private func headerCell(
    column: AnyTableColumn<RowValue>,
    index: Int,
    sortBinding: Binding<[KeyPathComparator<RowValue>]>,
    activeSort: [KeyPathComparator<RowValue>]
  ) -> StyledView {
    let matchedSort = column.comparator.flatMap { comp in
      activeSort.first.flatMap { $0.targetsSameKeyPath(as: comp) ? $0 : nil }
    }
    let indicator =
      if let matchedSort {
        matchedSort.order == .forward ? " ^" : " v"
      } else {
        ""
      }
    let justify = Self.justify(for: column.alignment)
    let isSortable = column.comparator != nil

    var cell = HStack(alignment: .center, spacing: theme.spacing.xs, justify: justify) {
      Text("\(column.title)\(indicator)")
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(matchedSort != nil ? theme.palette.accent : theme.palette.foregroundMuted)
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .role(isSortable ? .button : .cell)
    .accessibilityLabel(column.title)
    .id("table.col.\(index)")

    cell = Self.applyColumnSizing(column, to: cell)
    if let comparator = column.comparator {
      cell = cell.focusable(true).onPress {
        var next = sortBinding.wrappedValue
        if let first = next.first, first.targetsSameKeyPath(as: comparator) {
          var toggled = first
          toggled.order = first.order.toggled
          next[0] = toggled
        } else {
          var fresh = comparator
          fresh.order = .forward
          next = [fresh]
        }
        sortBinding.wrappedValue = next
      }
    }
    return cell
  }

  @AppActor
  private func bodyList(
    slice: TableRowSlice<RowValue>,
    columns: [AnyTableColumn<RowValue>],
    theme: Theme
  ) -> AnyView {
    let rowH = Double(rowHeight)
    if let multi = selection {
      return AnyView(
        List(slice, controller: controller, selection: multi, estimatedRowHeight: rowH) { row in
          Self.dataRow(row: row, columns: columns, height: rowHeight, theme: theme)
        }
        .alignSelf(.stretch)
        .flexGrow(1)
        .flexShrink(1)
        .id("table.list")
      )
    }
    if let single = singleSelection {
      return AnyView(
        List(slice, controller: controller, selection: single, estimatedRowHeight: rowH) { row in
          Self.dataRow(row: row, columns: columns, height: rowHeight, theme: theme)
        }
        .alignSelf(.stretch)
        .flexGrow(1)
        .flexShrink(1)
        .id("table.list")
      )
    }
    return AnyView(
      List(slice, controller: controller, selection: nil, estimatedRowHeight: rowH) { row in
        Self.dataRow(row: row, columns: columns, height: rowHeight, theme: theme)
      }
      .alignSelf(.stretch)
      .flexGrow(1)
      .flexShrink(1)
      .id("table.list")
    )
  }

  @AppActor
  private static func dataRow(
    row: RowValue,
    columns: [AnyTableColumn<RowValue>],
    height: Float,
    theme: Theme
  ) -> StyledView {
    HStack(alignment: .center, spacing: 0) {
      ForEach(Array(columns.enumerated()), id: \.offset) { pair in
        let col = pair.element
        let justify = Self.justify(for: col.alignment)
        let cell = HStack(alignment: .center, spacing: 0, justify: justify) {
          col.makeCell(row)
        }
        .padding(horizontal: theme.spacing.sm, vertical: 4)
        .role(.cell)
        Self.applyColumnSizing(col, to: cell)
          .clipToBounds(true)
      }
    }
    .frame(minHeight: height)
    .alignSelf(.stretch)
    .role(.row)
    .id("table.row.\(row.id)")
  }

  private static func applyColumnSizing(
    _ column: AnyTableColumn<RowValue>,
    to view: StyledView
  ) -> StyledView {
    var styled: StyledView
    switch column.width {
    case .auto:
      styled = view.frame(width: .points(0)).flexGrow(1).flexShrink(1)
    case .points(let pts):
      styled = view.frame(width: .points(pts)).flexShrink(0)
    case .percent(let pct):
      styled = view.frame(width: .percent(pct)).flexShrink(1)
    }
    if column.minWidth != nil || column.maxWidth != nil {
      styled = styled.frame(minWidth: column.minWidth, maxWidth: column.maxWidth)
    }
    return styled
  }

  private static func justify(for alignment: HorizontalAlignment) -> JustifyContent {
    switch alignment {
    case .leading: return .start
    case .center: return .center
    case .trailing: return .end
    }
  }
}
