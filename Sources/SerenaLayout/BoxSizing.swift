/// Shared box-sizing, two-way CSS Sizing 4 `aspectRatio` clamp transfer, and leaf measurement.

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
  internal var availInnerW: AvailableSpace
  internal var availInnerH: AvailableSpace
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

  /// Combines explicit `[minVal, maxVal]` with a transferred constraint from the opposite axis via
  /// `aspectRatio`, preserving explicit bounds when explicit and transferred constraints conflict.
  internal static func mergeTransferredBounds(
    explicitMin: Float?,
    explicitMax: Float?,
    transferredMin: Float?,
    transferredMax: Float?
  ) -> (Float?, Float?) {
    var effMin = explicitMin
    var effMax = explicitMax
    if let tMin = transferredMin, tMin.isFinite {
      let safeMin = max(0, tMin)
      let bounded = explicitMax.map { min(safeMin, max(0, $0)) } ?? safeMin
      effMin = effMin.map { max($0, bounded) } ?? bounded
    }
    if let tMax = transferredMax, tMax.isFinite {
      let safeMax = max(0, tMax)
      let bounded = explicitMin.map { max(safeMax, max(0, $0)) } ?? safeMax
      effMax = effMax.map { min($0, bounded) } ?? bounded
    }
    return (effMin, effMax)
  }
}

extension LayoutSolver {
  internal static func validAspectRatio(_ style: borrowing CompactStyle) -> Float? {
    guard let ratio = style.aspectRatio, ratio.isFinite, ratio > 0 else {
      return nil
    }
    return ratio
  }

  internal static func resolveBox(
    style: borrowing CompactStyle,
    input: borrowing SolveInput,
    isContainer: Bool
  ) -> ResolvedBox {
    let padding = LayoutSanitize.finiteEdgesNonNegative(style.padding)
    let border = LayoutSanitize.finiteEdgesNonNegative(style.border)
    let isRTL = style.layoutDirection.isRTL
    let insetLeft =
      isRTL ? (padding.trailing + border.trailing) : (padding.leading + border.leading)
    let insetRight =
      isRTL ? (padding.leading + border.leading) : (padding.trailing + border.trailing)
    let insetTop = padding.top + border.top
    let insetBottom = padding.bottom + border.bottom
    let insetH = insetLeft + insetRight
    let insetV = insetTop + insetBottom

    var minW = style.minWidth.resolve(against: input.parentInnerWidth)
    var maxW = style.maxWidth.resolve(against: input.parentInnerWidth)
    var minH = style.minHeight.resolve(against: input.parentInnerHeight)
    var maxH = style.maxHeight.resolve(against: input.parentInnerHeight)
    let styleW = style.width.resolve(against: input.parentInnerWidth)
    let styleH = style.height.resolve(against: input.parentInnerHeight)

    let resolved = resolveDefiniteAxes(
      ratio: validAspectRatio(style),
      input: input,
      isContainer: isContainer,
      styleW: styleW,
      styleH: styleH,
      minW: &minW,
      maxW: &maxW,
      minH: &minH,
      maxH: &maxH
    )

    let availInnerW = computeAvailableInner(
      definite: resolved.defW, available: input.availableWidth,
      minVal: minW, maxVal: maxW, inset: insetH
    )
    let availInnerH = computeAvailableInner(
      definite: resolved.defH, available: input.availableHeight,
      minVal: minH, maxVal: maxH, inset: insetV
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
      rawDefiniteW: resolved.rawW,
      rawDefiniteH: resolved.rawH,
      definiteW: resolved.defW,
      definiteH: resolved.defH,
      availInnerW: availInnerW,
      availInnerH: availInnerH,
      clampedByMinMax: resolved.clamped,
      aspectRatioApplied: resolved.aspectApplied
    )
  }

