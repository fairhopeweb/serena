/// Block layout and RTL/auto-margin-aware Absolute positioning solvers for `LayoutSolver`.

extension LayoutSolver {
  internal mutating func solveBlock(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) -> SolveResult {
    let box = Self.resolveBox(style: arena.slots[nodeIdx].style, input: input, isContainer: true)
    let childStart = Int(arena.slots[nodeIdx].childStart)
    let childCount = Int(arena.slots[nodeIdx].childCount)
    let isRTL = arena.slots[nodeIdx].style.layoutDirection.isRTL

    let parentInnerW = box.definiteW.map { max(0, $0 - box.insetH) }
    let parentInnerH = box.definiteH.map { max(0, $0 - box.insetV) }
    var cursorY = box.insetTop
    var maxChildW: Float = 0
    var firstBaseline: Float? = nil
    var lastBaseline: Float? = nil
    var needsHorizontalPass = isRTL

    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)),
        let prepared = prepareBlockChild(
          in: &arena,
          childIdx: childIdx, box: box, parentInnerW: parentInnerW, parentInnerH: parentInnerH,
          runMode: input.runMode, isRTL: isRTL
        )
      else { continue }

      if prepared.hasAutoH { needsHorizontalPass = true }
      let childResult = solveNode(
        in: &arena,
        childIdx, input: prepared.childInput, measureLeaf: measureLeaf,
        customContainer: customContainer
      )
      recordBlockChildLayout(
        in: &arena,
        childIdx: childIdx, childY: cursorY + prepared.mTop, mLeft: prepared.mLeft,
        insetLeft: box.insetLeft, runMode: input.runMode, childResult: childResult,
        firstBaseline: &firstBaseline, lastBaseline: &lastBaseline
      )
      cursorY += prepared.mTop + childResult.size.y + prepared.mBottom
      maxChildW = max(maxChildW, prepared.mLeft + childResult.size.x + prepared.mRight)
    }

    let contentW = maxChildW + box.insetH
    let contentH = (cursorY - box.insetTop) + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? contentW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? contentH)
    let finalSize = SIMD2(finalW, finalH)

    if input.runMode == .performLayout {
      if needsHorizontalPass {
        alignBlockChildrenHorizontally(
          in: &arena,
          childStart: childStart, childCount: childCount, box: box, finalW: finalW, isRTL: isRTL
        )
      }
      positionAbsoluteChildren(
        in: &arena,
        parentIdx: nodeIdx, parentSize: finalSize,
        measureLeaf: measureLeaf, customContainer: customContainer
      )
    }

    return SolveResult(
      size: finalSize,
      intrinsicSize: SIMD2(contentW, contentH),
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false,
      firstBaseline: firstBaseline,
      lastBaseline: lastBaseline
    )
  }

  private mutating func recordBlockChildLayout(
    in arena: inout LayoutArena,
    childIdx: Int,
    childY: Float,
    mLeft: Float,
    insetLeft: Float,
    runMode: RunMode,
    childResult: SolveResult,
    firstBaseline: inout Float?,
    lastBaseline: inout Float?
  ) {
    if firstBaseline == nil, let cb = childResult.firstBaseline {
      firstBaseline = childY + cb
    }
    if let cb = childResult.lastBaseline {
      lastBaseline = childY + cb
    }
    if runMode == .performLayout {
      let rect = LayoutRect(
        x: insetLeft + mLeft,
        y: childY,
        width: childResult.size.x,
        height: childResult.size.y
      )
      if !replayingExplanation {
        arena.slots[childIdx].layout = rect
      }
      if arena.recordExplanations {
        arena.resetParentExplanation(childIdx, selfResult: childResult, rect: rect)
        arena.explanations[childIdx].flags.insert(.blockItem)
      }
    }
  }

  private mutating func prepareBlockChild(
    in arena: inout LayoutArena,
    childIdx: Int,
    box: borrowing ResolvedBox,
    parentInnerW: Float?,
    parentInnerH: Float?,
    runMode: RunMode,
    isRTL: Bool
  ) -> (
    childInput: SolveInput, mLeft: Float, mRight: Float, mTop: Float, mBottom: Float,
    hasAutoH: Bool
  )? {
    let cs = arena.slots[childIdx].style
    if cs.display == .none {
      if runMode == .performLayout { collapseDisplayNone(in: &arena, childIdx) }
      return nil
    }
    if cs.position == .absolute { return nil }

    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: isRTL)
    let mH = pm.left + pm.right
    let mV = pm.top + pm.bottom
    var childKnownW: Float? = nil
    if cs.width == .auto, let availInnerW = box.availInnerW.definiteValue {
      let minCW = cs.minWidth.resolve(against: parentInnerW)
      let maxCW = cs.maxWidth.resolve(against: parentInnerW)
      childKnownW =
        ResolvedBox.clampAxis(
          max(0, availInnerW - mH), minVal: minCW, maxVal: maxCW
        ).0
    }
    let childInput = SolveInput(
      knownWidth: childKnownW,
      knownHeight: nil,
      availableWidth: box.availInnerW.subtracting(mH),
      availableHeight: box.availInnerH.subtracting(mV),
      parentInnerWidth: parentInnerW,
      parentInnerHeight: parentInnerH,
      runMode: runMode,
      isRoot: false
    )
    return (childInput, pm.left, pm.right, pm.top, pm.bottom, pm.autoLeft || pm.autoRight)
  }

  private mutating func alignBlockChildrenHorizontally(
    in arena: inout LayoutArena,
    childStart: Int,
    childCount: Int,
    box: borrowing ResolvedBox,
    finalW: Float,
    isRTL: Bool
  ) {
    let innerW = max(0, finalW - box.insetH)
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = arena.slots[childIdx].style
      guard cs.display != .none && cs.position != .absolute else { continue }
      let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: isRTL)
      let childW =
        replayingExplanation
        ? arena.explanations[childIdx].finalRect.width : arena.slots[childIdx].layout.width
      let freeX = max(0, innerW - childW - pm.left - pm.right)
      let x: Float
      if pm.autoLeft && pm.autoRight {
        x = box.insetLeft + pm.left + freeX * 0.5
      } else if pm.autoLeft {
        x = box.insetLeft + pm.left + freeX
      } else if pm.autoRight {
        x = box.insetLeft + pm.left
      } else if isRTL {
        x = finalW - box.insetRight - pm.right - childW
      } else {
        x = box.insetLeft + pm.left
      }
      if !replayingExplanation {
        arena.slots[childIdx].layout.x = x
      }
      if arena.recordExplanations {
        arena.explanations[childIdx].finalRect.x = x
      }
    }
  }
}

