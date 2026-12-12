public import SerenaLayout
public import SerenaRuntime

// MARK: - AnyLayout

/// Type-erased cache box backing `AnyLayout` across dynamic layout switches.
public struct AnyLayoutCache {
  internal var layoutTypeID: ObjectIdentifier
  internal var storage: Any
}

private protocol AnyLayoutBox: Sendable {
  var layoutTypeID: ObjectIdentifier { get }

  @AppActor
  func makeCache(subviews: LayoutSubviews) -> AnyLayoutCache

  @AppActor
  func updateCache(_ cache: inout AnyLayoutCache, subviews: LayoutSubviews)

  @AppActor
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  ) -> SIMD2<Float>

  @AppActor
  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  )
}

private final class ConcreteLayoutBox<L: Layout>: AnyLayoutBox {
  let layout: L

  init(_ layout: L) {
    self.layout = layout
  }

  var layoutTypeID: ObjectIdentifier { ObjectIdentifier(L.self) }

  @AppActor
  func makeCache(subviews: LayoutSubviews) -> AnyLayoutCache {
    AnyLayoutCache(
      layoutTypeID: layoutTypeID,
      storage: layout.makeCache(subviews: subviews)
    )
  }

  @AppActor
  func updateCache(_ cache: inout AnyLayoutCache, subviews: LayoutSubviews) {
    if cache.layoutTypeID == layoutTypeID, var typed = cache.storage as? L.Cache {
      layout.updateCache(&typed, subviews: subviews)
      cache.storage = typed
    } else {
      cache = makeCache(subviews: subviews)
    }
  }

  @AppActor
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  ) -> SIMD2<Float> {
    if cache.layoutTypeID != layoutTypeID || !(cache.storage is L.Cache) {
      cache = makeCache(subviews: subviews)
    }
    var typed = (cache.storage as? L.Cache) ?? layout.makeCache(subviews: subviews)
    let size = layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &typed)
    cache.storage = typed
    return size
  }

  @AppActor
  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  ) {
    if cache.layoutTypeID != layoutTypeID || !(cache.storage is L.Cache) {
      cache = makeCache(subviews: subviews)
    }
    var typed = (cache.storage as? L.Cache) ?? layout.makeCache(subviews: subviews)
    layout.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &typed)
    cache.storage = typed
  }
}

/// Type-erased `Layout` wrapper allowing dynamic layout switching while preserving subview identity
/// and per-layout `Cache` safety.
public struct AnyLayout: Layout {
  private let box: any AnyLayoutBox

  public init<L: Layout>(_ layout: L) {
    if let existing = layout as? AnyLayout {
      self = existing
      return
    }
    self.box = ConcreteLayoutBox(layout)
  }

  @AppActor
  public func makeCache(subviews: LayoutSubviews) -> AnyLayoutCache {
    box.makeCache(subviews: subviews)
  }

  @AppActor
  public func updateCache(_ cache: inout AnyLayoutCache, subviews: LayoutSubviews) {
    box.updateCache(&cache, subviews: subviews)
  }

  @AppActor
  public func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  ) -> SIMD2<Float> {
    box.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
  }

  @AppActor
  public func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout AnyLayoutCache
  ) {
    box.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
  }
}

// MARK: - Built-In HStackLayout & VStackLayout

@AppActor
private enum StackLayoutAxisSolver {
  private struct ItemMetrics {
    let index: Int
    let priority: Double
    let minMain: Float
    let flexibility: Float
  }

