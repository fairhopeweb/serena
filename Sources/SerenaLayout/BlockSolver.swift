/// Shared box-sizing, leaf measurement, Block layout, and Absolute positioning helpers.

internal struct ResolvedBox: BitwiseCopyable, Sendable {
  internal var insetLeft: Float
  internal var insetRight: Float
  internal var insetTop: Float
  internal var insetBottom: Float
  internal var insetH: Float
  internal var insetV: Float
  internal var minW: Float?
  internal var maxW: Float?
  internal var minH: Float?
  internal var maxH: Float?
  internal var styleW: Float?
  internal var styleH: Float?
  internal var rawDefiniteW: Float?
  internal var rawDefiniteH: Float?
  internal var definiteW: Float?
  internal var definiteH: Float?
  internal var availInnerW: Float?
  internal var availInnerH: Float?
  internal var clampedByMinMax: Bool
  internal var aspectRatioApplied: Bool

  internal func clampWidth(_ value: Float) -> (Float, Bool) {
    Self.clampAxis(value, minVal: minW, maxVal: maxW)
  }

  internal func clampHeight(_ value: Float) -> (Float, Bool) {
    Self.clampAxis(value, minVal: minH, maxVal: maxH)
  }

  internal static func clampAxis(
    _ value: Float,
    minVal: Float?,
    maxVal: Float?
  ) -> (Float, Bool) {
    let nonNegative = LayoutSanitize.finiteNonNegative(value)
    var out = nonNegative
    if let maxVal, maxVal.isFinite {
      out = min(out, max(0, maxVal))
    }
    if let minVal, minVal.isFinite {
      out = max(out, max(0, minVal))
    }
    return (out, abs(out - nonNegative) > 1e-4)
  }
}

extension LayoutStore {
  internal static func validAspectRatio(_ style: CompactStyle) -> Float? {
    guard let ratio = style.aspectRatio, ratio.isFinite, ratio > 0 else {
      return nil
    }
    return ratio
  }

  internal static func resolveBox(
    style: CompactStyle,
    input: SolveInput,
    isContainer: Bool
  ) -> ResolvedBox {
    let padding = LayoutSanitize.finiteEdgesNonNegative(style.padding)
    let border = LayoutSanitize.finiteEdgesNonNegative(style.border)
    let insetLeft = padding.leading + border.leading
    let insetRight = padding.trailing + border.trailing
    let insetTop = padding.top + border.top
    let insetBottom = padding.bottom + border.bottom
    let insetH = insetLeft + insetRight
    let insetV = insetTop + insetBottom

    let minW = style.minWidth.resolve(against: input.parentInnerWidth)
    let maxW = style.maxWidth.resolve(against: input.parentInnerWidth)
    let minH = style.minHeight.resolve(against: input.parentInnerHeight)
    let maxH = style.maxHeight.resolve(against: input.parentInnerHeight)
    let styleW = style.width.resolve(against: input.parentInnerWidth)
    let styleH = style.height.resolve(against: input.parentInnerHeight)

    var rawW = input.knownWidth ?? styleW
    var rawH = input.knownHeight ?? styleH
    if rawW == nil && input.isRoot && isContainer, let availW = input.availableWidth {
      rawW = availW
    }

    var clamped = false
    var aspectApplied = false
    var defW: Float? = nil
    var defH: Float? = nil

    if let w = rawW {
      let (cw, didClamp) = ResolvedBox.clampAxis(w, minVal: minW, maxVal: maxW)
      defW = cw
      clamped = clamped || didClamp
    }
    if let h = rawH {
      let (ch, didClamp) = ResolvedBox.clampAxis(h, minVal: minH, maxVal: maxH)
      defH = ch
      clamped = clamped || didClamp
    }

    if let ratio = validAspectRatio(style) {
      if let w = defW, defH == nil {
        let derived = w / ratio
        rawH = derived
        let (ch, didClamp) = ResolvedBox.clampAxis(derived, minVal: minH, maxVal: maxH)
        defH = ch
        clamped = clamped || didClamp
        aspectApplied = true
      } else if let h = defH, defW == nil {
        let derived = h * ratio
        rawW = derived
        let (cw, didClamp) = ResolvedBox.clampAxis(derived, minVal: minW, maxVal: maxW)
        defW = cw
        clamped = clamped || didClamp
        aspectApplied = true
      }
    }

    let availInnerW = computeAvailableInner(
      definite: defW,
      available: input.availableWidth,
      minVal: minW,
      maxVal: maxW,
      inset: insetH
    )
    let availInnerH = computeAvailableInner(
      definite: defH,
      available: input.availableHeight,
      minVal: minH,
      maxVal: maxH,
      inset: insetV
    )

    return ResolvedBox(
      insetLeft: insetLeft,
      insetRight: insetRight,
      insetTop: insetTop,
      insetBottom: insetBottom,
      insetH: insetH,
      insetV: insetV,
      minW: minW,
      maxW: maxW,
      minH: minH,
      maxH: maxH,
      styleW: styleW,
      styleH: styleH,
      rawDefiniteW: rawW,
      rawDefiniteH: rawH,
      definiteW: defW,
      definiteH: defH,
      availInnerW: availInnerW,
      availInnerH: availInnerH,
      clampedByMinMax: clamped,
      aspectRatioApplied: aspectApplied
    )
  }