extension LayoutSolver {
  /// Positions `position == .absolute` children relative to the parent's padding box.
  internal mutating func positionAbsoluteChildren(
    in arena: inout LayoutArena,
    parentIdx: Int,
    parentSize: SIMD2<Float>,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver? = nil
  ) {
    let parentBorder = LayoutSanitize.finiteEdgesNonNegative(arena.slots[parentIdx].style.border)
    let parentPadding = LayoutSanitize.finiteEdgesNonNegative(arena.slots[parentIdx].style.padding)
    let isRTL = arena.slots[parentIdx].style.layoutDirection.isRTL
    let cbOrigin = SIMD2(isRTL ? parentBorder.trailing : parentBorder.leading, parentBorder.top)
    let cbSize = SIMD2(
      max(0, parentSize.x - parentBorder.horizontal),
      max(0, parentSize.y - parentBorder.vertical)
    )
    let padLeft = isRTL ? parentPadding.trailing : parentPadding.leading
    let padRight = isRTL ? parentPadding.leading : parentPadding.trailing
    let staticY = parentBorder.top + parentPadding.top

    let childStart = Int(arena.slots[parentIdx].childStart)
    let childCount = Int(arena.slots[parentIdx].childCount)
    for offset in 0..<childCount {
      let childRaw = arena.childArena[childStart + offset]
      guard let childIdx = arena.liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let display = arena.slots[childIdx].style.display
      guard display != .none && arena.slots[childIdx].style.position == .absolute else { continue }
      positionSingleAbsoluteChild(
        in: &arena,
        childIdx: childIdx,
        cbOrigin: cbOrigin,
        cbSize: cbSize,
        padLeft: padLeft,
        padRight: padRight,
        staticY: staticY,
        isRTL: isRTL,
        measureLeaf: measureLeaf,
        customContainer: customContainer
      )
    }
  }

  private mutating func positionSingleAbsoluteChild(
    in arena: inout LayoutArena,
    childIdx: Int,
    cbOrigin: SIMD2<Float>,
    cbSize: SIMD2<Float>,
    padLeft: Float,
    padRight: Float,
    staticY: Float,
    isRTL: Bool,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let setup = prepareAbsoluteChildInput(
      in: arena, childIdx: childIdx, cbSize: cbSize, isRTL: isRTL)
    let childResult = solveNode(
      in: &arena,
      childIdx, input: setup.input, measureLeaf: measureLeaf, customContainer: customContainer
    )
    let cs = arena.slots[childIdx].style
    let physLeft = isRTL ? cs.insets.right : cs.insets.left
    let physRight = isRTL ? cs.insets.left : cs.insets.right
    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: isRTL)

    let x = Self.resolveAbsoluteAxis(
      startInset: physLeft,
      endInset: physRight,
      cbStart: cbOrigin.x,
      cbLength: cbSize.x,
      childLength: childResult.size.x,
      marginStart: pm.left,
      marginEnd: pm.right,
      autoStart: pm.autoLeft,
      autoEnd: pm.autoRight,
      staticPos: isRTL
        ? (cbOrigin.x + cbSize.x - padRight - pm.right - childResult.size.x)
        : (cbOrigin.x + padLeft + pm.left),
      preferEndOverConstrained: isRTL
    )
    let y = Self.resolveAbsoluteAxis(
      startInset: cs.insets.top,
      endInset: cs.insets.bottom,
      cbStart: cbOrigin.y,
      cbLength: cbSize.y,
      childLength: childResult.size.y,
      marginStart: pm.top,
      marginEnd: pm.bottom,
      autoStart: cs.autoMargins.contains(.top),
      autoEnd: cs.autoMargins.contains(.bottom),
      staticPos: staticY + pm.top,
      preferEndOverConstrained: false
    )

