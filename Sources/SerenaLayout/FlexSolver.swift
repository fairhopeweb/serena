/// Pure-Swift Flexbox layout solver operating over `LayoutSolver`'s `UniqueArray` scratch stacks.

internal struct FlexItem: BitwiseCopyable, Sendable {
  internal static let flagFrozen: UInt16 = 1 << 0
  internal static let flagClamped: UInt16 = 1 << 1
  internal static let flagStretchedCross: UInt16 = 1 << 2
  internal static let flagLeafMeasured: UInt16 = 1 << 3
  internal static let flagAutoMainStart: UInt16 = 1 << 4
  internal static let flagAutoMainEnd: UInt16 = 1 << 5
  internal static let flagAutoCrossStart: UInt16 = 1 << 6
  internal static let flagAutoCrossEnd: UInt16 = 1 << 7
  internal static let flagNeedsAutoMinMain: UInt16 = 1 << 8
  internal static let flagPriorityAssigned: UInt16 = 1 << 9
  internal static let flagHasExplicitBasis: UInt16 = 1 << 10

  internal static let flagExcludesBaseline: UInt16 = 1 << 11
  internal var excludesBaseline: Bool { (flags & Self.flagExcludesBaseline) != 0 }

  internal var slotIndex: Int
  internal var flexGrow: Float
  internal var flexShrink: Float
  internal var layoutPriority: Float
  internal var marginMainStart: Float
  internal var marginMainEnd: Float
  internal var marginCrossStart: Float
  internal var marginCrossEnd: Float
  internal var minMain: Float
  internal var maxMain: Float
  internal var minCross: Float
  internal var maxCross: Float
  internal var styleMain: Float
  internal var styleCross: Float
  internal var flexBaseSize: Float
  internal var hypotheticalMain: Float
  internal var targetMain: Float
  internal var hypotheticalCross: Float
  internal var targetCross: Float
  internal var flexDelta: Float
  internal var lastViolation: Float
  internal var firstBaseline: Float
  internal var lastBaseline: Float
  internal var intrinsicW: Float
  internal var intrinsicH: Float
  internal var priorityMinMain: Float
  internal var priorityIdealMain: Float
  internal var effectiveAlign: AlignItems
  internal var lineIndex: UInt16
  internal var flags: UInt16

  internal var marginMain: Float { marginMainStart + marginMainEnd }
  internal var marginCross: Float { marginCrossStart + marginCrossEnd }

  internal var frozen: Bool {
    get { (flags & Self.flagFrozen) != 0 }
    set { setFlag(Self.flagFrozen, newValue) }
  }
  internal var clampedByMinMax: Bool {
    get { (flags & Self.flagClamped) != 0 }
    set { setFlag(Self.flagClamped, newValue) }
  }
  internal var stretchedCross: Bool {
    get { (flags & Self.flagStretchedCross) != 0 }
    set { setFlag(Self.flagStretchedCross, newValue) }
  }
  internal var leafMeasured: Bool {
    get { (flags & Self.flagLeafMeasured) != 0 }
    set { setFlag(Self.flagLeafMeasured, newValue) }
  }
  internal var autoMainStart: Bool { (flags & Self.flagAutoMainStart) != 0 }
  internal var autoMainEnd: Bool { (flags & Self.flagAutoMainEnd) != 0 }
  internal var autoCrossStart: Bool { (flags & Self.flagAutoCrossStart) != 0 }
  internal var autoCrossEnd: Bool { (flags & Self.flagAutoCrossEnd) != 0 }
  internal var needsAutoMinMain: Bool { (flags & Self.flagNeedsAutoMinMain) != 0 }
  internal var hasExplicitBasis: Bool { (flags & Self.flagHasExplicitBasis) != 0 }
  internal var priorityAssigned: Bool {
    get { (flags & Self.flagPriorityAssigned) != 0 }
    set { setFlag(Self.flagPriorityAssigned, newValue) }
  }

  private mutating func setFlag(_ mask: UInt16, _ value: Bool) {
    if value { flags |= mask } else { flags &= ~mask }
  }
}

internal struct FlexLine: BitwiseCopyable, Sendable {
  internal var itemOffset: Int
  internal var itemCount: Int
  internal var usedMain: Float
  internal var crossSize: Float
  internal var firstMaxAscent: Float
  internal var firstMaxDescent: Float
  internal var lastMaxAscent: Float
  internal var lastMaxDescent: Float
  internal var hasFirstBaselineItems: Bool
  internal var hasLastBaselineItems: Bool

  internal static func make(itemOffset: Int, itemCount: Int, usedMain: Float) -> FlexLine {
    FlexLine(
      itemOffset: itemOffset,
      itemCount: itemCount,
      usedMain: usedMain,
      crossSize: 0,
      firstMaxAscent: 0,
      firstMaxDescent: 0,
      lastMaxAscent: 0,
      lastMaxDescent: 0,
      hasFirstBaselineItems: false,
      hasLastBaselineItems: false
    )
  }
}

