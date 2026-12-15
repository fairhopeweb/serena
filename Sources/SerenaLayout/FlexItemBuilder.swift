/// Flexbox item construction, margin resolution, two-way `aspectRatio` bound transfer, and
/// intrinsic base-size probe finalization.

private struct FlexResolvedItemDims {
  var styleW: Float?
  var styleH: Float?
  var styleMain: Float?
  var styleCross: Float?
  var minMain: Float?
  var maxMain: Float?
  var minCross: Float?
  var maxCross: Float?
  var basis: Float?
  var aspectRatio: Float?
}

extension LayoutSolver {
  /// Appends a `FlexItem` to `flexItemsScratch`. Returns a `SolveInput` if an intrinsic
  /// `.computeSize` probe is required to determine `flexBaseSize`, or `nil` when resolved directly.
  internal mutating func prepareFlexItemOrAppend(
    in arena: inout LayoutArena,
    childIdx: Int,
    axis: borrowing FlexAxisContext,
    parentW: Float?,
    parentH: Float?
  ) -> SolveInput? {
    let isRow = axis.isRow
    let cs = arena.slots[childIdx].style
    let margins = Self.resolveFlexItemMargins(childStyle: cs, axis: axis)
    let dims = Self.resolveFlexItemDims(
      cs: cs, isRow: isRow, parentW: parentW, parentH: parentH
    )
    let mCross = margins.crossStart + margins.crossEnd
    let defaultAlign = axis.alignItems
    let effectiveAlign = cs.alignSelf ?? defaultAlign
    let hasAutoCross = margins.autoCrossStart || margins.autoCrossEnd
    let knownCross = Self.resolveFlexKnownCross(
      dims: dims,
      effectiveAlign: effectiveAlign,
      hasAutoCross: hasAutoCross,
      mCross: mCross,
      axis: axis
    )

    var flexBase: Float = 0
    var needsProbe = false
    if let basis = dims.basis {
      flexBase = basis
    } else if let styleMain = dims.styleMain {
      flexBase = styleMain
    } else if let ratio = dims.aspectRatio, let knownCross {
      flexBase = LayoutSanitize.finiteNonNegative(
        isRow ? (knownCross * ratio) : (knownCross / ratio))
    } else {
      needsProbe = true
    }

    let (hypoMain, clampedHypo) = ResolvedBox.clampAxis(
      flexBase, minVal: dims.minMain, maxVal: dims.maxMain
    )
    let flexShrink = LayoutSanitize.finiteNonNegative(cs.flexShrink)
    let itemFlags = Self.buildFlexItemFlags(
      cs: cs, isRow: isRow, clampedHypo: !needsProbe && clampedHypo, flexShrink: flexShrink,
      hasExplicitBasis: dims.basis != nil,
      hasExplicitBasisOrMain: dims.styleMain != nil || dims.basis != nil,
      hasResolvedMinMain: dims.minMain != nil, margins: margins
    )
    flexItemsScratch.append(
      Self.makeFlexItem(
        childIdx: childIdx, cs: cs, dims: dims, margins: margins, flexShrink: flexShrink,
        flexBase: flexBase, hypoMain: hypoMain, effectiveAlign: effectiveAlign, flags: itemFlags
      )
    )

    guard needsProbe else { return nil }
    let probeAvailMain: AvailableSpace =
      axis.availInnerMain.isMinContent ? .minContent : .maxContent
    let probeAvailCross = axis.availInnerCross.subtracting(mCross)
    return SolveInput(
      knownWidth: isRow ? nil : knownCross,
      knownHeight: isRow ? knownCross : nil,
      availableWidth: isRow ? probeAvailMain : probeAvailCross,
      availableHeight: isRow ? probeAvailCross : probeAvailMain,
      parentInnerWidth: parentW,
      parentInnerHeight: parentH,
      runMode: .computeSize,
      isRoot: false
    )
  }

