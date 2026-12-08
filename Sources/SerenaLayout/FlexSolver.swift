/// Pure-Swift Flexbox layout solver operating over `LayoutStore`'s `UniqueArray` scratch stacks.

internal struct FlexItem: BitwiseCopyable, Sendable {
  internal var slotIndex: Int
  internal var flexGrow: Float
  internal var flexShrink: Float
  internal var marginMainStart: Float
  internal var marginMainEnd: Float
  internal var marginCrossStart: Float
  internal var marginCrossEnd: Float
  internal var minMain: Float
  internal var maxMain: Float
  internal var minCross: Float
  internal var maxCross: Float
  internal var styleCross: Float
  internal var flexBaseSize: Float
  internal var hypotheticalMain: Float
  internal var targetMain: Float
  internal var hypotheticalCross: Float
  internal var targetCross: Float
  internal var flexDelta: Float
  internal var lastViolation: Float
  internal var effectiveAlign: AlignItems
  internal var frozen: Bool
  internal var clampedByMinMax: Bool
  internal var stretchedCross: Bool
  internal var leafMeasured: Bool
  internal var intrinsicW: Float
  internal var intrinsicH: Float
  internal var lineIndex: UInt16

  internal var marginMain: Float {
    marginMainStart + marginMainEnd
  }

  internal var marginCross: Float {
    marginCrossStart + marginCrossEnd
  }
}

internal struct FlexLine: BitwiseCopyable, Sendable {
  internal var itemOffset: Int
  internal var itemCount: Int
  internal var usedMain: Float
  internal var crossSize: Float
}

internal struct FlexAxisContext: BitwiseCopyable {
  internal var isRow: Bool
  internal var mainGap: Float
  internal var crossGap: Float
  internal var insetMainStart: Float
  internal var insetMainEnd: Float
  internal var insetCrossStart: Float
  internal var insetCrossEnd: Float
  internal var definiteInnerMain: Float?
  internal var definiteInnerCross: Float?
  internal var availInnerMain: Float?
  internal var availInnerCross: Float?
  internal var minInnerMain: Float?
  internal var maxInnerMain: Float?
  internal var wrap: FlexWrap
  internal var alignItems: AlignItems
  internal var justifyContent: JustifyContent

  internal var insetMain: Float { insetMainStart + insetMainEnd }
  internal var insetCross: Float { insetCrossStart + insetCrossEnd }
}

extension LayoutStore {
  internal mutating func solveFlex(
    _ nodeIdx: Int,
    input: SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    let style = slots[nodeIdx].style
    let box = Self.resolveBox(style: style, input: input, isContainer: true)
    let axis = Self.makeFlexAxisContext(style: style, box: box)

    let itemBase = flexItemsScratch.count
    let lineBase = flexLinesScratch.count

    let itemCount = collectFlexItems(
      nodeIdx: nodeIdx,
      axis: axis,
      runMode: input.runMode,
      measureLeaf: measureLeaf
    )

    let lineCount = collectFlexLines(itemBase: itemBase, itemCount: itemCount, axis: axis)
    resolveFlexLinesMainSizes(
      lineBase: lineBase,
      lineCount: lineCount,
      itemBase: itemBase,
      axis: axis
    )
    resolveFlexLinesCrossSizes(
      lineBase: lineBase,
      lineCount: lineCount,
      itemBase: itemBase,
      axis: axis,
      measureLeaf: measureLeaf
    )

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
    let finalSize = SIMD2(finalW, finalH)

    if input.runMode == .performLayout {
      let finalInnerMain = max(0, (axis.isRow ? finalW : finalH) - axis.insetMain)
      let finalInnerCross = max(0, (axis.isRow ? finalH : finalW) - axis.insetCross)
      if axis.wrap == .noWrap && lineCount == 1 {
        if abs(flexLinesScratch[lineBase].crossSize - finalInnerCross) > 1e-4 {
          flexLinesScratch[lineBase].crossSize = finalInnerCross
          stretchFlexLineItems(lineBase: lineBase, itemBase: itemBase)
        }
      }
      positionFlexLines(
        lineBase: lineBase,
        lineCount: lineCount,
        itemBase: itemBase,
        axis: axis,
        finalInnerMain: finalInnerMain,
        finalInnerW: max(0, finalW - box.insetH),
        finalInnerH: max(0, finalH - box.insetV),
        measureLeaf: measureLeaf
      )
      positionAbsoluteChildren(
        parentIdx: nodeIdx,
        parentStyle: style,
        parentSize: finalSize,
        measureLeaf: measureLeaf
      )
    }

    if lineCount > 0 {
      flexLinesScratch.removeLast(lineCount)
    }
    if itemCount > 0 {
      flexItemsScratch.removeLast(itemCount)
    }

    return SolveResult(
      size: finalSize,
      intrinsicSize: SIMD2(intrinsicW, intrinsicH),
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false
    )
  }

