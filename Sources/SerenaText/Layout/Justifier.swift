/// Policy parameters for `KnuthPlassJustifier` total-fit paragraph line breaking.
@frozen
package struct JustifyOptions: BitwiseCopyable, Sendable, Equatable {
  /// Maximum preferred space stretch as a fraction of the natural space width.
  package var stretchRatio: Double
  /// Maximum allowed space shrink as a fraction of the natural space width (`0...1`).
  package var shrinkRatio: Double
  /// Multiplier penalizing compressed lines relative to stretched lines.
  package var compressionPenalty: Double
  /// Extra stretch allowance (as a fraction of line width) during the emergency DP pass.
  package var emergencyStretch: Double
  /// Penalty added when consecutive lines differ by more than one fitness class.
  package var adjacentFitnessPenalty: Double
  /// Preferred minimum fill fraction for the paragraph's final line.
  package var lastLineTargetFill: Double
  /// Penalty for an underfilled widow final line.
  package var widowPenalty: Double
  /// When `true`, spaces stretch/shrink to meet `lineWidth` flush; when `false`, optimizes
  /// balanced ragged-right slack demerits across the paragraph.
  package var justify: Bool

  @inlinable
  package init(
    stretchRatio: Double = 0.6,
    shrinkRatio: Double = 0.25,
    compressionPenalty: Double = 2.0,
    emergencyStretch: Double = 0.25,
    adjacentFitnessPenalty: Double = 100.0,
    lastLineTargetFill: Double = 0.33,
    widowPenalty: Double = 300.0,
    justify: Bool = true
  ) {
    self.stretchRatio = (stretchRatio.isFinite && stretchRatio >= 0.0) ? stretchRatio : 0.6
    self.shrinkRatio = (shrinkRatio.isFinite && shrinkRatio >= 0.0) ? min(shrinkRatio, 1.0) : 0.25
    self.compressionPenalty =
      (compressionPenalty.isFinite && compressionPenalty >= 1.0) ? compressionPenalty : 2.0
    self.emergencyStretch =
      (emergencyStretch.isFinite && emergencyStretch >= 0.0) ? emergencyStretch : 0.25
    self.adjacentFitnessPenalty =
      (adjacentFitnessPenalty.isFinite && adjacentFitnessPenalty >= 0.0)
      ? adjacentFitnessPenalty : 100.0
    self.lastLineTargetFill =
      (lastLineTargetFill.isFinite && lastLineTargetFill >= 0.0)
      ? min(lastLineTargetFill, 1.0) : 0.33
    self.widowPenalty = (widowPenalty.isFinite && widowPenalty >= 0.0) ? widowPenalty : 300.0
    self.justify = justify
  }
}

/// Measured word box and trailing inter-word space width supplied to `KnuthPlassJustifier`.
@frozen
package struct JustifyWord: BitwiseCopyable, Sendable, Equatable {
  package var width: Double
  package var spaceAfter: Double
  package var characterCount: Int
  package var itemStart: Int
  package var itemEnd: Int

  @inlinable
  package init(
    width: Double,
    spaceAfter: Double,
    characterCount: Int = 1,
    itemStart: Int = 0,
    itemEnd: Int = 0
  ) {
    self.width = (width.isFinite && width >= 0.0) ? width : 0.0
    self.spaceAfter = (spaceAfter.isFinite && spaceAfter >= 0.0) ? spaceAfter : 0.0
    self.characterCount = max(characterCount, 0)
    self.itemStart = itemStart
    self.itemEnd = itemEnd
  }
}

/// One solved line produced by `KnuthPlassJustifier`.
@frozen
package struct JustifiedLine: BitwiseCopyable, Sendable, Equatable {
  package var wordStart: Int
  package var wordEnd: Int
  package var naturalWidth: Double
  package var targetWidth: Double
  package var extraWordSpacing: Double
  package var demerits: Double
  package var fitnessClass: UInt8
  package var isLastLine: Bool

  @inlinable
  package var wordCount: Int { max(wordEnd - wordStart, 0) }

  @inlinable
  package var gapCount: Int { max(wordEnd - wordStart - 1, 0) }

  @inlinable
  package var renderedWidth: Double {
    naturalWidth + extraWordSpacing * Double(gapCount)
  }
}