  private static func computeAvailableInner(
    definite: Float?,
    available: Float?,
    minVal: Float?,
    maxVal: Float?,
    inset: Float
  ) -> Float? {
    if let definite {
      return max(0, definite - inset)
    }
    if var bound = available {
      if let maxVal {
        bound = min(bound, maxVal)
      }
      if let minVal {
        bound = max(bound, minVal)
      }
      return max(0, bound - inset)
    }
    if let maxVal {
      return max(0, maxVal - inset)
    }
    return nil
  }

  internal func solveLeaf(
    _ nodeIdx: Int,
    input: SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    let style = slots[nodeIdx].style
    let box = Self.resolveBox(style: style, input: input, isContainer: false)

    if let w = box.definiteW, let h = box.definiteH {
      let intrinsic = SIMD2(box.rawDefiniteW ?? w, box.rawDefiniteH ?? h)
      return SolveResult(
        size: SIMD2(w, h),
        intrinsicSize: intrinsic,
        clampedByMinMax: box.clampedByMinMax,
        aspectRatioApplied: box.aspectRatioApplied,
        leafMeasured: false
      )
    }

    let nodeID = LayoutNodeID(rawValue: UInt32(nodeIdx))
    let measured = measureLeaf(nodeID, box.availInnerW, box.availInnerH)
    let intrinsicW = LayoutSanitize.finiteNonNegative(measured.x) + box.insetH
    let intrinsicH = LayoutSanitize.finiteNonNegative(measured.y) + box.insetV

    var rawW = box.definiteW ?? intrinsicW
    var rawH = box.definiteH ?? intrinsicH
    var aspectApplied = box.aspectRatioApplied

    if let ratio = Self.validAspectRatio(style), box.definiteW == nil && box.definiteH == nil {
      if rawW > 0 && rawH == 0 {
        rawH = rawW / ratio
        aspectApplied = true
      } else if rawH > 0 && rawW == 0 {
        rawW = rawH * ratio
        aspectApplied = true
      }
    }

    let (finalW, wClamped) = box.clampWidth(rawW)
    let (finalH, hClamped) = box.clampHeight(rawH)
    let reportedIntrinsic = SIMD2(
      box.definiteW == nil ? rawW : intrinsicW,
      box.definiteH == nil ? rawH : intrinsicH
    )
    return SolveResult(
      size: SIMD2(finalW, finalH),
      intrinsicSize: reportedIntrinsic,
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: aspectApplied,
      leafMeasured: true
    )
  }

  internal mutating func solveBlock(
    _ nodeIdx: Int,
    input: SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    let style = slots[nodeIdx].style
    let box = Self.resolveBox(style: style, input: input, isContainer: true)
    let childStart = Int(slots[nodeIdx].childStart)
    let childCount = Int(slots[nodeIdx].childCount)

    let parentInnerW = box.definiteW.map { max(0, $0 - box.insetH) }
    let parentInnerH = box.definiteH.map { max(0, $0 - box.insetV) }
    var cursorY = box.insetTop
    var maxChildW: Float = 0

    for offset in 0..<childCount {
      let childRaw = childArena[childStart + offset]
      guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
        continue
      }
      let childStyle = slots[childIdx].style
      if childStyle.display == .none {
        if input.runMode == .performLayout {
          collapseDisplayNone(childIdx)
        }
        continue
      }
      if childStyle.position == .absolute {
        continue
      }

      let margin = LayoutSanitize.finiteEdges(childStyle.margin)
      let mH = margin.horizontal
      let mV = margin.vertical
      var childKnownW: Float? = nil
      if childStyle.width == .auto, let availInnerW = box.availInnerW {
        let minCW = childStyle.minWidth.resolve(against: parentInnerW)
        let maxCW = childStyle.maxWidth.resolve(against: parentInnerW)
        let (stretchedW, _) = ResolvedBox.clampAxis(
          max(0, availInnerW - mH),
          minVal: minCW,
          maxVal: maxCW
        )
        childKnownW = stretchedW
      }

      let childInput = SolveInput(
        knownWidth: childKnownW,
        knownHeight: nil,
        availableWidth: box.availInnerW.map { max(0, $0 - mH) },
        availableHeight: box.availInnerH.map { max(0, $0 - mV) },
        parentInnerWidth: parentInnerW,
        parentInnerHeight: parentInnerH,
        runMode: input.runMode,
        isRoot: false
      )
      let childResult = solveNode(childIdx, input: childInput, measureLeaf: measureLeaf)

      if input.runMode == .performLayout {
        let rect = LayoutRect(
          x: box.insetLeft + margin.leading,
          y: cursorY + margin.top,
          width: childResult.size.x,
          height: childResult.size.y
        )
        slots[childIdx].layout = rect
        resetParentExplanation(childIdx, selfResult: childResult, rect: rect)
        explanations[childIdx].flags.insert(.blockItem)
      }

      cursorY += margin.top + childResult.size.y + margin.bottom
      maxChildW = max(maxChildW, margin.leading + childResult.size.x + margin.trailing)
    }