  private static func makeFlexAxisContext(
    style: CompactStyle,
    box: ResolvedBox
  ) -> FlexAxisContext {
    let isRow = style.direction == .row
    let insetMainStart = isRow ? box.insetLeft : box.insetTop
    let insetMainEnd = isRow ? box.insetRight : box.insetBottom
    let insetCrossStart = isRow ? box.insetTop : box.insetLeft
    let insetCrossEnd = isRow ? box.insetBottom : box.insetRight
    let insetMain = insetMainStart + insetMainEnd
    let insetCross = insetCrossStart + insetCrossEnd

    let defMain = isRow ? box.definiteW : box.definiteH
    let defCross = isRow ? box.definiteH : box.definiteW
    let minMain = isRow ? box.minW : box.minH
    let maxMain = isRow ? box.maxW : box.maxH

    return FlexAxisContext(
      isRow: isRow,
      mainGap: LayoutSanitize.finiteNonNegative(isRow ? style.columnGap : style.rowGap),
      crossGap: LayoutSanitize.finiteNonNegative(isRow ? style.rowGap : style.columnGap),
      insetMainStart: insetMainStart,
      insetMainEnd: insetMainEnd,
      insetCrossStart: insetCrossStart,
      insetCrossEnd: insetCrossEnd,
      definiteInnerMain: defMain.map { max(0, $0 - insetMain) },
      definiteInnerCross: defCross.map { max(0, $0 - insetCross) },
      availInnerMain: isRow ? box.availInnerW : box.availInnerH,
      availInnerCross: isRow ? box.availInnerH : box.availInnerW,
      minInnerMain: minMain.map { max(0, $0 - insetMain) },
      maxInnerMain: maxMain.map { max(0, $0 - insetMain) },
      wrap: style.wrap,
      alignItems: style.alignItems,
      justifyContent: style.justifyContent
    )
  }

