internal import SerenaA11y
private import SerenaCore
internal import SerenaLayout
public import SerenaRuntime

extension LazyStackHelpers {
  internal static func itemPath(
    _ p: StructuralPath, tag: UInt8, idx: Int, key: AnyHashable?
  ) -> StructuralPath {
    if let key { return p.child(tag: tag, value: 0).child(id: key) }
    return p.child(tag: tag, value: UInt64(bitPattern: Int64(idx)))
  }

  internal static func makeCollectionKeyProvider<Data: RandomAccessCollection, ID: Hashable>(
    data: Data, id: KeyPath<Data.Element, ID>
  ) -> @AppActor (Int) -> AnyHashable {
    { AnyHashable(data[data.index(data.startIndex, offsetBy: $0)][keyPath: id]) }
  }
}

// MARK: - LazyVStack & LazyHStack

/// Lazy vertical stack supporting both declarative `@ViewBuilder` composition (with alignment,
/// spacing, and `PinnedScrollableViews`) and `O(log N)` virtualized streams.
public struct LazyVStack<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal enum Storage {
    case declarative(
      alignment: HorizontalAlignment,
      spacing: Float?,
      pinnedViews: PinnedScrollableViews,
      content: ItemContent
    )
    case indexed(LazyLinearConfig<ItemContent>)
  }

  internal var storage: Storage

  public init(
    alignment: HorizontalAlignment = .center,
    spacing: Float? = nil,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: () -> ItemContent
  ) {
    self.storage = .declarative(
      alignment: alignment,
      spacing: spacing,
      pinnedViews: pinnedViews,
      content: content()
    )
  }

  public init(
    count: Int,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    overscan: Int = 4,
    autoMeasureRowHeights: Bool = false,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.storage = .indexed(
      .init(
        false, count, controller, estimatedItemHeight, spacing, overscan, content,
        autoMeasureRowHeights: autoMeasureRowHeights)
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    var cfg = LazyLinearConfig<ItemContent>(
      false, data.count, controller, estimatedItemHeight, spacing, 4
    ) { content(data[data.index(data.startIndex, offsetBy: $0)]) }
    cfg.data = ListRowSource(data, id: id)
    cfg.autoMeasureRowHeights = autoMeasureRowHeights
    self.storage = .indexed(cfg)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    estimatedItemHeight: Double = 44.0,
    spacing: Float = 0,
    autoMeasureRowHeights: Bool = false,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      data,
      id: \.id,
      controller: controller,
      estimatedItemHeight: estimatedItemHeight,
      spacing: spacing,
      autoMeasureRowHeights: autoMeasureRowHeights,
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
    case .declarative(let alignment, let spacing, let pinnedViews, let content):
      return DeclarativeListHelpers.lowerDeclarativeLinearStack(
        isHorizontal: false,
        alignItems: alignment.alignItems,
        spacing: spacing,
        pinnedViews: pinnedViews,
        content: content,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let cfg):
      return LazyStackHelpers.lowerLinearStack(
        cfg, in: &session, path: path, overlayPatch: overlayPatch
      )
    }
  }
}

/// Lazy horizontal stack supporting both declarative `@ViewBuilder` composition (with alignment,
/// spacing, and `PinnedScrollableViews`) and `O(log N)` virtualized streams.
public struct LazyHStack<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal enum Storage {
    case declarative(
      alignment: VerticalAlignment,
      spacing: Float?,
      pinnedViews: PinnedScrollableViews,
      content: ItemContent
    )
    case indexed(LazyLinearConfig<ItemContent>)
  }

  internal var storage: Storage

  public init(
    alignment: VerticalAlignment = .center,
    spacing: Float? = nil,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: () -> ItemContent
  ) {
    self.storage = .declarative(
      alignment: alignment,
      spacing: spacing,
      pinnedViews: pinnedViews,
      content: content()
    )
  }

  public init(
    count: Int,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    overscan: Int = 4,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.storage = .indexed(
      .init(true, count, controller, estimatedItemWidth, spacing, overscan, content)
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    var cfg = LazyLinearConfig<ItemContent>(
      true, data.count, controller, estimatedItemWidth, spacing, 4
    ) { content(data[data.index(data.startIndex, offsetBy: $0)]) }
    cfg.data = ListRowSource(data, id: id)
    self.storage = .indexed(cfg)
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    _ data: Data,
    controller: ListController? = nil,
    estimatedItemWidth: Double = 100.0,
    spacing: Float = 0,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      data,
      id: \.id,
      controller: controller,
      estimatedItemWidth: estimatedItemWidth,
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
    case .declarative(let alignment, let spacing, let pinnedViews, let content):
      return DeclarativeListHelpers.lowerDeclarativeLinearStack(
        isHorizontal: true,
        alignItems: alignment.alignItems,
        spacing: spacing,
        pinnedViews: pinnedViews,
        content: content,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let cfg):
      return LazyStackHelpers.lowerLinearStack(
        cfg, in: &session, path: path, overlayPatch: overlayPatch
      )
    }
  }
}