    let contentW = maxChildW + box.insetH
    let contentH = (cursorY - box.insetTop) + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? contentW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? contentH)
    let finalSize = SIMD2(finalW, finalH)

    if input.runMode == .performLayout {
      positionAbsoluteChildren(
        parentIdx: nodeIdx,
        parentStyle: style,
        parentSize: finalSize,
        measureLeaf: measureLeaf
      )
    }

    return SolveResult(
      size: finalSize,
      intrinsicSize: SIMD2(contentW, contentH),
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false
    )
  }

  /// Positions `position == .absolute` children relative to the parent's padding box.
  internal mutating func positionAbsoluteChildren(
    parentIdx: Int,
    parentStyle: CompactStyle,
    parentSize: SIMD2<Float>,
    measureLeaf: LeafMeasure
  ) {
    let parentBorder = LayoutSanitize.finiteEdgesNonNegative(parentStyle.border)
    let parentPadding = LayoutSanitize.finiteEdgesNonNegative(parentStyle.padding)
    let cbX = parentBorder.leading
    let cbY = parentBorder.top
    let cbW = max(0, parentSize.x - parentBorder.horizontal)
    let cbH = max(0, parentSize.y - parentBorder.vertical)
    let staticX = parentBorder.leading + parentPadding.leading
    let staticY = parentBorder.top + parentPadding.top

    let childStart = Int(slots[parentIdx].childStart)
    let childCount = Int(slots[parentIdx].childCount)

    for offset in 0..<childCount {
      let childRaw = childArena[childStart + offset]
      guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else {
        continue
      }
      let childStyle = slots[childIdx].style
      guard childStyle.display != .none && childStyle.position == .absolute else {
        continue
      }

      let left = childStyle.insets.left
      let right = childStyle.insets.right
      let top = childStyle.insets.top
      let bottom = childStyle.insets.bottom
      let margin = LayoutSanitize.finiteEdges(childStyle.margin)
      let mL = margin.leading
      let mR = margin.trailing
      let mT = margin.top
      let mB = margin.bottom

      let minW = childStyle.minWidth.resolve(against: cbW)
      let maxW = childStyle.maxWidth.resolve(against: cbW)
      let minH = childStyle.minHeight.resolve(against: cbH)
      let maxH = childStyle.maxHeight.resolve(against: cbH)
      let styleW = childStyle.width.resolve(against: cbW)
      let styleH = childStyle.height.resolve(against: cbH)

      var knownW: Float? = nil
      var clampedAbs = false
      if let styleW {
        let (cw, didClamp) = ResolvedBox.clampAxis(styleW, minVal: minW, maxVal: maxW)
        knownW = cw
        clampedAbs = clampedAbs || didClamp
      } else if let left, let right {
        let stretched = max(0, cbW - left - right - mL - mR)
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
        let stretched = max(0, cbH - top - bottom - mT - mB)
        let (ch, didClamp) = ResolvedBox.clampAxis(stretched, minVal: minH, maxVal: maxH)
        knownH = ch
        clampedAbs = clampedAbs || didClamp
      }

      let availW = max(0, cbW - (left ?? 0) - (right ?? 0) - mL - mR)
      let availH = max(0, cbH - (top ?? 0) - (bottom ?? 0) - mT - mB)
      let childInput = SolveInput(
        knownWidth: knownW,
        knownHeight: knownH,
        availableWidth: availW,
        availableHeight: availH,
        parentInnerWidth: cbW,
        parentInnerHeight: cbH,
        runMode: .performLayout,
        isRoot: false
      )
      let childResult = solveNode(childIdx, input: childInput, measureLeaf: measureLeaf)

      let x: Float
      if let left {
        x = cbX + left + mL
      } else if let right {
        x = cbX + cbW - right - mR - childResult.size.x
      } else {
        x = staticX + mL
      }

      let y: Float
      if let top {
        y = cbY + top + mT
      } else if let bottom {
        y = cbY + cbH - bottom - mB - childResult.size.y
      } else {
        y = staticY + mT
      }

      let rect = LayoutRect(x: x, y: y, width: childResult.size.x, height: childResult.size.y)
      slots[childIdx].layout = rect
      resetParentExplanation(childIdx, selfResult: childResult, rect: rect)
      explanations[childIdx].clampedByMinMax = explanations[childIdx].clampedByMinMax || clampedAbs
      explanations[childIdx].flags.insert(.absolutePositioned)
      if top != nil {
        explanations[childIdx].flags.insert(.insetTop)
      }
      if right != nil {
        explanations[childIdx].flags.insert(.insetRight)
      }
      if bottom != nil {
        explanations[childIdx].flags.insert(.insetBottom)
      }
      if left != nil {
        explanations[childIdx].flags.insert(.insetLeft)
      }
    }
  }
}