/// Complete paragraph break solution from `KnuthPlassJustifier`.
package struct JustifyResult: Sendable, Equatable {
  package var lines: [JustifiedLine]
  package var totalDemerits: Double
  package var usedFallback: Bool

  package init(lines: [JustifiedLine], totalDemerits: Double, usedFallback: Bool) {
    self.lines = lines
    self.totalDemerits = totalDemerits
    self.usedFallback = usedFallback
  }
}

/// Optimal total-fit Knuth-Plass paragraph line breaker minimizing raggedness and spacing demerits
/// across the whole paragraph, with an emergency pass and greedy fallback.
package enum KnuthPlassJustifier {
  private static let fitnessCount = 4

  /// Solves optimal line breaks for `words` within `lineWidth`.
  package static func solve(
    words: [JustifyWord],
    lineWidth: Double,
    options: JustifyOptions = JustifyOptions()
  ) -> JustifyResult {
    guard !words.isEmpty else {
      return JustifyResult(lines: [], totalDemerits: 0.0, usedFallback: false)
    }
    guard lineWidth.isFinite && lineWidth > 0.0 else {
      return greedySolve(words: words, lineWidth: max(lineWidth.isFinite ? lineWidth : 1.0, 1.0))
    }

    let sums = PrefixSums(words: words)
    for pass in 0..<2 {
      let emergency = pass == 1
      if let solved = runDP(
        sums: sums, lineWidth: lineWidth, options: options, emergency: emergency)
      {
        return solved
      }
    }
    return greedySolve(words: words, lineWidth: lineWidth)
  }

  /// First-fit greedy line breaker used both as baseline comparator and guaranteed fallback.
  package static func greedySolve(
    words: [JustifyWord],
    lineWidth: Double
  ) -> JustifyResult {
    guard !words.isEmpty else {
      return JustifyResult(lines: [], totalDemerits: 0.0, usedFallback: true)
    }
    let safeWidth = (lineWidth.isFinite && lineWidth > 0.0) ? lineWidth : 1.0
    let sums = PrefixSums(words: words)
    let n = words.count
    var lines: [JustifiedLine] = []
    var start = 0
    while start < n {
      var end = start + 1
      while end < n && sums.naturalWidth(start: start, end: end + 1) <= safeWidth {
        end += 1
      }
      let nat = sums.naturalWidth(start: start, end: end)
      let isLast = end == n
      let slack = max(safeWidth - nat, 0.0)
      let demerits = isLast ? 0.0 : (slack * slack)
      lines.append(
        JustifiedLine(
          wordStart: start,
          wordEnd: end,
          naturalWidth: nat,
          targetWidth: safeWidth,
          extraWordSpacing: 0.0,
          demerits: demerits,
          fitnessClass: 1,
          isLastLine: isLast
        )
      )
      start = end
    }
    let total = lines.reduce(0.0) { $0 + $1.demerits }
    return JustifyResult(lines: lines, totalDemerits: total, usedFallback: true)
  }

  /// Classic sum-of-squared-slack raggedness score over non-last lines (lower = more balanced).
  package static func raggednessScore(
    lines: [JustifiedLine],
    lineWidth: Double
  ) -> Double {
    guard lines.count > 1 && lineWidth.isFinite && lineWidth > 0.0 else { return 0.0 }
    var sum = 0.0
    for idx in 0..<(lines.count - 1) {
      let nat = lines[idx].naturalWidth
      let slack = nat.isFinite ? max(lineWidth - nat, 0.0) : 0.0
      sum += slack * slack
    }
    return sum
  }

  // MARK: - Dynamic Programming Core

  private struct PrefixSums {
    let wordWidths: [Double]
    let gapWidths: [Double]
    let count: Int

    init(words: [JustifyWord]) {
      self.count = words.count
      var wPrefix = [Double](repeating: 0.0, count: words.count + 1)
      var gPrefix = [Double](repeating: 0.0, count: words.count + 1)
      for i in 0..<words.count {
        let w = (words[i].width.isFinite && words[i].width >= 0.0) ? words[i].width : 0.0
        let g =
          (words[i].spaceAfter.isFinite && words[i].spaceAfter >= 0.0) ? words[i].spaceAfter : 0.0
        wPrefix[i + 1] = wPrefix[i] + w
        gPrefix[i + 1] = gPrefix[i] + g
      }
      self.wordWidths = wPrefix
      self.gapWidths = gPrefix
    }

    func naturalWidth(start: Int, end: Int) -> Double {
      let wordsSum = wordWidths[end] - wordWidths[start]
      let gapsSum = end - start > 1 ? (gapWidths[end - 1] - gapWidths[start]) : 0.0
      return wordsSum + gapsSum
    }

    func totalGapWidth(start: Int, end: Int) -> Double {
      end - start > 1 ? (gapWidths[end - 1] - gapWidths[start]) : 0.0
    }
  }

  private static func runDP(
    sums: PrefixSums,
    lineWidth: Double,
    options: JustifyOptions,
    emergency: Bool
  ) -> JustifyResult? {
    let n = sums.count
    let stateCount = (n + 1) * fitnessCount
    var costs = [Double](repeating: .infinity, count: stateCount)
    var prevSlot = [Int](repeating: -1, count: stateCount)
    costs[1] = 0.0  // Start at break 0 in "decent" fitness class 1.

    var activeBreaks: [Int] = [0]
    activeBreaks.reserveCapacity(n + 1)

    for end in 1...n {
      var anyReachable = false
      for idx in stride(from: activeBreaks.count - 1, through: 0, by: -1) {
        let start = activeBreaks[idx]
        let candidate = scoreLine(
          sums: sums, start: start, end: end,
          lineWidth: lineWidth, options: options, emergency: emergency
        )
        guard candidate.demerits.isFinite else {
          // If line overflows significantly beyond single word, earlier starts will also overflow.
          let nat = sums.naturalWidth(start: start, end: end)
          let maxShrink =
            options.justify ? sums.totalGapWidth(start: start, end: end) * options.shrinkRatio : 0.0
          if nat - maxShrink > lineWidth + 1.0 && end > start + 1 {
            break
          }
          continue
        }

        let targetSlot = end * fitnessCount + Int(candidate.fitnessClass)
        for prevFitness in 0..<fitnessCount {
          let srcSlot = start * fitnessCount + prevFitness
          let baseCost = costs[srcSlot]
          guard baseCost.isFinite else { continue }
          let jump = start > 0 && abs(prevFitness - Int(candidate.fitnessClass)) > 1
          let total = baseCost + candidate.demerits + (jump ? options.adjacentFitnessPenalty : 0.0)
          if total < costs[targetSlot] {
            costs[targetSlot] = total
            prevSlot[targetSlot] = srcSlot
            anyReachable = true
          }
        }
      }
      if anyReachable {
        activeBreaks.append(end)
      }
    }

    var bestTerminal = -1
    var bestCost = Double.infinity
    for f in 0..<fitnessCount {
      let slot = n * fitnessCount + f
      if costs[slot] < bestCost {
        bestCost = costs[slot]
        bestTerminal = slot
      }
    }
    guard bestTerminal >= 0 && bestCost.isFinite else { return nil }
    return reconstructLines(
      sums: sums,
      prevSlot: prevSlot,
      terminal: bestTerminal,
      bestCost: bestCost,
      lineWidth: lineWidth,
      options: options,
      emergency: emergency
    )
  }
}

