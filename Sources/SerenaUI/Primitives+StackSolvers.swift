internal import SerenaLayout
internal import SerenaRuntime

/// Native `DisplayMode.custom` solvers for `ZStack` (bounding union of all children + 2D alignment
/// + `.alignmentGuide` + RTL) and guide-aware `HStack`/`VStack` containers.
@AppActor
internal enum StackCustomSolvers {
  private struct ZMeasuredItem {
    let id: LayoutNodeID
    let relX: Float
    let relY: Float
    let width: Float
    let height: Float
    let firstBaseline: Float?
    let lastBaseline: Float?
  }

  internal static func makeZStackSolver(
    alignment: Alignment,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool,
    hasDefiniteH: Bool,
    containerStyle: CompactStyle = CompactStyle()
  ) -> CustomLayoutBox {
    let padH =
      max(0, containerStyle.padding.leading.isFinite ? containerStyle.padding.leading : 0)
      + max(0, containerStyle.padding.trailing.isFinite ? containerStyle.padding.trailing : 0)
      + max(0, containerStyle.border.leading.isFinite ? containerStyle.border.leading : 0)
      + max(0, containerStyle.border.trailing.isFinite ? containerStyle.border.trailing : 0)
    let padV =
      max(0, containerStyle.padding.top.isFinite ? containerStyle.padding.top : 0)
      + max(0, containerStyle.padding.bottom.isFinite ? containerStyle.padding.bottom : 0)
      + max(0, containerStyle.border.top.isFinite ? containerStyle.border.top : 0)
      + max(0, containerStyle.border.bottom.isFinite ? containerStyle.border.bottom : 0)
    let minInnerW: Float =
      if case .points(let pts) = containerStyle.minWidth, pts.isFinite {
        max(0, pts - padH)
      } else { 0 }
    let minInnerH: Float =
      if case .points(let pts) = containerStyle.minHeight, pts.isFinite {
        max(0, pts - padV)
      } else { 0 }
    let hasGuides = childGuides.contains { $0 != nil }
    let cacheKey: UInt64 =
      hasGuides
      ? 0
      : (0x257A_C400_0000_0000
        ^ UInt64(alignment.horizontal.rawValue)
        ^ (UInt64(alignment.vertical.rawValue) << 8)
        ^ (isRoot ? (1 << 16) : 0)
        ^ (hasDefiniteH ? (1 << 17) : 0)
        ^ (UInt64(minInnerW.bitPattern) << 18)
        ^ (UInt64(minInnerH.bitPattern) << 32))
    return CustomLayoutBox(cacheKey: cacheKey) { _, availW, availH, driver in
      solveZStack(
        alignment: alignment,
        childGuides: childGuides,
        isRoot: isRoot,
        hasDefiniteH: hasDefiniteH,
        minInnerW: minInnerW,
        minInnerH: minInnerH,
        availW: availW,
        availH: availH,
        driver: &driver
      )
    }
  }

  private static func solveZStack(
    alignment: Alignment,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool,
    hasDefiniteH: Bool,
    minInnerW: Float,
    minInnerH: Float,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let count = driver.childCount
    guard count > 0 else { return .zero }

    var items: [ZMeasuredItem] = []
    items.reserveCapacity(count)
    var minX = Float.greatestFiniteMagnitude
    var maxX = -Float.greatestFiniteMagnitude
    var minY = Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude

    for i in 0..<count {
      guard let childID = driver.childID(at: i),
        let style = driver.style(of: childID),
        style.display != .none && style.position != .absolute
      else { continue }
      let m = driver.measureChild(childID, availableWidth: availW, availableHeight: availH)
      let dims = dimensions(for: m, guide: i < childGuides.count ? childGuides[i] : nil)
      let relX = -dims[alignment.horizontal]
      let relY = -dims[alignment.vertical]
      minX = min(minX, relX)
      maxX = max(maxX, relX + dims.width)
      minY = min(minY, relY)
      maxY = max(maxY, relY + dims.height)
      items.append(
        ZMeasuredItem(
          id: childID, relX: relX, relY: relY, width: dims.width, height: dims.height,
          firstBaseline: dims.firstBaseline, lastBaseline: dims.lastBaseline
        )
      )
    }

    guard !items.isEmpty else { return .zero }
    let unionW = max(0, maxX - minX)
    let unionH = max(0, maxY - minY)
    let (firstB, lastB) = zStackBaselines(items: items, minY: minY)

    if driver.isPerformingLayout {
      let boxW = max(availW.definiteValue ?? unionW, minInnerW)
      let boxH = max(
        (isRoot && !hasDefiniteH) ? unionH : (availH.definiteValue ?? unionH),
        minInnerH
      )
      placeZStackItems(
        items: items, alignment: alignment, minX: minX, minY: minY,
        unionW: unionW, unionH: unionH, boxW: boxW, boxH: boxH, driver: &driver
      )
    }
    return LeafMeasurement(size: SIMD2(unionW, unionH), firstBaseline: firstB, lastBaseline: lastB)
  }