  static func solve(
    isHorizontal: Bool,
    spacing: Float?,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews
  ) -> (sizes: [SIMD2<Float>], totalMain: Float, maxCross: Float) {
    guard !subviews.isEmpty else { return ([], 0, 0) }
    let gap = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
    let totalGap = gap * Float(max(0, subviews.count - 1))
    let proposedMain = isHorizontal ? proposal.width : proposal.height
    let proposedCross = isHorizontal ? proposal.height : proposal.width

    if proposedMain == nil || proposedMain?.isFinite == false {
      return solveUnbounded(
        isHorizontal: isHorizontal,
        totalGap: totalGap,
        proposedMain: proposedMain,
        proposedCross: proposedCross,
        subviews: subviews
      )
    }

    let finiteMain = max(0, proposedMain ?? 0)
    let metrics = measureMetrics(
      isHorizontal: isHorizontal,
      proposedCross: proposedCross,
      subviews: subviews
    )
    let allocated = distributeSpace(
      finiteMain: finiteMain,
      totalGap: totalGap,
      isHorizontal: isHorizontal,
      proposedCross: proposedCross,
      metrics: metrics,
      subviews: subviews
    )
    var sumMain: Float = 0
    var maxCross: Float = 0
    for s in allocated {
      sumMain += isHorizontal ? s.x : s.y
      maxCross = max(maxCross, isHorizontal ? s.y : s.x)
    }
    return (allocated, sumMain + totalGap, maxCross)
  }

  private static func solveUnbounded(
    isHorizontal: Bool,
    totalGap: Float,
    proposedMain: Float?,
    proposedCross: Float?,
    subviews: LayoutSubviews
  ) -> (sizes: [SIMD2<Float>], totalMain: Float, maxCross: Float) {
    let itemProposal = makeProposal(
      isHorizontal: isHorizontal,
      main: proposedMain,
      cross: proposedCross
    )
    var sizes: [SIMD2<Float>] = []
    sizes.reserveCapacity(subviews.count)
    var sumMain: Float = 0
    var maxCross: Float = 0
    for subview in subviews {
      let s = subview.sizeThatFits(itemProposal)
      sizes.append(s)
      sumMain += isHorizontal ? s.x : s.y
      maxCross = max(maxCross, isHorizontal ? s.y : s.x)
    }
    return (sizes, sumMain + totalGap, maxCross)
  }

  private static func measureMetrics(
    isHorizontal: Bool,
    proposedCross: Float?,
    subviews: LayoutSubviews
  ) -> [ItemMetrics] {
    let minProp = makeProposal(isHorizontal: isHorizontal, main: 0, cross: proposedCross)
    let maxProp = makeProposal(isHorizontal: isHorizontal, main: .infinity, cross: proposedCross)
    var metrics: [ItemMetrics] = []
    metrics.reserveCapacity(subviews.count)
    for (idx, subview) in subviews.enumerated() {
      let minS = subview.sizeThatFits(minProp)
      let maxS = subview.sizeThatFits(maxProp)
      let minM = isHorizontal ? minS.x : minS.y
      let maxM = isHorizontal ? maxS.x : maxS.y
      metrics.append(
        ItemMetrics(
          index: idx,
          priority: subview.priority,
          minMain: minM,
          flexibility: max(0, maxM - minM)
        )
      )
    }
    return metrics
  }

  private static func distributeSpace(
    finiteMain: Float,
    totalGap: Float,
    isHorizontal: Bool,
    proposedCross: Float?,
    metrics: [ItemMetrics],
    subviews: LayoutSubviews
  ) -> [SIMD2<Float>] {
    var remaining = max(0, finiteMain - totalGap)
    var allocated = [SIMD2<Float>](repeating: .zero, count: subviews.count)
    let priorities = Array(Set(metrics.map(\.priority))).sorted(by: >)
    for (pIdx, prio) in priorities.enumerated() {
      let lowerMin = metrics.reduce(Float(0)) { acc, m in
        m.priority < prio ? acc + m.minMain : acc
      }
      let group = metrics.filter { $0.priority == prio }.sorted { lhs, rhs in
        lhs.flexibility != rhs.flexibility
          ? lhs.flexibility < rhs.flexibility
          : lhs.index < rhs.index
      }
      var groupAvail = pIdx + 1 < priorities.count ? max(0, remaining - lowerMin) : remaining
      var unallocated = group.count
      for item in group {
        let share = groupAvail / Float(max(1, unallocated))
        let itemProp = makeProposal(isHorizontal: isHorizontal, main: share, cross: proposedCross)
        let measured = subviews[item.index].sizeThatFits(itemProp)
        allocated[item.index] = measured
        let usedMain = isHorizontal ? measured.x : measured.y
        groupAvail = max(0, groupAvail - usedMain)
        remaining = max(0, remaining - usedMain)
        unallocated -= 1
      }
    }
    return allocated
  }

