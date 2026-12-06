extension SVGRasterizer {
  private static let circleKappa: Float = 0.55228475

  internal static func buildRectSubpaths(
    attributes: [String: String],
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    let x = attributes["x"].flatMap(parseLength) ?? 0
    let y = attributes["y"].flatMap(parseLength) ?? 0
    guard let w = attributes["width"].flatMap(parseLength),
      let h = attributes["height"].flatMap(parseLength),
      w > 0 && h > 0 && x.isFinite && y.isFinite && w.isFinite && h.isFinite
    else { return [] }

    var rx = attributes["rx"].flatMap(parseLength) ?? -1
    var ry = attributes["ry"].flatMap(parseLength) ?? -1
    if rx < 0 && ry < 0 {
      rx = 0
      ry = 0
    } else if rx < 0 {
      rx = ry
    } else if ry < 0 {
      ry = rx
    }
    rx = min(max(rx, 0), w * 0.5)
    ry = min(max(ry, 0), h * 0.5)

    if rx <= 0 || ry <= 0 {
      let pts = [
        transform.apply(SIMD2(x, y)),
        transform.apply(SIMD2(x + w, y)),
        transform.apply(SIMD2(x + w, y + h)),
        transform.apply(SIMD2(x, y + h)),
      ]
      return [(pts, true)]
    }
    return try buildRoundedRect(x: x, y: y, w: w, h: h, rx: rx, ry: ry, transform: transform)
  }

  private static func buildRoundedRect(
    x: Float,
    y: Float,
    w: Float,
    h: Float,
    rx: Float,
    ry: Float,
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    let kx = rx * circleKappa
    let ky = ry * circleKappa
    var pts: [SIMD2<Float>] = [transform.apply(SIMD2(x + rx, y))]
    var segCount = 0
    pts.append(transform.apply(SIMD2(x + w - rx, y)))
    try flattenCubic(
      p0: transform.apply(SIMD2(x + w - rx, y)),
      p1: transform.apply(SIMD2(x + w - rx + kx, y)),
      p2: transform.apply(SIMD2(x + w, y + ry - ky)),
      p3: transform.apply(SIMD2(x + w, y + ry)),
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    pts.append(transform.apply(SIMD2(x + w, y + h - ry)))
    try flattenCubic(
      p0: transform.apply(SIMD2(x + w, y + h - ry)),
      p1: transform.apply(SIMD2(x + w, y + h - ry + ky)),
      p2: transform.apply(SIMD2(x + w - rx + kx, y + h)),
      p3: transform.apply(SIMD2(x + w - rx, y + h)),
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    pts.append(transform.apply(SIMD2(x + rx, y + h)))
    try flattenCubic(
      p0: transform.apply(SIMD2(x + rx, y + h)),
      p1: transform.apply(SIMD2(x + rx - kx, y + h)),
      p2: transform.apply(SIMD2(x, y + h - ry + ky)),
      p3: transform.apply(SIMD2(x, y + h - ry)),
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    pts.append(transform.apply(SIMD2(x, y + ry)))
    try flattenCubic(
      p0: transform.apply(SIMD2(x, y + ry)),
      p1: transform.apply(SIMD2(x, y + ry - ky)),
      p2: transform.apply(SIMD2(x + rx - kx, y)),
      p3: transform.apply(SIMD2(x + rx, y)),
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    return [(pts, true)]
  }

  internal static func buildCircleSubpaths(
    attributes: [String: String],
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    let cx = attributes["cx"].flatMap(parseLength) ?? 0
    let cy = attributes["cy"].flatMap(parseLength) ?? 0
    guard let r = attributes["r"].flatMap(parseLength), r > 0 && r.isFinite else { return [] }
    return try buildOval(cx: cx, cy: cy, rx: r, ry: r, transform: transform)
  }

  internal static func buildEllipseSubpaths(
    attributes: [String: String],
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    let cx = attributes["cx"].flatMap(parseLength) ?? 0
    let cy = attributes["cy"].flatMap(parseLength) ?? 0
    guard let rx = attributes["rx"].flatMap(parseLength),
      let ry = attributes["ry"].flatMap(parseLength),
      rx > 0 && ry > 0 && rx.isFinite && ry.isFinite
    else { return [] }
    return try buildOval(cx: cx, cy: cy, rx: rx, ry: ry, transform: transform)
  }

  private static func buildOval(
    cx: Float,
    cy: Float,
    rx: Float,
    ry: Float,
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    let kx = rx * circleKappa
    let ky = ry * circleKappa
    let pTop = transform.apply(SIMD2(cx, cy - ry))
    let pRight = transform.apply(SIMD2(cx + rx, cy))
    let pBottom = transform.apply(SIMD2(cx, cy + ry))
    let pLeft = transform.apply(SIMD2(cx - rx, cy))

    var pts: [SIMD2<Float>] = [pTop]
    var segCount = 0
    try flattenCubic(
      p0: pTop,
      p1: transform.apply(SIMD2(cx + kx, cy - ry)),
      p2: transform.apply(SIMD2(cx + rx, cy - ky)),
      p3: pRight,
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    try flattenCubic(
      p0: pRight,
      p1: transform.apply(SIMD2(cx + rx, cy + ky)),
      p2: transform.apply(SIMD2(cx + kx, cy + ry)),
      p3: pBottom,
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    try flattenCubic(
      p0: pBottom,
      p1: transform.apply(SIMD2(cx - kx, cy + ry)),
      p2: transform.apply(SIMD2(cx - rx, cy + ky)),
      p3: pLeft,
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    try flattenCubic(
      p0: pLeft,
      p1: transform.apply(SIMD2(cx - rx, cy - ky)),
      p2: transform.apply(SIMD2(cx - kx, cy - ry)),
      p3: pTop,
      depth: 0,
      segCount: &segCount,
      into: &pts
    )
    return [(pts, true)]
  }

  internal static func buildLineSubpaths(
    attributes: [String: String],
    transform: Affine2D
  ) -> [([SIMD2<Float>], Bool)] {
    let x1 = attributes["x1"].flatMap(parseLength) ?? 0
    let y1 = attributes["y1"].flatMap(parseLength) ?? 0
    let x2 = attributes["x2"].flatMap(parseLength) ?? 0
    let y2 = attributes["y2"].flatMap(parseLength) ?? 0
    guard x1.isFinite && y1.isFinite && x2.isFinite && y2.isFinite else { return [] }
    return [([transform.apply(SIMD2(x1, y1)), transform.apply(SIMD2(x2, y2))], false)]
  }

  internal static func buildPolygonSubpaths(
    attributes: [String: String],
    closed: Bool,
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    guard let pointsAttr = attributes["points"] else { return [] }
    let nums = parseNumberList(pointsAttr)
    guard nums.count >= 4 else { return [] }
    let vertexCount = nums.count / 2
    guard vertexCount <= maxPathSegments else {
      throw .corruptData("SVG polygon vertex count exceeded safety limit")
    }
    var pts: [SIMD2<Float>] = []
    pts.reserveCapacity(vertexCount)
    var i = 0
    while i + 1 < nums.count {
      pts.append(transform.apply(SIMD2(nums[i], nums[i + 1])))
      i += 2
    }
    return [(pts, closed)]
  }
}
