/// Safe, zero-ARC, zero-allocation custom container driver for `DisplayMode.custom` nodes.
///
/// Temporarily assumes unique ownership of the live `LayoutStore` via a zero-allocation sentinel
/// swap so custom container callbacks (`CustomLayout`, `ViewThatFits`, declarative grids) measure
/// and place children directly against the live arena with full cache reuse and arbitrary nesting.

package struct CustomLayoutDriver: ~Copyable {
  internal var store: LayoutStore
  internal let containerIdx: Int
  internal let runMode: RunMode
  internal let contentOriginX: Float
  internal let contentOriginY: Float
  internal let parentInnerWidth: Float?
  internal let parentInnerHeight: Float?
  internal let layoutDir: LayoutDirection
  internal let measureLeaf: LeafMeasure
  internal let customContainer: CustomContainerSolver

  /// Number of direct children attached to the active custom container.
  package var childCount: Int {
    Int(store.slots[containerIdx].childCount)
  }

  /// Whether this invocation is performing final placement (`true`) or size probing (`false`).
  package var isPerformingLayout: Bool {
    runMode == .performLayout
  }

  /// Resolved `LayoutDirection` of the active custom container.
  package var layoutDirection: LayoutDirection {
    layoutDir
  }

  /// Returns the `LayoutNodeID` of the child at `index`, or `nil` if out of range.
  package func childID(at index: Int) -> LayoutNodeID? {
    let count = Int(store.slots[containerIdx].childCount)
    guard index >= 0 && index < count else {
      return nil
    }
    let start = Int(store.slots[containerIdx].childStart)
    return LayoutNodeID(rawValue: store.childArena[start + index])
  }

  /// Returns the `CompactStyle` of the child at `index`, or `nil` if out of range.
  package func childStyle(at index: Int) -> CompactStyle? {
    guard let id = childID(at: index) else {
      return nil
    }
    return store.style(of: id)
  }

  /// Returns the `CompactStyle` of `child`, or `nil` if `child` does not belong to this container.
  package func style(of child: LayoutNodeID) -> CompactStyle? {
    guard let idx = verifiedChildIndex(child) else {
      return nil
    }
    return store.slots[idx].style
  }

  /// Measures a direct child under `(availableWidth, availableHeight)` using the live cache.
  package mutating func measureChild(
    _ child: LayoutNodeID,
    availableWidth: AvailableSpace,
    availableHeight: AvailableSpace,
    knownWidth: Float? = nil,
    knownHeight: Float? = nil
  ) -> LeafMeasurement {
    guard let childIdx = verifiedChildIndex(child) else {
      return .zero
    }
    let childInput = SolveInput(
      knownWidth: knownWidth.flatMap { $0.isFinite ? max(0, $0) : nil },
      knownHeight: knownHeight.flatMap { $0.isFinite ? max(0, $0) : nil },
      availableWidth: availableWidth,
      availableHeight: availableHeight,
      parentInnerWidth: availableWidth.definiteValue ?? parentInnerWidth,
      parentInnerHeight: availableHeight.definiteValue ?? parentInnerHeight,
      runMode: .computeSize,
      isRoot: false
    )
    let result = store.solveNode(
      childIdx,
      input: childInput,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
    return LeafMeasurement(
      size: result.size,
      firstBaseline: result.firstBaseline,
      lastBaseline: result.lastBaseline
    )
  }

  /// Places a direct child at `(x, y, width, height)` inside the custom container's content box.
  ///
  /// Has no effect during size-only probes (`isPerformingLayout == false`) or for `display: .none`
  /// children. During final layout, solves the child's subtree at `(width, height)` with full
  /// `finalCache` reuse and stores its border-box-relative `LayoutRect`.
  package mutating func placeChild(
    _ child: LayoutNodeID,
    x: Float,
    y: Float,
    width: Float,
    height: Float
  ) {
    guard runMode == .performLayout, let childIdx = verifiedChildIndex(child) else {
      return
    }
    guard store.slots[childIdx].style.display != .none else {
      return
    }
    let safeX = LayoutSanitize.finiteOrZero(x)
    let safeY = LayoutSanitize.finiteOrZero(y)
    let safeW = LayoutSanitize.finiteNonNegative(width)
    let safeH = LayoutSanitize.finiteNonNegative(height)
    let childInput = SolveInput(
      knownWidth: safeW,
      knownHeight: safeH,
      availableWidth: .definite(safeW),
      availableHeight: .definite(safeH),
      parentInnerWidth: parentInnerWidth ?? safeW,
      parentInnerHeight: parentInnerHeight ?? safeH,
      runMode: .performLayout,
      isRoot: false
    )
    let childResult = store.solveNode(
      childIdx,
      input: childInput,
      measureLeaf: measureLeaf,
      customContainer: customContainer
    )
    let rect = LayoutRect(
      x: contentOriginX + safeX,
      y: contentOriginY + safeY,
      width: childResult.size.x,
      height: childResult.size.y
    )
    if !store.replayingExplanation {
      store.slots[childIdx].layout = rect
    }
    store.resetParentExplanation(childIdx, selfResult: childResult, rect: rect)
  }

  internal consuming func releaseStore() -> LayoutStore {
    store
  }

  private func verifiedChildIndex(_ child: LayoutNodeID) -> Int? {
    guard let childIdx = store.liveSlotIndex(child),
      store.slots[childIdx].parent == UInt32(containerIdx)
    else {
      return nil
    }
    return childIdx
  }
}

extension LayoutStore {
  internal mutating func solveCustomContainer(
    _ nodeIdx: Int,
    input: borrowing SolveInput,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> SolveResult {
    let style = slots[nodeIdx].style
    let box = Self.resolveBox(style: style, input: input, isContainer: true)
    guard let customContainer else {
      let (w, wc) = box.clampWidth(box.definiteW ?? box.insetH)
      let (h, hc) = box.clampHeight(box.definiteH ?? box.insetV)
      return SolveResult(
        size: SIMD2(w, h),
        intrinsicSize: SIMD2(box.insetH, box.insetV),
        clampedByMinMax: box.clampedByMinMax || wc || hc,
        aspectRatioApplied: box.aspectRatioApplied,
        leafMeasured: false
      )
    }

    if input.runMode == .performLayout {
      prepareCustomContainerChildren(nodeIdx)
    }

    let containerInnerW =
      box.definiteW.map { max(0, $0 - box.insetH) } ?? box.availInnerW.definiteValue
    let containerInnerH =
      box.definiteH.map { max(0, $0 - box.insetV) } ?? box.availInnerH.definiteValue
    let nodeID = LayoutNodeID(rawValue: UInt32(nodeIdx))
    let measured: LeafMeasurement = withoutActuallyEscaping(measureLeaf) { escapingLeaf in
      var moved = LayoutStore(emptySentinel: ())
      swap(&self, &moved)
      var driver = CustomLayoutDriver(
        store: moved,
        containerIdx: nodeIdx,
        runMode: input.runMode,
        contentOriginX: box.insetLeft,
        contentOriginY: box.insetTop,
        parentInnerWidth: containerInnerW,
        parentInnerHeight: containerInnerH,
        layoutDir: style.layoutDirection,
        measureLeaf: escapingLeaf,
        customContainer: customContainer
      )
      let result = customContainer(nodeID, box.availInnerW, box.availInnerH, &driver)
      self = driver.releaseStore()
      return result
    }

    let contentW = LayoutSanitize.finiteNonNegative(measured.size.x) + box.insetH
    let contentH = LayoutSanitize.finiteNonNegative(measured.size.y) + box.insetV
    let (finalW, wClamped) = box.clampWidth(box.definiteW ?? contentW)
    let (finalH, hClamped) = box.clampHeight(box.definiteH ?? contentH)
    let finalSize = SIMD2(finalW, finalH)

    if input.runMode == .performLayout {
      positionAbsoluteChildren(
        parentIdx: nodeIdx,
        parentSize: finalSize,
        measureLeaf: measureLeaf,
        customContainer: customContainer
      )
    }

    let firstB = measured.firstBaseline.flatMap { $0.isFinite ? (box.insetTop + $0) : nil }
    let lastB = (measured.lastBaseline ?? measured.firstBaseline).flatMap {
      $0.isFinite ? (box.insetTop + $0) : nil
    }
    return SolveResult(
      size: finalSize,
      intrinsicSize: SIMD2(contentW, contentH),
      clampedByMinMax: box.clampedByMinMax || wClamped || hClamped,
      aspectRatioApplied: box.aspectRatioApplied,
      leafMeasured: false,
      firstBaseline: firstB,
      lastBaseline: lastB
    )
  }

  /// Collapses direct `display: .none` children and clears non-absolute direct child rects before
  /// invoking the custom layout callback, preserving `finalCache` so placed children still hit.
  private mutating func prepareCustomContainerChildren(_ nodeIdx: Int) {
    let start = Int(slots[nodeIdx].childStart)
    let count = Int(slots[nodeIdx].childCount)
    for offset in 0..<count {
      let childRaw = childArena[start + offset]
      guard let childIdx = liveSlotIndex(LayoutNodeID(rawValue: childRaw)) else { continue }
      let cs = slots[childIdx].style
      if cs.display == .none {
        collapseDisplayNone(childIdx)
      } else if cs.position != .absolute {
        if !replayingExplanation {
          slots[childIdx].layout = .zero
        }
      }
    }
  }
}