// MARK: - LazyVGrid

/// Vertical grid supporting declarative `@ViewBuilder` composition with `[GridItem]` tracks and
/// `O(1)` realized-node virtualization over indexed or collection datasets.
public struct LazyVGrid<ItemContent: View>: PrimitiveView, ViewLowerable {
  internal struct IndexedSpec {
    let columns: [GridItem]
    let count: Int
    let controller: ListController?
    let estimatedRowHeight: Double
    let spacing: Float
    let columnSpacing: Float
    let overscan: Int
    let itemBuilder: @AppActor (Int) -> ItemContent
    var idResolver: (@AppActor (AnyHashable) -> Int?)?
    var rowKeyProvider: (@AppActor (Int) -> AnyHashable)? = nil
  }

  internal enum Storage {
    case declarative(
      columns: [GridItem],
      alignment: HorizontalAlignment,
      spacing: Float?,
      pinnedViews: PinnedScrollableViews,
      content: ItemContent
    )
    case indexed(IndexedSpec)
  }

  internal let storage: Storage

  public init(
    columns: [GridItem],
    alignment: HorizontalAlignment = .center,
    spacing: Float? = nil,
    pinnedViews: PinnedScrollableViews = [],
    @ViewBuilder content: () -> ItemContent
  ) {
    self.storage = .declarative(
      columns: columns,
      alignment: alignment,
      spacing: spacing,
      pinnedViews: pinnedViews,
      content: content()
    )
  }

  public init(
    columns: [GridItem],
    count: Int,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    columnSpacing: Float? = nil,
    overscan: Int = 2,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    let s = spacing.isFinite ? max(spacing, 0) : 0
    let colS =
      columnSpacing.flatMap { $0.isFinite ? max($0, 0) : nil }
      ?? GridItem.defaultTrackSpacing(in: columns, fallback: s)
    self.storage = .indexed(
      IndexedSpec(
        columns: columns,
        count: max(0, count),
        controller: controller,
        estimatedRowHeight: estimatedRowHeight,
        spacing: s,
        columnSpacing: colS,
        overscan: max(0, overscan),
        itemBuilder: content,
        idResolver: nil
      )
    )
  }

  public init(
    count: Int,
    columns: [GridItem],
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    columnSpacing: Float? = nil,
    overscan: Int = 2,
    @ViewBuilder content: @escaping @AppActor (Int) -> ItemContent
  ) {
    self.init(
      columns: columns,
      count: count,
      controller: controller,
      estimatedRowHeight: estimatedRowHeight,
      spacing: spacing,
      columnSpacing: columnSpacing,
      overscan: overscan,
      content: content
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection, ID: Hashable>(
    columns: [GridItem],
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) {
    let s = spacing.isFinite ? max(spacing, 0) : 0
    let colS = GridItem.defaultTrackSpacing(in: columns, fallback: s)
    self.storage = .indexed(
      IndexedSpec(
        columns: columns,
        count: data.count,
        controller: controller,
        estimatedRowHeight: estimatedRowHeight,
        spacing: s,
        columnSpacing: colS,
        overscan: 2,
        itemBuilder: { content(data[data.index(data.startIndex, offsetBy: $0)]) },
        idResolver: LazyStackHelpers.makeCollectionIDResolver(data: data, id: id),
        rowKeyProvider: LazyStackHelpers.makeCollectionKeyProvider(data: data, id: id)
      )
    )
  }

  @AppActor
  public init<Data: RandomAccessCollection>(
    columns: [GridItem],
    _ data: Data,
    controller: ListController? = nil,
    estimatedRowHeight: Double = 80.0,
    spacing: Float = 8,
    @ViewBuilder content: @escaping @AppActor (Data.Element) -> ItemContent
  ) where Data.Element: Identifiable {
    self.init(
      columns: columns,
      data,
      id: \.id,
      controller: controller,
      estimatedRowHeight: estimatedRowHeight,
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
    case .declarative(let cols, let alignment, let spacing, let pinnedViews, let content):
      return DeclarativeListHelpers.lowerDeclarativeVGrid(
        columns: cols,
        alignment: alignment,
        spacing: spacing,
        pinnedViews: pinnedViews,
        content: content,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .indexed(let spec):
      return LazyStackHelpers.lowerIndexedVGrid(
        spec, in: &session, path: path, overlayPatch: overlayPatch
      )
    }
  }
}