  private static func zStackBaselines(
    items: [ZMeasuredItem],
    minY: Float
  ) -> (Float?, Float?) {
    var firstB: Float? = nil
    var lastB: Float? = nil
    for item in items {
      if firstB == nil, let fb = item.firstBaseline {
        firstB = (item.relY - minY) + fb
      }
      if let lb = item.lastBaseline ?? item.firstBaseline {
        lastB = (item.relY - minY) + lb
      }
    }
    return (firstB, lastB)
  }

  private static func placeZStackItems(
    items: [ZMeasuredItem],
    alignment: Alignment,
    minX: Float,
    minY: Float,
    unionW: Float,
    unionH: Float,
    boxW: Float,
    boxH: Float,
    driver: inout CustomLayoutDriver
  ) {
    let offsetX: Float =
      switch alignment.horizontal {
      case .leading: 0
      case .center: (boxW - unionW) * 0.5
      case .trailing: boxW - unionW
      }
    let offsetY: Float =
      switch alignment.vertical {
      case .top, .firstTextBaseline: 0
      case .center: (boxH - unionH) * 0.5
      case .bottom, .lastTextBaseline: boxH - unionH
      }
    let isRTL = driver.layoutDirection.isRTL
    for item in items {
      let logicalX = offsetX + (item.relX - minX)
      let physX = isRTL ? (boxW - logicalX - item.width) : logicalX
      let physY = offsetY + (item.relY - minY)
      driver.placeChild(item.id, x: physX, y: physY, width: item.width, height: item.height)
    }
  }

}

extension StackCustomSolvers {
  private struct GuidedItem {
    let id: LayoutNodeID
    let size: SIMD2<Float>
    let alignment: AlignItems
    let crossRel: Float
    let stretches: Bool
    let firstBaseline: Float?
  }

  /// Children overriding the stack's alignment share a guide only with their own group.
  private struct CrossBounds {
    var lower = Float.greatestFiniteMagnitude
    var upper = -Float.greatestFiniteMagnitude

    mutating func include(_ origin: Float, size: Float) {
      lower = min(lower, origin)
      upper = max(upper, origin + size)
    }

    func position(of item: GuidedItem, in extent: Float) -> Float {
      let free = extent - (upper - lower)
      let offset: Float =
        switch item.alignment {
        case .start, .stretch, .firstBaseline: 0
        case .center: free * 0.5
        case .end, .lastBaseline: free
        }
      return offset + (item.crossRel - lower)
    }
  }

  internal static func makeGuidedStackSolver(
    style: CompactStyle,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool
  ) -> CustomLayoutBox {
    let isHorizontal = style.direction == .row
    let spacing = isHorizontal ? style.columnGap : style.rowGap
    let alignment = style.alignItems
    let placement = style.justifyContent
    let naturalHeight = isRoot && style.height == .auto
    return CustomLayoutBox(cacheKey: 0) { _, availW, availH, driver in
      solveGuidedStack(
        isHorizontal: isHorizontal, alignment: alignment, placement: placement, spacing: spacing,
        childGuides: childGuides, naturalHeight: naturalHeight,
        availW: availW, availH: availH, driver: &driver
      )
    }
  }