  private static func resolveDefiniteAxes(
    ratio: Float?,
    input: borrowing SolveInput,
    isContainer: Bool,
    styleW: Float?,
    styleH: Float?,
    minW: inout Float?,
    maxW: inout Float?,
    minH: inout Float?,
    maxH: inout Float?
  ) -> (
    rawW: Float?, rawH: Float?, defW: Float?, defH: Float?, clamped: Bool, aspectApplied: Bool
  ) {
    var rawW = input.knownWidth ?? styleW
    var rawH = input.knownHeight ?? styleH
    if rawW == nil, isContainer, input.isRoot, let availW = input.availableWidth.definiteValue {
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

    if let ratio {
      applyTwoWayAspectRatio(
        ratio: ratio,
        minW: &minW,
        maxW: &maxW,
        minH: &minH,
        maxH: &maxH,
        rawW: &rawW,
        rawH: &rawH,
        defW: &defW,
        defH: &defH,
        clamped: &clamped,
        aspectApplied: &aspectApplied
      )
    }
    return (rawW, rawH, defW, defH, clamped, aspectApplied)
  }

  /// Applies CSS Sizing Level 4 two-way `aspectRatio` derivation and min/max clamp transfer.
  private static func applyTwoWayAspectRatio(
    ratio: Float,
    minW: inout Float?,
    maxW: inout Float?,
    minH: inout Float?,
    maxH: inout Float?,
    rawW: inout Float?,
    rawH: inout Float?,
    defW: inout Float?,
    defH: inout Float?,
    clamped: inout Bool,
    aspectApplied: inout Bool
  ) {
    if let w = defW, defH == nil {
      let rawDerived = w / ratio
      let derived = rawDerived.isFinite ? rawDerived : 0
      rawH = derived
      let (ch, didClampH) = ResolvedBox.clampAxis(derived, minVal: minH, maxVal: maxH)
      defH = ch
      clamped = clamped || didClampH
      aspectApplied = true
      if didClampH {
        let transferred = ch * ratio
        let safeTransferred = transferred.isFinite ? transferred : w
        let (cw, didClampW) = ResolvedBox.clampAxis(safeTransferred, minVal: minW, maxVal: maxW)
        defW = cw
        clamped = clamped || didClampW
      }
    } else if let h = defH, defW == nil {
      let rawDerived = h * ratio
      let derived = rawDerived.isFinite ? rawDerived : 0
      rawW = derived
      let (cw, didClampW) = ResolvedBox.clampAxis(derived, minVal: minW, maxVal: maxW)
      defW = cw
      clamped = clamped || didClampW
      aspectApplied = true
      if didClampW {
        let transferred = cw / ratio
        let safeTransferred = transferred.isFinite ? transferred : h
        let (ch, didClampH) = ResolvedBox.clampAxis(safeTransferred, minVal: minH, maxVal: maxH)
        defH = ch
        clamped = clamped || didClampH
      }
    } else if defW == nil && defH == nil {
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
  }

  private static func computeAvailableInner(
    definite: Float?,
    available: AvailableSpace,
    minVal: Float?,
    maxVal: Float?,
    inset: Float
  ) -> AvailableSpace {
    if let definite {
      return .definite(max(0, definite - inset))
    }
    switch available {
    case .definite(var bound):
      guard bound.isFinite else {
        return maxVal.map { .definite(max(0, $0 - inset)) } ?? .maxContent
      }
      bound = max(0, bound)
      if let maxVal { bound = min(bound, maxVal) }
      if let minVal { bound = max(bound, minVal) }
      return .definite(max(0, bound - inset))
    case .minContent:
      return .minContent
    case .maxContent:
      if let maxVal {
        return .definite(max(0, maxVal - inset))
      }
      return .maxContent
    }
  }

  internal mutating func solveLeaf(
    in arena: inout LayoutArena,
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure
  ) -> SolveResult {
    let box = Self.resolveBox(style: arena.slots[nodeIdx].style, input: input, isContainer: false)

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
    stats.leafMeasurements += 1
    let measured = measureLeaf(nodeID, box.availInnerW, box.availInnerH)
    let intrinsicW = LayoutSanitize.finiteNonNegative(measured.size.x) + box.insetH
    let intrinsicH = LayoutSanitize.finiteNonNegative(measured.size.y) + box.insetV

    var rawW = box.definiteW ?? intrinsicW
    var rawH = box.definiteH ?? intrinsicH
    var aspectApplied = box.aspectRatioApplied

    if let ratio = Self.validAspectRatio(arena.slots[nodeIdx].style),
      box.definiteW == nil && box.definiteH == nil
    {
      if rawW > 0 {
        rawH = rawW / ratio
        aspectApplied = true
      } else if rawH > 0 {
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
    let firstB = measured.firstBaseline.flatMap { $0.isFinite ? (box.insetTop + $0) : nil }
    let lastB = (measured.lastBaseline ?? measured.firstBaseline).flatMap {
      $0.isFinite ? (box.insetTop + $0) : nil
    }
    return SolveResult(
      size: SIMD2(finalW, finalH),
      intrinsicSize: reportedIntrinsic,
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: aspectApplied,
      leafMeasured: true,
      firstBaseline: firstB,
      lastBaseline: lastB
    )
  }
}
