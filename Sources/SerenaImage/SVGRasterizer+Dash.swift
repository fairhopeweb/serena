import SerenaRender

extension SVGRasterizer {
  private static let maxDashEntries = 1_024
  private static let minDashEpsilon: Double = 1e-4

  internal static func parseDashArray(_ text: String) -> [Float] {
    let trimmed = text.trimmingASCIIWhitespace().lowercased()
    if trimmed.isEmpty || trimmed == "none" { return [] }
    let raw = Array(
      parseNumberList(trimmed).filter { $0.isFinite && $0 >= 0.0 }.prefix(maxDashEntries))
    guard !raw.isEmpty else { return [] }
    let total = raw.reduce(0.0) { $0 + Double($1) }
    guard total.isFinite && total > minDashEpsilon,
      raw.contains(where: { Double($0) > minDashEpsilon })
    else {
      return []
    }
    return (raw.count % 2 == 1) ? (raw + raw) : raw
  }

  /// Splits stroke `subpaths` into dashed open segments according to SVG `stroke-dasharray` and
  /// `stroke-dashoffset` (already scaled into pixel space).
  internal static func dashSubpaths(
    _ subpaths: [([SIMD2<Float>], Bool)],
    dashArray: [Float],
    dashOffset: Float
  ) -> [([SIMD2<Float>], Bool)] {
    guard !dashArray.isEmpty else { return subpaths }
    let clean = dashArray.prefix(maxDashEntries).map { ($0.isFinite && $0 >= 0.0) ? $0 : 0.0 }
    let pattern = (clean.count % 2 == 1) ? (clean + clean) : Array(clean)
    let patternLen = pattern.reduce(0.0) { $0 + Double($1) }
    guard patternLen.isFinite && patternLen > minDashEpsilon,
      pattern.contains(where: { Double($0) > minDashEpsilon })
    else {
      return subpaths
    }

    let rawOff = dashOffset.isFinite ? Double(dashOffset) : 0.0
    var normOff = rawOff.truncatingRemainder(dividingBy: patternLen)
    if normOff < 0.0 { normOff += patternLen }
    if !normOff.isFinite || normOff < 0.0 || normOff >= patternLen {
      normOff = 0.0
    }

    var output: [([SIMD2<Float>], Bool)] = []
    var totalIterations = 0
    let maxIterations = maxPathSegments * 4
    for (points, closed) in subpaths {
      guard points.count >= 2 else { continue }
      dashSingleSubpath(
        points: points,
        closed: closed,
        pattern: pattern,
        startOffset: normOff,
        totalIterations: &totalIterations,
        maxIterations: maxIterations,
        into: &output
      )
      if output.count >= maxPathSegments || totalIterations >= maxIterations { break }
    }
    return output
  }

  private static func dashSingleSubpath(
    points: [SIMD2<Float>],
    closed: Bool,
    pattern: [Float],
    startOffset: Double,
    totalIterations: inout Int,
    maxIterations: Int,
    into output: inout [([SIMD2<Float>], Bool)]
  ) {
    var patIdx = 0
    var rem = startOffset
    var walkSteps = 0
    while walkSteps < pattern.count && rem >= Double(pattern[patIdx]) {
      rem -= Double(pattern[patIdx])
      patIdx = (patIdx + 1) % pattern.count
      walkSteps += 1
    }
    var dashRemaining = max(Double(pattern[patIdx]) - rem, 0.0)
    var drawing = (patIdx % 2 == 0)

    var currentRun: [SIMD2<Float>] = drawing ? [points[0]] : []
    let segCount = closed ? points.count : (points.count - 1)
    for segIdx in 0..<segCount {
      var a = points[segIdx]
      let b = points[(segIdx + 1) % points.count]
      var segVec = b - a
      var segLen = Double((segVec.x * segVec.x + segVec.y * segVec.y).squareRoot())
      guard segLen.isFinite && segLen > 1e-5 else { continue }

      while segLen > 1e-5 && output.count < maxPathSegments && totalIterations < maxIterations {
        totalIterations += 1
        if dashRemaining <= 1e-5 {
          patIdx = (patIdx + 1) % pattern.count
          dashRemaining = Double(pattern[patIdx])
          let nextDrawing = (patIdx % 2 == 0)
          if drawing && !nextDrawing && currentRun.count >= 2 {
            output.append((currentRun, false))
            currentRun.removeAll(keepingCapacity: true)
          } else if !drawing && nextDrawing {
            currentRun = [a]
          }
          drawing = nextDrawing
          continue
        }
        if segLen <= dashRemaining {
          if drawing { currentRun.append(b) }
          dashRemaining -= segLen
          segLen = 0.0
        } else {
          let frac = Float(dashRemaining / segLen)
          let mid = a + segVec * frac
          if drawing {
            currentRun.append(mid)
            if currentRun.count >= 2 {
              output.append((currentRun, false))
            }
            currentRun.removeAll(keepingCapacity: true)
          }
          let nextVec = b - mid
          let nextLen = Double((nextVec.x * nextVec.x + nextVec.y * nextVec.y).squareRoot())
          if !nextLen.isFinite || !(nextLen < segLen) {
            break
          }
          a = mid
          segVec = nextVec
          segLen = nextLen
          patIdx = (patIdx + 1) % pattern.count
          dashRemaining = Double(pattern[patIdx])
          drawing = (patIdx % 2 == 0)
          if drawing { currentRun = [a] }
        }
      }
      if output.count >= maxPathSegments || totalIterations >= maxIterations { break }
    }
    if drawing && currentRun.count >= 2 {
      output.append((currentRun, false))
    }
  }
}
