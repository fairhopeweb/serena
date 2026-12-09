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

  private struct GuidedItem {
    let id: LayoutNodeID
    let size: SIMD2<Float>
    let crossRel: Float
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

  internal static func makeGuidedHStackSolver(
    alignment: VerticalAlignment,
    spacing: Float,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool,
    hasDefiniteH: Bool
  ) -> CustomLayoutBox {
    CustomLayoutBox(cacheKey: 0) { _, availW, availH, driver in
      solveGuidedStack(
        isHorizontal: true, hAlign: .center, vAlign: alignment, spacing: spacing,
        childGuides: childGuides, isRoot: isRoot, hasDefiniteH: hasDefiniteH,
        availW: availW, availH: availH, driver: &driver
      )
    }
  }

  internal static func makeGuidedVStackSolver(
    alignment: HorizontalAlignment,
    spacing: Float,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool,
    hasDefiniteH: Bool
  ) -> CustomLayoutBox {
    CustomLayoutBox(cacheKey: 0) { _, availW, availH, driver in
      solveGuidedStack(
        isHorizontal: false, hAlign: alignment, vAlign: .center, spacing: spacing,
        childGuides: childGuides, isRoot: isRoot, hasDefiniteH: hasDefiniteH,
        availW: availW, availH: availH, driver: &driver
      )
    }
  }

  private static func solveGuidedStack(
    isHorizontal: Bool,
    hAlign: HorizontalAlignment,
    vAlign: VerticalAlignment,
    spacing: Float,
    childGuides: [AlignmentGuideSpec?],
    isRoot: Bool,
    hasDefiniteH: Bool,
    availW: AvailableSpace,
    availH: AvailableSpace,
    driver: inout CustomLayoutDriver
  ) -> LeafMeasurement {
    let count = driver.childCount
    guard count > 0 else { return .zero }

    var items: [GuidedItem] = []
    items.reserveCapacity(count)
    var sumMain: Float = 0
    var minCross = Float.greatestFiniteMagnitude
    var maxCross = -Float.greatestFiniteMagnitude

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
      let crossRel = isHorizontal ? -dims[vAlign] : -dims[hAlign]
      sumMain += mainSize
      minCross = min(minCross, crossRel)
      maxCross = max(maxCross, crossRel + crossSize)
      items.append(
        GuidedItem(
          id: childID, size: SIMD2(dims.width, dims.height), crossRel: crossRel,
          firstBaseline: dims.firstBaseline, lastBaseline: dims.lastBaseline
        )
      )
    }

    guard !items.isEmpty else { return .zero }
    let unionMain = sumMain + spacing * Float(max(0, items.count - 1))
    let unionCross = max(0, maxCross - minCross)
    let naturalW = isHorizontal ? unionMain : unionCross
    let naturalH = isHorizontal ? unionCross : unionMain

    if driver.isPerformingLayout {
      let boxW = availW.definiteValue ?? naturalW
      let boxH = (isRoot && !hasDefiniteH) ? naturalH : (availH.definiteValue ?? naturalH)
      placeGuidedStackItems(
        items: items, isHorizontal: isHorizontal, hAlign: hAlign, vAlign: vAlign,
        spacing: spacing, minCross: minCross, unionCross: unionCross,
        boxW: boxW, boxH: boxH, driver: &driver
      )
    }
    let firstB: Float? =
      isHorizontal
      ? items.first(where: { $0.firstBaseline != nil }).map {
        ($0.crossRel - minCross) + ($0.firstBaseline ?? 0)
      }
      : items.first?.firstBaseline
    return LeafMeasurement(
      size: SIMD2(naturalW, naturalH), firstBaseline: firstB, lastBaseline: firstB)
  }

  private static func placeGuidedStackItems(
    items: [GuidedItem],
    isHorizontal: Bool,
    hAlign: HorizontalAlignment,
    vAlign: VerticalAlignment,
    spacing: Float,
    minCross: Float,
    unionCross: Float,
    boxW: Float,
    boxH: Float,
    driver: inout CustomLayoutDriver
  ) {
    let isRTL = driver.layoutDirection.isRTL
    let crossBox = isHorizontal ? boxH : boxW
    let crossOffset: Float =
      if isHorizontal {
        switch vAlign {
        case .top, .firstTextBaseline: 0
        case .center: (crossBox - unionCross) * 0.5
        case .bottom, .lastTextBaseline: crossBox - unionCross
        }
      } else {
        switch hAlign {
        case .leading: 0
        case .center: (crossBox - unionCross) * 0.5
        case .trailing: crossBox - unionCross
        }
      }
    var cursor: Float = 0
    for item in items {
      let crossLogical = crossOffset + (item.crossRel - minCross)
      if isHorizontal {
        let physX = isRTL ? (boxW - cursor - item.size.x) : cursor
        driver.placeChild(
          item.id, x: physX, y: crossLogical, width: item.size.x, height: item.size.y
        )
        cursor += item.size.x + spacing
      } else {
        let physX = isRTL ? (boxW - crossLogical - item.size.x) : crossLogical
        driver.placeChild(
          item.id, x: physX, y: cursor, width: item.size.x, height: item.size.y
        )
        cursor += item.size.y + spacing
      }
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