  private mutating func collectFlexItems(
    nodeIdx: Int,
    axis: FlexAxisContext,
    runMode: RunMode,
    measureLeaf: LeafMeasure
  ) -> Int {
    let childStart = Int(slots[nodeIdx].childStart)
    let childCount = Int(slots[nodeIdx].childCount)
    var collected = 0

    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain

    for offset in 0..<childCount {
      let childRaw = childArena[childStart + offset]
      guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
        continue
      }
      let childStyle = slots[childIdx].style
      if childStyle.display == .none {
        if runMode == .performLayout {
          collapseDisplayNone(childIdx)
        }
        continue
      }
      if childStyle.position == .absolute {
        continue
      }

      let item = buildFlexItem(
        childIdx: childIdx,
        childStyle: childStyle,
        axis: axis,
        parentW: parentW,
        parentH: parentH,
        measureLeaf: measureLeaf
      )
      flexItemsScratch.append(item)
      collected += 1
    }
    return collected
  }

  private mutating func buildFlexItem(
    childIdx: Int,
    childStyle: CompactStyle,
    axis: FlexAxisContext,
    parentW: Float?,
    parentH: Float?,
    measureLeaf: LeafMeasure
  ) -> FlexItem {
    let isRow = axis.isRow
    let margin = LayoutSanitize.finiteEdges(childStyle.margin)
    let mMainStart = isRow ? margin.leading : margin.top
    let mMainEnd = isRow ? margin.trailing : margin.bottom
    let mCrossStart = isRow ? margin.top : margin.leading
    let mCrossEnd = isRow ? margin.bottom : margin.trailing
    let mMain = mMainStart + mMainEnd
    let mCross = mCrossStart + mCrossEnd

    let styleW = childStyle.width.resolve(against: parentW)
    let styleH = childStyle.height.resolve(against: parentH)
    let minW = childStyle.minWidth.resolve(against: parentW)
    let maxW = childStyle.maxWidth.resolve(against: parentW)
    let minH = childStyle.minHeight.resolve(against: parentH)
    let maxH = childStyle.maxHeight.resolve(against: parentH)

    let styleMain = isRow ? styleW : styleH
    let styleCross = isRow ? styleH : styleW
    let minMain = isRow ? minW : minH
    let maxMain = isRow ? maxW : maxH
    let minCross = isRow ? minH : minW
    let maxCross = isRow ? maxH : maxW

    let clampedStyleCross: Float? = styleCross.map {
      ResolvedBox.clampAxis($0, minVal: minCross, maxVal: maxCross).0
    }

    let effectiveAlign = childStyle.alignSelf ?? axis.alignItems
    let stretchedCrossForMeasure: Float?
    if effectiveAlign == .stretch,
      styleCross == nil,
      axis.wrap == .noWrap,
      let defCross = axis.definiteInnerCross
    {
      let (clamped, _) = ResolvedBox.clampAxis(
        max(0, defCross - mCross),
        minVal: minCross,
        maxVal: maxCross
      )
      stretchedCrossForMeasure = clamped
    } else {
      stretchedCrossForMeasure = nil
    }

    var leafMeasured = false
    var intrinsicW: Float = styleW ?? 0
    var intrinsicH: Float = styleH ?? 0
    let flexBase: Float
    if let styleMain {
      flexBase = styleMain
    } else if let ratio = Self.validAspectRatio(childStyle),
      let knownCross = clampedStyleCross ?? stretchedCrossForMeasure
    {
      flexBase = LayoutSanitize.finiteNonNegative(
        isRow ? (knownCross * ratio) : (knownCross / ratio))
    } else {
      let probeCross = clampedStyleCross ?? stretchedCrossForMeasure
      let probeAvailMain: Float? = axis.availInnerMain.map { max(0, $0 - mMain) }
      let probeAvailCross: Float? = axis.availInnerCross.map { max(0, $0 - mCross) }
      let probeInput = SolveInput(
        knownWidth: isRow ? nil : probeCross,
        knownHeight: isRow ? probeCross : nil,
        availableWidth: isRow ? probeAvailMain : probeAvailCross,
        availableHeight: isRow ? probeAvailCross : probeAvailMain,
        parentInnerWidth: parentW,
        parentInnerHeight: parentH,
        runMode: .computeSize,
        isRoot: false
      )
      let measured = solveNode(childIdx, input: probeInput, measureLeaf: measureLeaf)
      let rawIntrinsicMain = isRow ? measured.intrinsicSize.x : measured.intrinsicSize.y
      flexBase = LayoutSanitize.finiteNonNegative(rawIntrinsicMain)
      leafMeasured = measured.leafMeasured
      intrinsicW = measured.intrinsicSize.x
      intrinsicH = measured.intrinsicSize.y
    }

    let (hypoMain, clampedHypo) = ResolvedBox.clampAxis(flexBase, minVal: minMain, maxVal: maxMain)
    return FlexItem(
      slotIndex: childIdx,
      flexGrow: LayoutSanitize.finiteNonNegative(childStyle.flexGrow),
      flexShrink: LayoutSanitize.finiteNonNegative(childStyle.flexShrink),
      marginMainStart: mMainStart,
      marginMainEnd: mMainEnd,
      marginCrossStart: mCrossStart,
      marginCrossEnd: mCrossEnd,
      minMain: minMain ?? .nan,
      maxMain: maxMain ?? .nan,
      minCross: minCross ?? .nan,
      maxCross: maxCross ?? .nan,
      styleCross: styleCross ?? .nan,
      flexBaseSize: flexBase,
      hypotheticalMain: hypoMain,
      targetMain: hypoMain,
      hypotheticalCross: 0,
      targetCross: 0,
      flexDelta: 0,
      lastViolation: 0,
      effectiveAlign: effectiveAlign,
      frozen: false,
      clampedByMinMax: clampedHypo,
      stretchedCross: false,
      leafMeasured: leafMeasured,
      intrinsicW: intrinsicW,
      intrinsicH: intrinsicH,
      lineIndex: 0
    )
  }

  private mutating func collectFlexLines(
    itemBase: Int,
    itemCount: Int,
    axis: FlexAxisContext
  ) -> Int {
    guard itemCount > 0 else {
      return 0
    }
    if axis.wrap == .noWrap || axis.availInnerMain == nil {
      flexLinesScratch.append(
        FlexLine(itemOffset: 0, itemCount: itemCount, usedMain: 0, crossSize: 0)
      )
      return 1
    }

    let limit = axis.availInnerMain ?? Float.greatestFiniteMagnitude
    var lineStart = 0
    var lineMain: Float = 0
    var lineCount = 0

    for i in 0..<itemCount {
      let itemOuter =
        flexItemsScratch[itemBase + i].hypotheticalMain + flexItemsScratch[itemBase + i].marginMain
      let gap = i > lineStart ? axis.mainGap : 0
      if i > lineStart && lineMain + gap + itemOuter > limit + 1e-4 {
        flexLinesScratch.append(
          FlexLine(
            itemOffset: lineStart,
            itemCount: i - lineStart,
            usedMain: lineMain,
            crossSize: 0
          )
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
      FlexLine(
        itemOffset: lineStart,
        itemCount: itemCount - lineStart,
        usedMain: lineMain,
        crossSize: 0
      )
    )
    return lineCount + 1
  }
}