    let rect = LayoutRect(x: x, y: y, width: childResult.size.x, height: childResult.size.y)
    if !replayingExplanation {
      arena.slots[childIdx].layout = rect
    }
    if arena.recordExplanations {
      arena.resetParentExplanation(childIdx, selfResult: childResult, rect: rect)
      arena.explanations[childIdx].clampedByMinMax =
        arena.explanations[childIdx].clampedByMinMax || setup.clampedAbs
      arena.explanations[childIdx].flags.insert(.absolutePositioned)
      if cs.insets.top != nil { arena.explanations[childIdx].flags.insert(.insetTop) }
      if cs.insets.right != nil { arena.explanations[childIdx].flags.insert(.insetRight) }
      if cs.insets.bottom != nil { arena.explanations[childIdx].flags.insert(.insetBottom) }
      if cs.insets.left != nil { arena.explanations[childIdx].flags.insert(.insetLeft) }
    }
  }

  private func prepareAbsoluteChildInput(
    in arena: borrowing LayoutArena,
    childIdx: Int,
    cbSize: SIMD2<Float>,
    isRTL: Bool
  ) -> (input: SolveInput, clampedAbs: Bool) {
    let cs = arena.slots[childIdx].style
    let physLeft = isRTL ? cs.insets.right : cs.insets.left
    let physRight = isRTL ? cs.insets.left : cs.insets.right
    let top = cs.insets.top
    let bottom = cs.insets.bottom
    let pm = LayoutSanitize.physicalMargins(cs.margin, auto: cs.autoMargins, isRTL: isRTL)

    let minW = cs.minWidth.resolve(against: cbSize.x)
    let maxW = cs.maxWidth.resolve(against: cbSize.x)
    let minH = cs.minHeight.resolve(against: cbSize.y)
    let maxH = cs.maxHeight.resolve(against: cbSize.y)
    let styleW = cs.width.resolve(against: cbSize.x)
    let styleH = cs.height.resolve(against: cbSize.y)

    var knownW: Float? = nil
    var clampedAbs = false
    if let styleW {
      let (cw, didClamp) = ResolvedBox.clampAxis(styleW, minVal: minW, maxVal: maxW)
      knownW = cw
      clampedAbs = clampedAbs || didClamp
    } else if let physLeft, let physRight {
      let stretched = max(0, cbSize.x - physLeft - physRight - pm.left - pm.right)
      let (cw, didClamp) = ResolvedBox.clampAxis(stretched, minVal: minW, maxVal: maxW)
      knownW = cw
      clampedAbs = clampedAbs || didClamp
    }

    var knownH: Float? = nil
    if let styleH {
      let (ch, didClamp) = ResolvedBox.clampAxis(styleH, minVal: minH, maxVal: maxH)
      knownH = ch
      clampedAbs = clampedAbs || didClamp
    } else if let top, let bottom {
      let stretched = max(0, cbSize.y - top - bottom - pm.top - pm.bottom)
      let (ch, didClamp) = ResolvedBox.clampAxis(stretched, minVal: minH, maxVal: maxH)
      knownH = ch
      clampedAbs = clampedAbs || didClamp
    }

    let availW = max(0, cbSize.x - (physLeft ?? 0) - (physRight ?? 0) - pm.left - pm.right)
    let availH = max(0, cbSize.y - (top ?? 0) - (bottom ?? 0) - pm.top - pm.bottom)
    let input = SolveInput(
      knownWidth: knownW,
      knownHeight: knownH,
      availableWidth: .definite(availW),
      availableHeight: .definite(availH),
      parentInnerWidth: cbSize.x,
      parentInnerHeight: cbSize.y,
      runMode: .performLayout,
      isRoot: false
    )
    return (input, clampedAbs)
  }

  private static func resolveAbsoluteAxis(
    startInset: Float?,
    endInset: Float?,
    cbStart: Float,
    cbLength: Float,
    childLength: Float,
    marginStart: Float,
    marginEnd: Float,
    autoStart: Bool,
    autoEnd: Bool,
    staticPos: Float,
    preferEndOverConstrained: Bool
  ) -> Float {
    if let startInset, let endInset {
      let free = max(0, cbLength - startInset - endInset - childLength - marginStart - marginEnd)
      if autoStart && autoEnd { return cbStart + startInset + marginStart + free * 0.5 }
      if autoStart { return cbStart + cbLength - endInset - marginEnd - childLength }
      if autoEnd { return cbStart + startInset + marginStart }
      return preferEndOverConstrained
        ? (cbStart + cbLength - endInset - marginEnd - childLength)
        : (cbStart + startInset + marginStart)
    }
    if let startInset { return cbStart + startInset + marginStart }
    if let endInset { return cbStart + cbLength - endInset - marginEnd - childLength }
    return staticPos
  }
}