  private static func makeFlexItem(
    childIdx: Int,
    cs: borrowing CompactStyle,
    dims: FlexResolvedItemDims,
    margins: (
      mainStart: Float, mainEnd: Float, crossStart: Float, crossEnd: Float,
      autoMainStart: Bool, autoMainEnd: Bool, autoCrossStart: Bool, autoCrossEnd: Bool
    ),
    flexShrink: Float,
    flexBase: Float,
    hypoMain: Float,
    effectiveAlign: AlignItems,
    flags: UInt16
  ) -> FlexItem {
    FlexItem(
      slotIndex: childIdx,
      flexGrow: LayoutSanitize.finiteNonNegative(cs.flexGrow),
      flexShrink: flexShrink,
      layoutPriority: LayoutSanitize.finiteOrZero(cs.layoutPriority),
      marginMainStart: margins.mainStart,
      marginMainEnd: margins.mainEnd,
      marginCrossStart: margins.crossStart,
      marginCrossEnd: margins.crossEnd,
      minMain: dims.minMain ?? .nan,
      maxMain: dims.maxMain ?? .nan,
      minCross: dims.minCross ?? .nan,
      maxCross: dims.maxCross ?? .nan,
      styleMain: dims.styleMain ?? .nan,
      styleCross: dims.styleCross ?? .nan,
      flexBaseSize: flexBase,
      hypotheticalMain: hypoMain,
      targetMain: hypoMain,
      hypotheticalCross: 0,
      targetCross: 0,
      flexDelta: 0,
      lastViolation: 0,
      firstBaseline: .nan,
      lastBaseline: .nan,
      intrinsicW: dims.styleW ?? 0,
      intrinsicH: dims.styleH ?? 0,
      priorityMinMain: 0,
      priorityIdealMain: 0,
      effectiveAlign: effectiveAlign,
      lineIndex: 0,
      flags: flags
    )
  }

  internal mutating func finalizeProbedFlexItem(
    itemIdx: Int,
    isRow: Bool,
    measured: SolveResult
  ) {
    let flexBase = LayoutSanitize.finiteNonNegative(
      isRow ? measured.intrinsicSize.x : measured.intrinsicSize.y)
    let minM: Float? =
      flexItemsScratch[itemIdx].minMain.isNaN ? nil : flexItemsScratch[itemIdx].minMain
    let maxM: Float? =
      flexItemsScratch[itemIdx].maxMain.isNaN ? nil : flexItemsScratch[itemIdx].maxMain
    let (hypoMain, clampedHypo) = ResolvedBox.clampAxis(flexBase, minVal: minM, maxVal: maxM)
    flexItemsScratch[itemIdx].flexBaseSize = flexBase
    flexItemsScratch[itemIdx].hypotheticalMain = hypoMain
    flexItemsScratch[itemIdx].targetMain = hypoMain
    flexItemsScratch[itemIdx].clampedByMinMax = clampedHypo
    flexItemsScratch[itemIdx].leafMeasured = measured.leafMeasured
    flexItemsScratch[itemIdx].intrinsicW = measured.intrinsicSize.x
    flexItemsScratch[itemIdx].intrinsicH = measured.intrinsicSize.y
    flexItemsScratch[itemIdx].firstBaseline = measured.rawFirstBaseline
    flexItemsScratch[itemIdx].lastBaseline = measured.rawLastBaseline
  }

  private static func resolveFlexItemDims(
    cs: borrowing CompactStyle,
    isRow: Bool,
    parentW: Float?,
    parentH: Float?
  ) -> FlexResolvedItemDims {
    let styleW = cs.width.resolve(against: parentW)
    let styleH = cs.height.resolve(against: parentH)
    var minW = cs.minWidth.resolve(against: parentW)
    var maxW = cs.maxWidth.resolve(against: parentW)
    var minH = cs.minHeight.resolve(against: parentH)
    var maxH = cs.maxHeight.resolve(against: parentH)
    let aspectRatio = validAspectRatio(cs)

    if let ratio = aspectRatio, styleW == nil || styleH == nil {
      let oMinW = minW
      let oMaxW = maxW
      let oMinH = minH
      let oMaxH = maxH
      (minW, maxW) = ResolvedBox.mergeTransferredBounds(
        explicitMin: oMinW, explicitMax: oMaxW,
        transferredMin: oMinH.map { $0 * ratio }, transferredMax: oMaxH.map { $0 * ratio }
      )
      (minH, maxH) = ResolvedBox.mergeTransferredBounds(
        explicitMin: oMinH, explicitMax: oMaxH,
        transferredMin: oMinW.map { $0 / ratio }, transferredMax: oMaxW.map { $0 / ratio }
      )
    }

    let parentMain = isRow ? parentW : parentH
    return FlexResolvedItemDims(
      styleW: styleW,
      styleH: styleH,
      styleMain: isRow ? styleW : styleH,
      styleCross: isRow ? styleH : styleW,
      minMain: isRow ? minW : minH,
      maxMain: isRow ? maxW : maxH,
      minCross: isRow ? minH : minW,
      maxCross: isRow ? maxH : maxW,
      basis: cs.flexBasis.resolve(against: parentMain),
      aspectRatio: aspectRatio
    )
  }