extension KnuthPlassJustifier {
  private static func reconstructLines(
    sums: PrefixSums,
    prevSlot: [Int],
    terminal: Int,
    bestCost: Double,
    lineWidth: Double,
    options: JustifyOptions,
    emergency: Bool
  ) -> JustifyResult? {
    var lines: [JustifiedLine] = []
    var cursor = terminal
    while cursor >= fitnessCount {
      let src = prevSlot[cursor]
      guard src >= 0 else { return nil }
      let start = src / fitnessCount
      let end = cursor / fitnessCount
      var line = scoreLine(
        sums: sums, start: start, end: end,
        lineWidth: lineWidth, options: options, emergency: emergency
      )
      if start > 0 && abs((src % fitnessCount) - Int(line.fitnessClass)) > 1 {
        line.demerits += options.adjacentFitnessPenalty
      }
      lines.append(line)
      cursor = src
    }
    lines.reverse()
    return JustifyResult(lines: lines, totalDemerits: bestCost, usedFallback: false)
  }

  private static func scoreLine(
    sums: PrefixSums,
    start: Int,
    end: Int,
    lineWidth: Double,
    options: JustifyOptions,
    emergency: Bool
  ) -> JustifiedLine {
    let nat = sums.naturalWidth(start: start, end: end)
    let isLast = end == sums.count
    let gaps = end - start - 1
    let gapTotal = sums.totalGapWidth(start: start, end: end)

    if !options.justify {
      return scoreRaggedLine(
        start: start, end: end, natural: nat,
        lineWidth: lineWidth, isLast: isLast, options: options, emergency: emergency
      )
    }

    let delta = (isLast && nat <= lineWidth) ? 0.0 : (lineWidth - nat)
    let stretchCap = gapTotal * options.stretchRatio
    let shrinkCap = gapTotal * options.shrinkRatio
    let emergencyBonus = emergency ? (lineWidth * options.emergencyStretch) : 0.0

    if delta < -shrinkCap - 1e-6 {
      // Overfull: only allow in emergency when single word cannot be split further.
      let cost = (emergency && gaps == 0) ? (1e6 + delta * delta * 100.0) : Double.infinity
      return JustifiedLine(
        wordStart: start, wordEnd: end, naturalWidth: nat, targetWidth: lineWidth,
        extraWordSpacing: 0.0, demerits: cost, fitnessClass: 0, isLastLine: isLast
      )
    }

    if delta > 0.0 && gaps == 0 && !isLast {
      let cost = emergency ? (1e4 + 100.0 * cube(delta / max(lineWidth, 1.0))) : Double.infinity
      return JustifiedLine(
        wordStart: start, wordEnd: end, naturalWidth: nat, targetWidth: lineWidth,
        extraWordSpacing: 0.0, demerits: cost, fitnessClass: 3, isLastLine: isLast
      )
    }

    let capacity = delta >= 0.0 ? (stretchCap + emergencyBonus) : shrinkCap
    if !emergency && delta > stretchCap * 1.26 + 1e-6 {
      return JustifiedLine(
        wordStart: start, wordEnd: end, naturalWidth: nat, targetWidth: lineWidth,
        extraWordSpacing: 0.0, demerits: .infinity, fitnessClass: 3, isLastLine: isLast
      )
    }

    let ratio = capacity > 1e-6 ? (delta / capacity) : 0.0
    let absRatio = abs(ratio)
    var strain = 100.0 * cube(absRatio)
    if delta < 0.0 {
      strain *= options.compressionPenalty
    }
    let widow = widowCost(
      isLast: isLast, start: start, natural: nat, lineWidth: lineWidth, options: options
    )
    let extraSpacing = (isLast || gaps == 0) ? 0.0 : (delta / Double(gaps))
    let fitness: UInt8 =
      ratio < -0.5 ? 0 : (ratio <= 0.5 ? 1 : (ratio <= 1.0 ? 2 : 3))

    return JustifiedLine(
      wordStart: start,
      wordEnd: end,
      naturalWidth: nat,
      targetWidth: lineWidth,
      extraWordSpacing: extraSpacing,
      demerits: 1.0 + strain + widow,
      fitnessClass: fitness,
      isLastLine: isLast
    )
  }

