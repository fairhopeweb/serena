extension VP8TransformsAndPredict {
  private struct LoopFilterParams {
    let mbEdgeLimit: Int
    let subEdgeLimit: Int
    let interiorLimit: Int
    let hevThresh: Int
    let simple: Bool
  }

  /// Applies RFC 6386 §15 simple/normal deblocking loop filter to one macroblock.
  static func applyMacroblockLoopFilter(
    yPlane: inout [UInt8],
    uPlane: inout [UInt8],
    vPlane: inout [UInt8],
    yStride: Int,
    uvStride: Int,
    mbX: Int,
    mbY: Int,
    level: Int,
    sharpness: Int,
    simpleFilter: Bool,
    filterInner: Bool
  ) {
    guard level > 0 else { return }
    let interiorLimit = computeInteriorLimit(level: level, sharpness: sharpness)
    let params = LoopFilterParams(
      mbEdgeLimit: (level + 2) * 2 + interiorLimit,
      subEdgeLimit: level * 2 + interiorLimit,
      interiorLimit: interiorLimit,
      hevThresh: level >= 40 ? 2 : (level >= 15 ? 1 : 0),
      simple: simpleFilter
    )
    filterAxisEdges(
      yPlane: &yPlane, uPlane: &uPlane, vPlane: &vPlane,
      yStride: yStride, uvStride: uvStride,
      mbX: mbX, mbY: mbY, vertical: true, filterInner: filterInner, params: params
    )
    filterAxisEdges(
      yPlane: &yPlane, uPlane: &uPlane, vPlane: &vPlane,
      yStride: yStride, uvStride: uvStride,
      mbX: mbX, mbY: mbY, vertical: false, filterInner: filterInner, params: params
    )
  }

  private static func filterAxisEdges(
    yPlane: inout [UInt8],
    uPlane: inout [UInt8],
    vPlane: inout [UInt8],
    yStride: Int,
    uvStride: Int,
    mbX: Int,
    mbY: Int,
    vertical: Bool,
    filterInner: Bool,
    params: LoopFilterParams
  ) {
    let x0 = mbX * 16
    let y0 = mbY * 16
    let ux0 = mbX * 8
    let uy0 = mbY * 8
    let hasOuter = vertical ? (mbX > 0) : (mbY > 0)

    if hasOuter {
      filterEdge(
        plane: &yPlane, stride: yStride, startX: x0, startY: y0, count: 16,
        vertical: vertical, outer: true, params: params
      )
      if !params.simple {
        filterEdge(
          plane: &uPlane, stride: uvStride, startX: ux0, startY: uy0, count: 8,
          vertical: vertical, outer: true, params: params
        )
        filterEdge(
          plane: &vPlane, stride: uvStride, startX: ux0, startY: uy0, count: 8,
          vertical: vertical, outer: true, params: params
        )
      }
    }
    if filterInner {
      for sub in 1..<4 {
        let sx = vertical ? x0 + sub * 4 : x0
        let sy = vertical ? y0 : y0 + sub * 4
        filterEdge(
          plane: &yPlane, stride: yStride, startX: sx, startY: sy, count: 16,
          vertical: vertical, outer: false, params: params
        )
      }
      if !params.simple {
        let usx = vertical ? ux0 + 4 : ux0
        let usy = vertical ? uy0 : uy0 + 4
        filterEdge(
          plane: &uPlane, stride: uvStride, startX: usx, startY: usy, count: 8,
          vertical: vertical, outer: false, params: params
        )
        filterEdge(
          plane: &vPlane, stride: uvStride, startX: usx, startY: usy, count: 8,
          vertical: vertical, outer: false, params: params
        )
      }
    }
  }

  private static func computeInteriorLimit(level: Int, sharpness: Int) -> Int {
    var limit = level
    if sharpness > 0 {
      limit >>= sharpness > 4 ? 2 : 1
      let cap = 9 - sharpness
      if limit > cap { limit = cap }
    }
    return max(limit, 1)
  }

  private static func filterEdge(
    plane: inout [UInt8],
    stride: Int,
    startX: Int,
    startY: Int,
    count: Int,
    vertical: Bool,
    outer: Bool,
    params: LoopFilterParams
  ) {
    let step = vertical ? 1 : stride
    let lineStep = vertical ? stride : 1
    let edgeLimit = outer ? params.mbEdgeLimit : params.subEdgeLimit
    var base = startY * stride + startX
    for _ in 0..<count {
      let p1 = Int(plane[base - 2 * step])
      let p0 = Int(plane[base - step])
      let q0 = Int(plane[base])
      let q1 = Int(plane[base + step])
      if params.simple {
        if abs(p0 - q0) * 2 + (abs(p1 - q1) >> 1) <= edgeLimit {
          let w = clampS8(clampS8(p1 - q1) + 3 * (q0 - p0))
          let a1 = clampS8(w + 4) >> 3
          let a2 = clampS8(w + 3) >> 3
          plane[base - step] = clampU8(p0 + a2)
          plane[base] = clampU8(q0 - a1)
        }
      } else {
        filterNormalTap(
          plane: &plane, base: base, step: step, p1: p1, p0: p0, q0: q0, q1: q1,
          outer: outer, edgeLimit: edgeLimit, params: params
        )
      }
      base += lineStep
    }
  }

  private static func filterNormalTap(
    plane: inout [UInt8],
    base: Int,
    step: Int,
    p1: Int,
    p0: Int,
    q0: Int,
    q1: Int,
    outer: Bool,
    edgeLimit: Int,
    params: LoopFilterParams
  ) {
    let p3 = Int(plane[base - 4 * step])
    let p2 = Int(plane[base - 3 * step])
    let q2 = Int(plane[base + 2 * step])
    let q3 = Int(plane[base + 3 * step])
    let il = params.interiorLimit
    let mask =
      abs(p0 - q0) * 2 + (abs(p1 - q1) >> 1) <= edgeLimit
      && abs(p3 - p2) <= il && abs(p2 - p1) <= il && abs(p1 - p0) <= il
      && abs(q3 - q2) <= il && abs(q2 - q1) <= il && abs(q1 - q0) <= il
    guard mask else { return }
    let hev = abs(p1 - p0) > params.hevThresh || abs(q1 - q0) > params.hevThresh
    if outer && !hev {
      let w = clampS8(clampS8(p1 - q1) + 3 * (q0 - p0))
      let a1 = (27 * w + 63) >> 7
      let a2 = (18 * w + 63) >> 7
      let a3 = (9 * w + 63) >> 7
      plane[base - 3 * step] = clampU8(p2 + a3)
      plane[base - 2 * step] = clampU8(p1 + a2)
      plane[base - step] = clampU8(p0 + a1)
      plane[base] = clampU8(q0 - a1)
      plane[base + step] = clampU8(q1 - a2)
      plane[base + 2 * step] = clampU8(q2 - a3)
    } else {
      let f = clampS8((!hev ? clampS8(p1 - q1) : 0) + 3 * (q0 - p0))
      let a1 = clampS8(f + 4) >> 3
      let a2 = clampS8(f + 3) >> 3
      plane[base - step] = clampU8(p0 + a2)
      plane[base] = clampU8(q0 - a1)
      if !hev {
        let a3 = (a1 + 1) >> 1
        plane[base - 2 * step] = clampU8(p1 + a3)
        plane[base + step] = clampU8(q1 - a3)
      }
    }
  }

  @inline(__always)
  private static func clampS8(_ v: Int) -> Int {
    if v < -128 { return -128 }
    if v > 127 { return 127 }
    return v
  }
}