  private static func resolveFlexKnownCross(
    dims: FlexResolvedItemDims,
    effectiveAlign: AlignItems,
    hasAutoCross: Bool,
    mCross: Float,
    axis: borrowing FlexAxisContext
  ) -> Float? {
    if let styleCross = dims.styleCross {
      return ResolvedBox.clampAxis(styleCross, minVal: dims.minCross, maxVal: dims.maxCross).0
    }
    if effectiveAlign == .stretch,
      !hasAutoCross,
      axis.wrap == .noWrap,
      let defCross = axis.definiteInnerCross
    {
      return ResolvedBox.clampAxis(
        max(0, defCross - mCross), minVal: dims.minCross, maxVal: dims.maxCross
      ).0
    }
    return nil
  }

  private static func buildFlexItemFlags(
    cs: borrowing CompactStyle,
    isRow: Bool,
    clampedHypo: Bool,
    flexShrink: Float,
    hasExplicitBasis: Bool,
    hasExplicitBasisOrMain: Bool,
    hasResolvedMinMain: Bool,
    margins: (
      mainStart: Float, mainEnd: Float, crossStart: Float, crossEnd: Float,
      autoMainStart: Bool, autoMainEnd: Bool, autoCrossStart: Bool, autoCrossEnd: Bool
    )
  ) -> UInt16 {
    let overflowMain = isRow ? cs.overflowX : cs.overflowY
    var itemFlags: UInt16 = 0
    if cs.excludesBaseline { itemFlags |= FlexItem.flagExcludesBaseline }
    if clampedHypo { itemFlags |= FlexItem.flagClamped }
    if hasExplicitBasis { itemFlags |= FlexItem.flagHasExplicitBasis }
    if margins.autoMainStart { itemFlags |= FlexItem.flagAutoMainStart }
    if margins.autoMainEnd { itemFlags |= FlexItem.flagAutoMainEnd }
    if margins.autoCrossStart { itemFlags |= FlexItem.flagAutoCrossStart }
    if margins.autoCrossEnd { itemFlags |= FlexItem.flagAutoCrossEnd }
    if !hasResolvedMinMain && overflowMain == .visible && flexShrink > 0
      && !hasExplicitBasisOrMain
    {
      itemFlags |= FlexItem.flagNeedsAutoMinMain
    }
    return itemFlags
  }

  private static func resolveFlexItemMargins(
    childStyle: borrowing CompactStyle,
    axis: borrowing FlexAxisContext
  ) -> (
    mainStart: Float, mainEnd: Float, crossStart: Float, crossEnd: Float,
    autoMainStart: Bool, autoMainEnd: Bool, autoCrossStart: Bool, autoCrossEnd: Bool
  ) {
    let m = LayoutSanitize.finiteEdges(childStyle.margin)
    let a = childStyle.autoMargins
    let lead = a.contains(.leading) ? 0 : m.leading
    let trail = a.contains(.trailing) ? 0 : m.trailing
    let top = a.contains(.top) ? 0 : m.top
    let bottom = a.contains(.bottom) ? 0 : m.bottom
    let aLead = a.contains(.leading)
    let aTrail = a.contains(.trailing)
    let aTop = a.contains(.top)
    let aBot = a.contains(.bottom)
    let isWrapRev = axis.wrap == .wrapReverse

    if axis.isRow {
      let mS = axis.isReverse ? trail : lead
      let mE = axis.isReverse ? lead : trail
      let aMS = axis.isReverse ? aTrail : aLead
      let aME = axis.isReverse ? aLead : aTrail
      let cS = isWrapRev ? bottom : top
      let cE = isWrapRev ? top : bottom
      let aCS = isWrapRev ? aBot : aTop
      let aCE = isWrapRev ? aTop : aBot
      return (mS, mE, cS, cE, aMS, aME, aCS, aCE)
    }
    let mS = axis.isReverse ? bottom : top
    let mE = axis.isReverse ? top : bottom
    let aMS = axis.isReverse ? aBot : aTop
    let aME = axis.isReverse ? aTop : aBot
    let cS = isWrapRev ? trail : lead
    let cE = isWrapRev ? lead : trail
    let aCS = isWrapRev ? aTrail : aLead
    let aCE = isWrapRev ? aLead : aTrail
    return (mS, mE, cS, cE, aMS, aME, aCS, aCE)
  }
}