  private static func makeProposal(
    isHorizontal: Bool,
    main: Float?,
    cross: Float?
  ) -> ProposedViewSize {
    isHorizontal
      ? ProposedViewSize(width: main, height: cross)
      : ProposedViewSize(width: cross, height: main)
  }
}

/// Horizontal stack conforming to `Layout` for direct composition or `AnyLayout` switching.
public struct HStackLayout: Layout, Equatable {
  public var alignment: VerticalAlignment
  public var spacing: Float?

  public init(alignment: VerticalAlignment = .center, spacing: Float? = nil) {
    self.alignment = alignment
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
  }

  @AppActor
  public func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) -> SIMD2<Float> {
    let solved = StackLayoutAxisSolver.solve(
      isHorizontal: true,
      spacing: spacing,
      proposal: proposal,
      subviews: subviews
    )
    return SIMD2(solved.totalMain, solved.maxCross)
  }

  @AppActor
  public func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) {
    guard !subviews.isEmpty else { return }
    let gap = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
    let solved = StackLayoutAxisSolver.solve(
      isHorizontal: true,
      spacing: gap,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
      subviews: subviews
    )
    if alignment == .firstTextBaseline || alignment == .lastTextBaseline {
      let dims = subviews.enumerated().map { idx, subview in
        subview.dimensions(in: ProposedViewSize(width: solved.sizes[idx].x, height: bounds.height))
      }
      let maxAscent = dims.reduce(Float(0)) { acc, d in max(acc, d[alignment]) }
      var x = bounds.x
      for (idx, subview) in subviews.enumerated() {
        let itemSize = solved.sizes[idx]
        let y = bounds.y + (maxAscent - dims[idx][alignment])
        subview.place(
          at: SIMD2(x, y),
          anchor: .topLeading,
          proposal: ProposedViewSize(width: itemSize.x, height: bounds.height)
        )
        x += itemSize.x + gap
      }
      return
    }
    let (yPos, anchor): (Float, UnitPoint) =
      switch alignment {
      case .top, .firstTextBaseline:
        (bounds.y, .topLeading)
      case .center:
        (bounds.y + bounds.height * 0.5, .leading)
      case .bottom, .lastTextBaseline:
        (bounds.y + bounds.height, .bottomLeading)
      }
    var x = bounds.x
    for (idx, subview) in subviews.enumerated() {
      let itemSize = solved.sizes[idx]
      subview.place(
        at: SIMD2(x, yPos),
        anchor: anchor,
        proposal: ProposedViewSize(width: itemSize.x, height: bounds.height)
      )
      x += itemSize.x + gap
    }
  }
}

/// Vertical stack conforming to `Layout` for direct composition or `AnyLayout` switching.
public struct VStackLayout: Layout, Equatable {
  public var alignment: HorizontalAlignment
  public var spacing: Float?

  public init(alignment: HorizontalAlignment = .center, spacing: Float? = nil) {
    self.alignment = alignment
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
  }

  @AppActor
  public func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) -> SIMD2<Float> {
    let solved = StackLayoutAxisSolver.solve(
      isHorizontal: false,
      spacing: spacing,
      proposal: proposal,
      subviews: subviews
    )
    return SIMD2(solved.maxCross, solved.totalMain)
  }

  @AppActor
  public func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) {
    guard !subviews.isEmpty else { return }
    let gap = spacing.flatMap { $0.isFinite ? max($0, 0) : nil } ?? 0
    let solved = StackLayoutAxisSolver.solve(
      isHorizontal: false,
      spacing: gap,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
      subviews: subviews
    )
    let (xPos, anchor): (Float, UnitPoint) =
      switch alignment {
      case .leading:
        (bounds.x, .topLeading)
      case .center:
        (bounds.x + bounds.width * 0.5, .top)
      case .trailing:
        (bounds.x + bounds.width, .topTrailing)
      }
    var y = bounds.y
    for (idx, subview) in subviews.enumerated() {
      let itemSize = solved.sizes[idx]
      subview.place(
        at: SIMD2(xPos, y),
        anchor: anchor,
        proposal: ProposedViewSize(width: bounds.width, height: itemSize.y)
      )
      y += itemSize.y + gap
    }
  }
}
