internal import SerenaA11y
private import SerenaCore
internal import SerenaLayout
public import SerenaRuntime

// MARK: - LazyHGrid

/// Horizontal grid flowing items column-major across `[GridItem]` rows, supporting both declarative
/// `@ViewBuilder` composition and `O(1)` realized-node virtualization over indexed datasets.
public struct LazyHGrid<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal struct IndexedSpec {
    let rows: [GridItem]
    let count: Int
    let controller: ListController?
    let estimatedColumnWidth: Double
    let spacing: Float
    let rowSpacing: Float
    let overscan: Int
    let itemBuilder: @AppActor (Int) -> ItemContent
    var idResolver: (@AppActor (AnyHashable) -> Int?)?
    var rowKeyProvider: (@AppActor (Int) -> AnyHashable)? = nil
  }

  internal enum Storage {
    case declarative(
      rows: [GridItem],
      alignment: VerticalAlignment,
      spacing: Float?,
      pinnedViews: PinnedScrollableViews,
      content: ItemContent
    )
    case indexed(IndexedSpec)
  }

  internal let storage: Storage

  public init(
    rows: [GridItem],
    alignment: VerticalAlignment = .center,
    spacing: Float? = nil,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: () -> ItemContent
  ) {
    self.storage = .declarative(
      rows: rows,
      alignment: alignment,
      spacing: spacing,
      pinnedViews: pinnedViews,
      content: content()
    )
  }

  public init(
    rows: [GridItem],
    count: Int,
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    rowSpacing: Float? = nil,
    overscan: Int = 2,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    let s = spacing.isFinite ? max(spacing, 0) : 0
    let rowS =
      rowSpacing.flatMap { $0.isFinite ? max($0, 0) : nil }
      ?? GridItem.defaultTrackSpacing(in: rows, fallback: s)
    self.storage = .indexed(
      IndexedSpec(
        rows: rows,
        count: max(0, count),
        controller: controller,
        estimatedColumnWidth: estimatedColumnWidth,
        spacing: s,
        rowSpacing: rowS,
        overscan: max(0, overscan),
        itemBuilder: content,
        idResolver: nil
      )
    )
  }

  public init(
    count: Int,
    rows: [GridItem],
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    rowSpacing: Float? = nil,
    overscan: Int = 2,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.init(
      rows: rows,
      count: count,
      controller: controller,
      estimatedColumnWidth: estimatedColumnWidth,
      spacing: spacing,
      rowSpacing: rowSpacing,
      overscan: overscan,
      content: content
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    rows: [GridItem],
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    let s = spacing.isFinite ? max(spacing, 0) : 0
    let rowS = GridItem.defaultTrackSpacing(in: rows, fallback: s)
    self.storage = .indexed(
      IndexedSpec(
        rows: rows,
        count: data.count,
        controller: controller,
        estimatedColumnWidth: estimatedColumnWidth,
        spacing: s,
        rowSpacing: rowS,
        overscan: 2,
        itemBuilder: { content(data[data.index(data.startIndex, offsetBy: $0)]) },
        idResolver: LazyStackHelpers.makeCollectionIDResolver(data: data, id: id),
        rowKeyProvider: LazyStackHelpers.makeCollectionKeyProvider(data: data, id: id)
      )
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    rows: [GridItem],
    _ data: Data,
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      rows: rows,
      data,
      id: \.id,
      controller: controller,
      estimatedColumnWidth: estimatedColumnWidth,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    rows: [GridItem],
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    self.init(
      rows: rows,
      data,
      id: id,
      controller: controller,
      estimatedColumnWidth: estimatedColumnWidth,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    rows: [GridItem],
    controller: ListController? = nil,
    estimatedColumnWidth: Double = 100.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      rows: rows,
      data,
      id: \.id,
      controller: controller,
      estimatedColumnWidth: estimatedColumnWidth,
      spacing: spacing,
      content: content
    )
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    switch storage {
    case .declarative(let rows, let alignment, let spacing, let pinnedViews, let content):
      return DeclarativeListHelpers.lowerDeclarativeHGrid(
        rows: rows,
        alignment: alignment,
        spacing: spacing,
        pinnedViews: pinnedViews,
        content: content,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let spec):
      return LazyStackHelpers.lowerIndexedHGrid(
        spec, in: &session, path: path, overlayPatch: overlayPatch
      )
    }
  }
}