  private static func solveGuidedStack(
    isHorizontal: Bool,
    alignment: AlignItems,
    placement: JustifyContent,
    spacing: Float,
    childGuides: [AlignmentGuideSpec?],
    naturalHeight: Bool,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let count = driver.childCount
    guard count > 0 else { return .zero }

    var items: [GuidedItem] = []
    items.reserveCapacity(count)
    var sumMain: Float = 0
    var bounds = InlineArray<6, CrossBounds>(repeating: CrossBounds())
    var unionCross: Float = 0

    for i in 0..<count {
      guard let childID = driver.childID(at: i),
        let style = driver.style(of: childID),
        style.display != .none && style.position != .absolute
      else { continue }
      let m = driver.measureChild(
        childID,
        availableWidth: isHorizontal ? .maxContent : availW,
        availableHeight: isHorizontal ? availH : .maxContent
      )
      let dims = dimensions(for: m, guide: i < childGuides.count ? childGuides[i] : nil)
      let mainSize = isHorizontal ? dims.width : dims.height
      let crossSize = isHorizontal ? dims.height : dims.width
      let effective = style.alignSelf ?? alignment
      let crossRel = -crossGuide(effective, in: dims, isHorizontal: isHorizontal)
      let group = Int(effective.rawValue)
      bounds[group].include(crossRel, size: crossSize)
      unionCross = max(unionCross, bounds[group].upper - bounds[group].lower)
      sumMain += mainSize
      let stretches =
        effective == .stretch && (isHorizontal ? style.height : style.width) == .auto
        && (style.aspectRatio == nil || mainSize == 0)
      items.append(
        GuidedItem(
          id: childID, size: SIMD2(dims.width, dims.height), alignment: effective,
          crossRel: crossRel, stretches: stretches, firstBaseline: dims.firstBaseline
        )
      )
    }

    guard !items.isEmpty else { return .zero }
    let unionMain = sumMain + spacing * Float(items.count - 1)
    let naturalW = isHorizontal ? unionMain : unionCross
    let naturalH = isHorizontal ? unionCross : unionMain
    let boxW = availW.definiteValue ?? naturalW
    let boxH = naturalHeight ? naturalH : (availH.definiteValue ?? naturalH)
    let (start, gap) = mainSpacing(
      placement, free: (isHorizontal ? boxW : boxH) - unionMain, gap: spacing, count: items.count
    )
    if driver.isPerformingLayout {
      placeGuidedStackItems(
        items: items, isHorizontal: isHorizontal, bounds: bounds, start: start, gap: gap,
        boxW: boxW, boxH: boxH, driver: &driver
      )
    }
    let firstB: Float? =
      isHorizontal
      ? items.first(where: { $0.firstBaseline != nil }).map {
        bounds[Int($0.alignment.rawValue)].position(of: $0, in: boxH) + ($0.firstBaseline ?? 0)
      }
      : items.first?.firstBaseline.map { start + $0 }
    return LeafMeasurement(
      size: SIMD2(naturalW, naturalH), firstBaseline: firstB, lastBaseline: firstB)
  }

  private static func crossGuide(
    _ alignment: AlignItems, in dims: ViewDimensions, isHorizontal: Bool
  ) -> Float {
    switch alignment {
    case .start: isHorizontal ? dims[.top] : dims[.leading]
    case .center: isHorizontal ? dims[VerticalAlignment.center] : dims[HorizontalAlignment.center]
    case .end: isHorizontal ? dims[.bottom] : dims[.trailing]
    case .firstBaseline: isHorizontal ? dims[.firstTextBaseline] : 0
    case .lastBaseline: isHorizontal ? dims[.lastTextBaseline] : dims.width
    case .stretch: 0
    }
  }

  private static func mainSpacing(
    _ placement: JustifyContent, free: Float, gap: Float, count: Int
  ) -> (Float, Float) {
    switch placement {
    case .start: return (0, gap)
    case .center: return (free * 0.5, gap)
    case .end: return (free, gap)
    case .spaceBetween:
      return (0, count > 1 ? gap + max(0, free) / Float(count - 1) : gap)
    case .spaceAround, .spaceEvenly:
      guard free > 0 else { return (free * 0.5, gap) }
      let extra = free / Float(placement == .spaceAround ? count : count + 1)
      return (placement == .spaceAround ? extra * 0.5 : extra, gap + extra)
    }
  }

  private static func placeGuidedStackItems(
    items: [GuidedItem],
    isHorizontal: Bool,
    bounds: borrowing InlineArray<6, CrossBounds>,
    start: Float,
    gap: Float,
    boxW: Float,
    boxH: Float,
    driver: inout CustomLayoutDriver
  ) {
    let isRTL = driver.layoutDirection.isRTL
    let crossBox = isHorizontal ? boxH : boxW
    var cursor = start
    for item in items {
      let group = bounds[Int(item.alignment.rawValue)]
      let crossLogical = group.position(of: item, in: crossBox)
      let width = !isHorizontal && item.stretches ? boxW : item.size.x
      let height = isHorizontal && item.stretches ? boxH : item.size.y
      let logicalX = isHorizontal ? cursor : crossLogical
      let physX = isRTL ? boxW - logicalX - width : logicalX
      driver.placeChild(
        item.id, x: physX, y: isHorizontal ? crossLogical : cursor, width: width, height: height
      )
      cursor += (isHorizontal ? width : height) + gap
    }
  }

  private static func dimensions(
    for measurement: LeafMeasurement,
    guide: AlignmentGuideSpec?
  ) -> ViewDimensions {
    if let guide {
      return guide.dimensions(from: measurement)
    }
    return ViewDimensions(
      width: measurement.size.x,
      height: measurement.size.y,
      firstBaseline: measurement.firstBaseline,
      lastBaseline: measurement.lastBaseline
    )
  }
}