  private static func scoreRaggedLine(
    start: Int,
    end: Int,
    natural: Double,
    lineWidth: Double,
    isLast: Bool,
    options: JustifyOptions,
    emergency: Bool
  ) -> JustifiedLine {
    let slack = lineWidth - natural
    if slack < -1e-6 {
      let allowSingle = (end - start == 1)
      let cost = (allowSingle || emergency) ? (1e6 + slack * slack * 100.0) : Double.infinity
      return JustifiedLine(
        wordStart: start, wordEnd: end, naturalWidth: natural, targetWidth: lineWidth,
        extraWordSpacing: 0.0, demerits: cost, fitnessClass: 0, isLastLine: isLast
      )
    }
    let normSlack = slack / max(lineWidth, 1.0)
    let strain = isLast ? 0.0 : (100.0 * cube(normSlack))
    let widow = widowCost(
      isLast: isLast, start: start, natural: natural, lineWidth: lineWidth, options: options
    )
    return JustifiedLine(
      wordStart: start,
      wordEnd: end,
      naturalWidth: natural,
      targetWidth: lineWidth,
      extraWordSpacing: 0.0,
      demerits: 1.0 + strain + widow,
      fitnessClass: 1,
      isLastLine: isLast
    )
  }

  private static func widowCost(
    isLast: Bool,
    start: Int,
    natural: Double,
    lineWidth: Double,
    options: JustifyOptions
  ) -> Double {
    guard isLast && start > 0 else { return 0.0 }
    let missing = max(options.lastLineTargetFill * lineWidth - natural, 0.0)
    guard missing > 0.0 else { return 0.0 }
    let ratio = missing / max(lineWidth, 1.0)
    return options.widowPenalty * ratio * ratio
  }

  @inline(__always)
  private static func cube(_ v: Double) -> Double {
    v * v * v
  }
}
