/// Native two-pass SwiftUI `layoutPriority` main-axis distribution and CSS Flexbox §4.5 automatic
/// minimum size resolution for `LayoutSolver`.
///
/// Operates strictly over `flexItemsScratch` with zero heap allocations.

extension LayoutSolver {
  internal func lineHasDistinctPriorities(itemStart: Int, count: Int) -> Bool {
    guard count > 1 else { return false }
    let first = flexItemsScratch[itemStart].layoutPriority
    for i in 1..<count {
      if flexItemsScratch[itemStart + i].layoutPriority != first {
        return true
      }
    }
    return false
  }

  /// Lazily applies CSS Flexbox §4.5 automatic minimum size (`min-width: auto` /
  /// `min-height: auto`) to eligible items on a shrinking flex line while preserving any
  /// existing `minMain` (such as `aspectRatio`-transferred minimum bounds).
  internal mutating func applyAutoMinSizesForShrinkingLine(
    in arena: inout LayoutArena,
    itemStart: Int,
    count: Int,
    axis: borrowing FlexAxisContext,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain

    let isAlreadyMinContent = axis.availInnerMain.isMinContent
    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      guard item.needsAutoMinMain else { continue }

      let autoMin: Float
      if isAlreadyMinContent {
        autoMin = item.hypotheticalMain
      } else {
        let knownCross: Float? = item.styleCross.isNaN ? nil : item.styleCross
        let probeAvailCross = axis.availInnerCross.subtracting(item.marginCross)
        let probeInput = SolveInput(
          knownWidth: axis.isRow ? nil : knownCross,
          knownHeight: axis.isRow ? knownCross : nil,
          availableWidth: axis.isRow ? .minContent : probeAvailCross,
          availableHeight: axis.isRow ? probeAvailCross : .minContent,
          parentInnerWidth: parentW,
          parentInnerHeight: parentH,
          runMode: .computeSize,
          isRoot: false
        )
        let measured = solveNode(
          in: &arena,
          item.slotIndex, input: probeInput, measureLeaf: measureLeaf,
          customContainer: customContainer
        )
        let minContent = LayoutSanitize.finiteNonNegative(
          axis.isRow ? measured.size.x : measured.size.y)
        let maxM: Float? = item.maxMain.isNaN ? nil : item.maxMain
        var clampedAutoMin = min(item.flexBaseSize, minContent)
        if let maxM {
          clampedAutoMin = min(clampedAutoMin, max(0, maxM))
        }
        autoMin = clampedAutoMin
      }
      if autoMin > 0 {
        let existing = flexItemsScratch[idx].minMain
        let mergedMin = existing.isNaN ? autoMin : max(existing, autoMin)
        flexItemsScratch[idx].minMain = mergedMin
        if flexItemsScratch[idx].hypotheticalMain < mergedMin {
          flexItemsScratch[idx].hypotheticalMain = mergedMin
        }
      }
    }
  }

  /// Two-pass SwiftUI `HStack`/`VStack` `layoutPriority` allocator:
  /// 1. Probes each item's `[minMain, idealMain]` bounds (without over-expanding past `idealMain`).
  /// 2. Dynamically tracks `unallocated` budget and `remainingMinSum` across descending priority
  ///    groups, protecting intra-group minimums and avoiding priority inversions on overflow.
  /// 3. Distributes any remaining positive space exclusively among `flexGrow > 0` items.
  internal mutating func resolvePriorityFlexLine(
    in arena: inout LayoutArena,
    itemStart: Int,
    count: Int,
    availableMain: Float,
    gaps: Float,
    axis: borrowing FlexAxisContext,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) {
    let totalMargins = preparePriorityItems(
      in: &arena,
      itemStart: itemStart, count: count, axis: axis,
      measureLeaf: measureLeaf, customContainer: customContainer
    )

    var unallocated = max(0, availableMain - gaps - totalMargins)
    var remainingMinSum: Float = 0
    for i in 0..<count {
      remainingMinSum += flexItemsScratch[itemStart + i].priorityMinMain
    }

    var unassigned = count
    while unassigned > 0 {
      let group = nextPriorityGroup(itemStart: itemStart, count: count)
      var remainingInGroup = group.count
      var groupRemainingMin = group.minSum

      while remainingInGroup > 0 {
        let pickIdx = pickLeastFlexibleItem(
          itemStart: itemStart, count: count, priority: group.priority
        )
        let item = flexItemsScratch[pickIdx]
        remainingMinSum = max(0, remainingMinSum - item.priorityMinMain)
        groupRemainingMin = max(0, groupRemainingMin - item.priorityMinMain)
        let clampedIdeal = max(item.priorityMinMain, item.priorityIdealMain)

        let target: Float
        if unallocated >= item.priorityMinMain + remainingMinSum {
          let surplus = unallocated - item.priorityMinMain - remainingMinSum
          let share = item.priorityMinMain + surplus / Float(remainingInGroup)
          target = min(clampedIdeal, share)
        } else {
          let groupSurplus = max(0, unallocated - item.priorityMinMain - groupRemainingMin)
          let share = item.priorityMinMain + groupSurplus / Float(remainingInGroup)
          target = max(item.priorityMinMain, min(clampedIdeal, share))
        }

        flexItemsScratch[pickIdx].targetMain = target
        flexItemsScratch[pickIdx].priorityAssigned = true
        unallocated = max(0, unallocated - target)
        remainingInGroup -= 1
        unassigned -= 1
      }
    }

    if unallocated > 1e-4 {
      distributePriorityFlexGrow(itemStart: itemStart, count: count, remaining: unallocated)
    }

    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      flexItemsScratch[idx].flexDelta = item.targetMain - item.hypotheticalMain
    }
  }

  private func nextPriorityGroup(
    itemStart: Int,
    count: Int
  ) -> (priority: Float, count: Int, minSum: Float) {
    var highest = -Float.greatestFiniteMagnitude
    for i in 0..<count where !flexItemsScratch[itemStart + i].priorityAssigned {
      highest = max(highest, flexItemsScratch[itemStart + i].layoutPriority)
    }
    var groupCount = 0
    var groupMin: Float = 0
    for i in 0..<count {
      let item = flexItemsScratch[itemStart + i]
      if !item.priorityAssigned && item.layoutPriority == highest {
        groupCount += 1
        groupMin += item.priorityMinMain
      }
    }
    return (highest, groupCount, groupMin)
  }

  private mutating func preparePriorityItems(
    in arena: inout LayoutArena,
    itemStart: Int,
    count: Int,
    axis: borrowing FlexAxisContext,
    measureLeaf: LeafMeasure,
    customContainer: CustomContainerSolver?
  ) -> Float {
    let parentW = axis.isRow ? axis.definiteInnerMain : axis.definiteInnerCross
    let parentH = axis.isRow ? axis.definiteInnerCross : axis.definiteInnerMain
    var totalMargins: Float = 0

    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      totalMargins += item.marginMain
      let minM: Float? = item.minMain.isNaN ? nil : item.minMain
      let maxM: Float? = item.maxMain.isNaN ? nil : item.maxMain

      let ideal: Float
      if item.hasExplicitBasis || !item.styleMain.isNaN || item.flexBaseSize > 0 {
        ideal = ResolvedBox.clampAxis(item.flexBaseSize, minVal: minM, maxVal: maxM).0
      } else {
        let knownCross: Float? = item.styleCross.isNaN ? nil : item.styleCross
        let probeAvailCross = axis.availInnerCross.subtracting(item.marginCross)
        let probeInput = SolveInput(
          knownWidth: axis.isRow ? nil : knownCross,
          knownHeight: axis.isRow ? knownCross : nil,
          availableWidth: axis.isRow ? .maxContent : probeAvailCross,
          availableHeight: axis.isRow ? probeAvailCross : .maxContent,
          parentInnerWidth: parentW,
          parentInnerHeight: parentH,
          runMode: .computeSize,
          isRoot: false
        )
        let measured = solveNode(
          in: &arena,
          item.slotIndex, input: probeInput, measureLeaf: measureLeaf,
          customContainer: customContainer
        )
        let rawIdeal = axis.isRow ? measured.size.x : measured.size.y
        ideal = ResolvedBox.clampAxis(rawIdeal, minVal: minM, maxVal: maxM).0
      }

      let reservedMin: Float
      if let minM {
        reservedMin = max(0, minM)
      } else if (item.hasExplicitBasis || !item.styleMain.isNaN) && item.flexShrink == 0 {
        reservedMin = ideal
      } else {
        reservedMin = 0
      }

      flexItemsScratch[idx].priorityMinMain = min(reservedMin, ideal)
      flexItemsScratch[idx].priorityIdealMain = ideal
      flexItemsScratch[idx].priorityAssigned = false
    }
    return totalMargins
  }

  private func pickLeastFlexibleItem(itemStart: Int, count: Int, priority: Float) -> Int {
    var bestIdx = itemStart
    var bestFlex = Float.greatestFiniteMagnitude
    for i in 0..<count {
      let idx = itemStart + i
      let item = flexItemsScratch[idx]
      guard !item.priorityAssigned && item.layoutPriority == priority else {
        continue
      }
      let flexibility = max(0, item.priorityIdealMain - item.priorityMinMain)
      if flexibility < bestFlex {
        bestFlex = flexibility
        bestIdx = idx
      }
    }
    return bestIdx
  }

  private mutating func distributePriorityFlexGrow(
    itemStart: Int,
    count: Int,
    remaining: Float
  ) {
    var left = remaining
    var active = 0
    for i in 0..<count {
      let idx = itemStart + i
      let canGrow = flexItemsScratch[idx].flexGrow > 0
      flexItemsScratch[idx].frozen = !canGrow
      if canGrow { active += 1 }
    }
    var guardIter = 0
    while active > 0 && left > 1e-4 && guardIter <= count {
      guardIter += 1
      var sumGrow: Float = 0
      for i in 0..<count where !flexItemsScratch[itemStart + i].frozen {
        sumGrow += flexItemsScratch[itemStart + i].flexGrow
      }
      guard sumGrow > 0 else { break }
      var clampedAny = false
      var consumed: Float = 0
      for i in 0..<count {
        let idx = itemStart + i
        guard !flexItemsScratch[idx].frozen else { continue }
        let item = flexItemsScratch[idx]
        let extra = left * (item.flexGrow / sumGrow)
        let candidate = item.targetMain + extra
        let maxM: Float? = item.maxMain.isNaN ? nil : item.maxMain
        if let maxM, candidate > maxM + 1e-4 {
          let capped = max(item.targetMain, max(0, maxM))
          consumed += capped - item.targetMain
          flexItemsScratch[idx].targetMain = capped
          flexItemsScratch[idx].frozen = true
          flexItemsScratch[idx].clampedByMinMax = true
          active -= 1
          clampedAny = true
        }
      }
      if clampedAny {
        left = max(0, left - consumed)
        continue
      }
      for i in 0..<count {
        let idx = itemStart + i
        guard !flexItemsScratch[idx].frozen else { continue }
        let extra = left * (flexItemsScratch[idx].flexGrow / sumGrow)
        flexItemsScratch[idx].targetMain += extra
        flexItemsScratch[idx].frozen = true
      }
      break
    }
  }
}