internal struct FlexAxisContext: BitwiseCopyable {
  internal var isRow: Bool
  internal var isReverse: Bool
  internal var isRTL: Bool
  internal var mainReversed: Bool
  internal var crossReversed: Bool
  internal var mainGap: Float
  internal var crossGap: Float
  internal var insetLeft: Float
  internal var insetRight: Float
  internal var insetTop: Float
  internal var insetBottom: Float
  internal var insetH: Float
  internal var insetV: Float
  internal var insetMain: Float
  internal var insetCross: Float
  internal var definiteInnerMain: Float?
  internal var definiteInnerCross: Float?
  internal var availInnerMain: AvailableSpace
  internal var availInnerCross: AvailableSpace
  internal var minInnerMain: Float?
  internal var maxInnerMain: Float?
  internal var wrap: FlexWrap
  internal var alignItems: AlignItems
  internal var alignContent: AlignContent
  internal var justifyContent: JustifyContent
}

extension LayoutSolver {
  internal mutating func solveFlex(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) -> SolveResult {
    let box = Self.resolveBox(style: arena.slots[nodeIdx].style, input: input, isContainer: true)
    let axis = Self.makeFlexAxisContext(style: arena.slots[nodeIdx].style, box: box)
    let itemBase = flexItemsScratch.count
    let lineBase = flexLinesScratch.count

    let itemCount = collectFlexItems(
      in: &arena,
      nodeIdx: nodeIdx, axis: axis, runMode: input.runMode,
      measureLeaf: measureLeaf, customContainer: customContainer
    )
    let lineCount = collectFlexLines(itemBase: itemBase, itemCount: itemCount, axis: axis)
    resolveFlexLinesMainSizes(
      in: &arena,
      lineBase: lineBase, lineCount: lineCount, itemBase: itemBase,
      axis: axis, measureLeaf: measureLeaf, customContainer: customContainer
    )
    resolveFlexLinesCrossSizes(
      in: &arena,
      lineBase: lineBase, lineCount: lineCount, itemBase: itemBase,
      axis: axis, measureLeaf: measureLeaf, customContainer: customContainer
    )

    let summary = summarizeFlexContainer(
      lineBase: lineBase, lineCount: lineCount, box: box, axis: axis
    )
    let (crossLeading, crossBetween) = finalizeFlexLineCrossSizes(
      in: &arena,
      lineBase: lineBase, lineCount: lineCount, itemBase: itemBase,
      axis: axis, finalInnerCross: summary.finalInnerCross
    )

    var baselines: (first: Float?, last: Float?)
    if input.runMode == .performLayout {
      baselines = positionFlexLines(
        in: &arena,
        lineBase: lineBase, lineCount: lineCount, itemBase: itemBase,
        axis: axis, finalSize: summary.finalSize, finalInnerMain: summary.finalInnerMain,
        crossLeading: crossLeading, crossBetween: crossBetween,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
      positionAbsoluteChildren(
        in: &arena,
        parentIdx: nodeIdx, parentSize: summary.finalSize,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
    } else {
      baselines = computeFlexProbeBaselines(
        lineBase: lineBase, lineCount: lineCount, itemBase: itemBase,
        axis: axis, finalSize: summary.finalSize, finalInnerMain: summary.finalInnerMain,
        crossLeading: crossLeading, crossBetween: crossBetween
      )
    }

    // A scrolling column reports its leading baseline at the top of its range and its
    // trailing baseline at the bottom. Keep sibling alignment independent of scroll position.
    if !axis.isRow, arena.slots[nodeIdx].style.overflowY == .scroll, let last = baselines.last {
      let overflow = max(0, summary.intrinsicSize.y - summary.finalSize.y)
      baselines.last = min(summary.finalSize.y, max(baselines.first ?? 0, last - overflow))
    }
    if lineCount > 0 { flexLinesScratch.removeLast(lineCount) }
    if itemCount > 0 { flexItemsScratch.removeLast(itemCount) }

    return SolveResult(
      size: summary.finalSize,
      intrinsicSize: summary.intrinsicSize,
      clampedByMinMax: summary.clamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false,
      firstBaseline: baselines.first,
      lastBaseline: baselines.last
    )
  }

  private func summarizeFlexContainer(
    lineBase: Int,
    lineCount: Int,
    box: borrowing ResolvedBox,
    axis: borrowing FlexAxisContext
  ) -> (
    finalSize: SIMD2<Float>, intrinsicSize: SIMD2<Float>,
    finalInnerMain: Float, finalInnerCross: Float, clamped: Bool
  ) {
    var contentMain: Float = 0
    var contentCross: Float = 0
    for l in 0..<lineCount {
      let line = flexLinesScratch[lineBase + l]
      contentMain = max(contentMain, line.usedMain)
      contentCross += line.crossSize
    }
    if lineCount > 1 {
      contentCross += axis.crossGap * Float(lineCount - 1)
    }
    let intrinsicW = (axis.isRow ? contentMain : contentCross) + box.insetH
    let intrinsicH = (axis.isRow ? contentCross : contentMain) + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? intrinsicW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? intrinsicH)
    let finalInnerMain = max(0, (axis.isRow ? finalW : finalH) - axis.insetMain)
    let finalInnerCross = max(0, (axis.isRow ? finalH : finalW) - axis.insetCross)
    return (
      SIMD2(finalW, finalH),
      SIMD2(intrinsicW, intrinsicH),
      finalInnerMain,
      finalInnerCross,
      box.clampedByMinMax || wClamped || hClamped
    )
  }

  private static func makeFlexAxisContext(
    style: borrowing CompactStyle,
    box: borrowing ResolvedBox
  ) -> FlexAxisContext {
    let isRow = style.direction.isRow
    let isReverse = style.direction.isReverse
    let isRTL = style.layoutDirection.isRTL
    let insetMain = isRow ? box.insetH : box.insetV
    let insetCross = isRow ? box.insetV : box.insetH
    let defMain = isRow ? box.definiteW : box.definiteH
    let defCross = isRow ? box.definiteH : box.definiteW
    let minMain = isRow ? box.minW : box.minH
    let maxMain = isRow ? box.maxW : box.maxH
    let isWrapReverse = style.wrap == .wrapReverse

    return FlexAxisContext(
      isRow: isRow,
      isReverse: isReverse,
      isRTL: isRTL,
      mainReversed: isRow ? (isRTL != isReverse) : isReverse,
      crossReversed: isRow ? isWrapReverse : (isRTL != isWrapReverse),
      mainGap: LayoutSanitize.finiteNonNegative(isRow ? style.columnGap : style.rowGap),
      crossGap: LayoutSanitize.finiteNonNegative(isRow ? style.rowGap : style.columnGap),
      insetLeft: box.insetLeft,
      insetRight: box.insetRight,
      insetTop: box.insetTop,
      insetBottom: box.insetBottom,
      insetH: box.insetH,
      insetV: box.insetV,
      insetMain: insetMain,
      insetCross: insetCross,
      definiteInnerMain: defMain.map { max(0, $0 - insetMain) },
      definiteInnerCross: defCross.map { max(0, $0 - insetCross) },
      availInnerMain: isRow ? box.availInnerW : box.availInnerH,
      availInnerCross: isRow ? box.availInnerH : box.availInnerW,
      minInnerMain: minMain.map { max(0, $0 - insetMain) },
      maxInnerMain: maxMain.map { max(0, $0 - insetMain) },
      wrap: style.wrap,
      alignItems: style.alignItems,
      alignContent: style.alignContent,
      justifyContent: style.justifyContent
    )
  }

  private mutating func collectFlexItems(
    in arena: inout LayoutArena,
    nodeIdx: Int,
    axis: borrowing FlexAxisContext,
    runMode: RunMode,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> Int {
    let childStart = Int(arena.slots[nodeIdx].childStart)
    let childCount = Int(arena.slots[nodeIdx].childCount)
    var collected = 0

    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain

    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      if arena.slots[childIdx].style.display == .none {
        if runMode == .performLayout { collapseDisplayNone(in: &arena, childIdx) }
        continue
      }
      if arena.slots[childIdx].style.position == .absolute { continue }

      if let probeInput = prepareFlexItemOrAppend(
        in: &arena,
        childIdx: childIdx, axis: axis, parentW: parentW, parentH: parentH
      ) {
        let measured = solveNode(
          in: &arena,
          childIdx, input: probeInput, measureLeaf: measureLeaf, customContainer: customContainer
        )
        finalizeProbedFlexItem(
          itemIdx: flexItemsScratch.count - 1, isRow: axis.isRow, measured: measured
        )
      }
      collected += 1
    }
    return collected
  }

  private mutating func collectFlexLines(
    itemBase: Int,
    itemCount: Int,
    axis: borrowing FlexAxisContext
  ) -> Int {
    guard itemCount > 0 else { return 0 }
    let noWrap = axis.wrap == .noWrap
    let isMax = axis.availInnerMain.isMaxContent
    if noWrap || isMax {
      flexLinesScratch.append(FlexLine.make(itemOffset: 0, itemCount: itemCount, usedMain: 0))
      return 1
    }

    let limit: Float =
      axis.availInnerMain.isMinContent ? 0 : (axis.availInnerMain.definiteValue ?? 0)
    var lineStart = 0
    var lineMain: Float = 0
    var lineCount = 0

    for i in 0..<itemCount {
      let itemOuter =
        flexItemsScratch[itemBase + i].hypotheticalMain + flexItemsScratch[itemBase + i].marginMain
      let gap = i > lineStart ? axis.mainGap : 0
      if i > lineStart && lineMain + gap + itemOuter > limit + 1e-4 {
        flexLinesScratch.append(
          FlexLine.make(itemOffset: lineStart, itemCount: i - lineStart, usedMain: lineMain)
        )
        lineCount += 1
        lineStart = i
        lineMain = itemOuter
      } else {
        lineMain += gap + itemOuter
      }
      flexItemsScratch[itemBase + i].lineIndex = UInt16(clamping: lineCount)
    }

    flexLinesScratch.append(
      FlexLine.make(itemOffset: lineStart, itemCount: itemCount - lineStart, usedMain: lineMain)
    )
    return lineCount + 1
  }
}
