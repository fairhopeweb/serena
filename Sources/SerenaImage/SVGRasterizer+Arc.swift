extension SVGRasterizer {
  private struct ArcCenterParams {
    let cx: Double
    let cy: Double
    let rx: Double
    let ry: Double
    let sinPhi: Double
    let cosPhi: Double
    let theta1: Double
    let dTheta: Double
  }

  /// Executes one W3C SVG 1.1 Appendix F.6.5/F.6.6 elliptical arc (`A`/`a`) tuple,
  /// subdividing into adaptive polyline segments in transformed device space.
  internal static func stepArcCommand(
    cmd: UInt8,
    scanner: inout SVGNumberScanner,
    cursor: inout PathCursor,
    transform: Affine2D
  ) throws(ImageError) {
    guard let rawRx = scanner.nextNumber(),
      let rawRy = scanner.nextNumber(),
      let phiDeg = scanner.nextNumber(),
      let largeArc = scanner.nextArcFlag(),
      let sweep = scanner.nextArcFlag(),
      let x = scanner.nextNumber(),
      let y = scanner.nextNumber()
    else {
      cursor.activeCmd = 0
      return
    }
    if cursor.currentPoints.isEmpty {
      try appendPoint(
        transform.apply(cursor.cur),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
    }

    let start = cursor.cur
    let end = cmd == 0x61 ? (start + SIMD2(x, y)) : SIMD2(x, y)
    cursor.cur = end
    cursor.lastCtrl = nil
    cursor.lastCmd = cmd

    guard
      start.x.isFinite && start.y.isFinite && end.x.isFinite && end.y.isFinite
        && rawRx.isFinite && rawRy.isFinite && phiDeg.isFinite
    else { return }
    if start == end { return }

    guard
      let params = computeArcCenterParams(
        start: start,
        end: end,
        rawRx: rawRx,
        rawRy: rawRy,
        phiDeg: phiDeg,
        largeArc: largeArc,
        sweep: sweep
      )
    else {
      try appendPoint(
        transform.apply(end),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
      return
    }

    try subdivideArc(params: params, endPoint: end, transform: transform, cursor: &cursor)
  }

  private static func computeArcCenterParams(
    start: SIMD2<Float>,
    end: SIMD2<Float>,
    rawRx: Float,
    rawRy: Float,
    phiDeg: Float,
    largeArc: Bool,
    sweep: Bool
  ) -> ArcCenterParams? {
    var rx = abs(Double(rawRx))
    var ry = abs(Double(rawRy))
    guard rx > 1e-9 && ry > 1e-9 else { return nil }

    let x1 = Double(start.x)
    let y1 = Double(start.y)
    let x2 = Double(end.x)
    let y2 = Double(end.y)
    let phi = Double(phiDeg).truncatingRemainder(dividingBy: 360.0) * Double.pi / 180.0
    let (sinPhi, cosPhi) = sinCos(phi)
    let dx2 = (x1 - x2) * 0.5
    let dy2 = (y1 - y2) * 0.5
    let x1p = cosPhi * dx2 + sinPhi * dy2
    let y1p = -sinPhi * dx2 + cosPhi * dy2

    var rxSq = rx * rx
    var rySq = ry * ry
    let x1pSq = x1p * x1p
    let y1pSq = y1p * y1p
    let lambda = x1pSq / rxSq + y1pSq / rySq
    if !largeArc && lambda < 1e-10 { return nil }
    if lambda > 1.0 {
      let scale = lambda.squareRoot()
      rx *= scale
      ry *= scale
      rxSq = rx * rx
      rySq = ry * ry
    }

    let denom = rxSq * y1pSq + rySq * x1pSq
    guard denom > 1e-18 && denom.isFinite else { return nil }

    let num = max(rxSq * rySq - rxSq * y1pSq - rySq * x1pSq, 0.0)
    let coefMag = (num / denom).squareRoot()
    let coef = (largeArc == sweep) ? -coefMag : coefMag
    let cxp = coef * (rx * y1p / ry)
    let cyp = coef * (-ry * x1p / rx)
    let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) * 0.5
    let cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) * 0.5

    let ux = (x1p - cxp) / rx
    let uy = (y1p - cyp) / ry
    let vx = (-x1p - cxp) / rx
    let vy = (-y1p - cyp) / ry
    let theta1 = atan2Approx(uy, ux)
    var dTheta = atan2Approx(ux * vy - uy * vx, ux * vx + uy * vy)
    if !sweep && dTheta > 0.0 {
      dTheta -= 2.0 * Double.pi
    } else if sweep && dTheta < 0.0 {
      dTheta += 2.0 * Double.pi
    }
    return ArcCenterParams(
      cx: cx, cy: cy, rx: rx, ry: ry, sinPhi: sinPhi, cosPhi: cosPhi, theta1: theta1, dTheta: dTheta
    )
  }

  private static func subdivideArc(
    params: ArcCenterParams,
    endPoint: SIMD2<Float>,
    transform: Affine2D,
    cursor: inout PathCursor
  ) throws(ImageError) {
    let pixelRadius = max(params.rx, params.ry) * Double(max(transform.averageScale, 1.0))
    let sagittaAngle = (1.2 / max(pixelRadius, 1.0)).squareRoot()
    let maxAngleStep = min(Double.pi * 0.125, max(sagittaAngle, 0.02))
    let rawSteps = (abs(params.dTheta) / maxAngleStep).rounded(.up)
    let steps = rawSteps.isFinite ? Int(min(max(rawSteps, 2.0), 1_024.0)) : 8

    for i in 1..<steps {
      let angle = params.theta1 + params.dTheta * (Double(i) / Double(steps))
      let (sA, cA) = sinCos(angle)
      let ex = params.rx * cA
      let ey = params.ry * sA
      let px = params.cosPhi * ex - params.sinPhi * ey + params.cx
      let py = params.sinPhi * ex + params.cosPhi * ey + params.cy
      try appendPoint(
        transform.apply(SIMD2(Float(px), Float(py))),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
    }
    try appendPoint(
      transform.apply(endPoint),
      segCount: &cursor.segCount,
      to: &cursor.currentPoints
    )
  }

  /// Pure-Swift `atan2(y, x)` accurate to `< 1e-10` rad with zero platform math dependencies.
  internal static func atan2Approx(_ y: Double, _ x: Double) -> Double {
    guard y.isFinite && x.isFinite else { return 0.0 }
    if x > 0.0 { return atanApprox(y / x) }
    if x < 0.0 {
      return y >= 0.0 ? (atanApprox(y / x) + Double.pi) : (atanApprox(y / x) - Double.pi)
    }
    if y > 0.0 { return Double.pi * 0.5 }
    if y < 0.0 { return -Double.pi * 0.5 }
    return 0.0
  }

  private static func atanApprox(_ raw: Double) -> Double {
    let neg = raw < 0.0
    let t = neg ? -raw : raw
    let result = t > 1.0 ? (Double.pi * 0.5 - atanUnit(1.0 / t)) : atanUnit(t)
    return neg ? -result : result
  }

  private static func atanUnit(_ t: Double) -> Double {
    let tanPiOver12 = 0.2679491924311227
    let sqrt3 = 1.7320508075688772
    if t > tanPiOver12 {
      let u = (sqrt3 * t - 1.0) / (sqrt3 + t)
      return Double.pi / 6.0 + atanSmall(u)
    }
    return atanSmall(t)
  }

  private static func atanSmall(_ u: Double) -> Double {
    let u2 = u * u
    var poly = -1.0 / 15.0
    poly = 1.0 / 13.0 + u2 * poly
    poly = -1.0 / 11.0 + u2 * poly
    poly = 1.0 / 9.0 + u2 * poly
    poly = -1.0 / 7.0 + u2 * poly
    poly = 1.0 / 5.0 + u2 * poly
    poly = -1.0 / 3.0 + u2 * poly
    return u * (1.0 + u2 * poly)
  }
}
