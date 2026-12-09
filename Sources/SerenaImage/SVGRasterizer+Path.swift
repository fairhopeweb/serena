extension SVGRasterizer {
  private static let flatnessToleranceSq: Float = 0.0625
  private static let maxCurveDepth = 10

  internal struct PathCursor {
    var subpaths: [([SIMD2<Float>], Bool)] = []
    var currentPoints: [SIMD2<Float>] = []
    var cur: SIMD2<Float> = .zero
    var start: SIMD2<Float> = .zero
    var lastCtrl: SIMD2<Float>?
    var lastCmd: UInt8 = 0
    var activeCmd: UInt8 = 0
    var segCount = 0

    mutating func finishSubpath(closed: Bool) {
      if currentPoints.count >= 2 {
        subpaths.append((currentPoints, closed))
      } else if currentPoints.count == 1 && closed {
        subpaths.append(([currentPoints[0], currentPoints[0]], true))
      }
      currentPoints.removeAll(keepingCapacity: true)
    }
  }

  internal static func buildPathSubpaths(
    d: String,
    transform: Affine2D
  ) throws(ImageError) -> [([SIMD2<Float>], Bool)] {
    var scanner = SVGNumberScanner(bytes: Array(d.utf8))
    var cursor = PathCursor()

    while true {
      scanner.skipSeparators()
      guard let peek = scanner.peekByte() else { break }
      if isPathCommand(peek) {
        cursor.activeCmd = peek
        scanner.index += 1
      } else if cursor.activeCmd == 0 {
        break
      }
      try stepPathCommand(scanner: &scanner, cursor: &cursor, transform: transform)
    }

    cursor.finishSubpath(closed: false)
    return cursor.subpaths
  }

  private static func stepPathCommand(
    scanner: inout SVGNumberScanner,
    cursor: inout PathCursor,
    transform: Affine2D
  ) throws(ImageError) {
    let cmd = cursor.activeCmd
    switch cmd {
    case 0x4D, 0x6D:  // M / m
      guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
        cursor.activeCmd = 0
        return
      }
      cursor.finishSubpath(closed: false)
      let target = cmd == 0x6D ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
      cursor.cur = target
      cursor.start = target
      cursor.currentPoints.append(transform.apply(target))
      cursor.lastCtrl = nil
      cursor.lastCmd = cmd
      cursor.activeCmd = cmd == 0x6D ? 0x6C : 0x4C

    case 0x4C, 0x6C, 0x48, 0x68, 0x56, 0x76:
      try stepLinearCommand(cmd: cmd, scanner: &scanner, cursor: &cursor, transform: transform)

    case 0x51, 0x71, 0x54, 0x74:
      try stepQuadCommand(cmd: cmd, scanner: &scanner, cursor: &cursor, transform: transform)

    case 0x43, 0x63, 0x53, 0x73:
      try stepCubicCommand(cmd: cmd, scanner: &scanner, cursor: &cursor, transform: transform)

    case 0x41, 0x61:  // A / a
      try stepArcCommand(cmd: cmd, scanner: &scanner, cursor: &cursor, transform: transform)

    case 0x5A, 0x7A:  // Z / z
      cursor.finishSubpath(closed: true)
      cursor.cur = cursor.start
      cursor.lastCtrl = nil
      cursor.lastCmd = cmd
      cursor.activeCmd = 0

    default:
      cursor.activeCmd = 0
    }
  }

  private static func stepLinearCommand(
    cmd: UInt8,
    scanner: inout SVGNumberScanner,
    cursor: inout PathCursor,
    transform: Affine2D
  ) throws(ImageError) {
    if cursor.currentPoints.isEmpty {
      try appendPoint(
        transform.apply(cursor.cur),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
    }
    if cmd == 0x4C || cmd == 0x6C {
      guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
        cursor.activeCmd = 0
        return
      }
      cursor.cur = cmd == 0x6C ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
    } else if cmd == 0x48 || cmd == 0x68 {
      guard let x = scanner.nextNumber() else {
        cursor.activeCmd = 0
        return
      }
      cursor.cur.x = cmd == 0x68 ? (cursor.cur.x + x) : x
    } else {
      guard let y = scanner.nextNumber() else {
        cursor.activeCmd = 0
        return
      }
      cursor.cur.y = cmd == 0x76 ? (cursor.cur.y + y) : y
    }
    try appendPoint(
      transform.apply(cursor.cur),
      segCount: &cursor.segCount,
      to: &cursor.currentPoints
    )
    cursor.lastCtrl = nil
    cursor.lastCmd = cmd
  }

  private static func stepQuadCommand(
    cmd: UInt8,
    scanner: inout SVGNumberScanner,
    cursor: inout PathCursor,
    transform: Affine2D
  ) throws(ImageError) {
    let ctrl: SIMD2<Float>
    let end: SIMD2<Float>
    if cmd == 0x51 || cmd == 0x71 {
      guard let cx = scanner.nextNumber(), let cy = scanner.nextNumber(),
        let x = scanner.nextNumber(), let y = scanner.nextNumber()
      else {
        cursor.activeCmd = 0
        return
      }
      let rel = cmd == 0x71
      ctrl = rel ? (cursor.cur + SIMD2(cx, cy)) : SIMD2(cx, cy)
      end = rel ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
    } else {
      guard let x = scanner.nextNumber(), let y = scanner.nextNumber() else {
        cursor.activeCmd = 0
        return
      }
      let prev = cursor.lastCmd
      let wasQuad = prev == 0x51 || prev == 0x71 || prev == 0x54 || prev == 0x74
      ctrl = wasQuad ? (cursor.cur * 2.0 - (cursor.lastCtrl ?? cursor.cur)) : cursor.cur
      end = cmd == 0x74 ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
    }
    if cursor.currentPoints.isEmpty {
      try appendPoint(
        transform.apply(cursor.cur),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
    }
    try flattenQuadratic(
      p0: transform.apply(cursor.cur),
      p1: transform.apply(ctrl),
      p2: transform.apply(end),
      depth: 0,
      segCount: &cursor.segCount,
      into: &cursor.currentPoints
    )
    cursor.cur = end
    cursor.lastCtrl = ctrl
    cursor.lastCmd = cmd
  }

  private static func stepCubicCommand(
    cmd: UInt8,
    scanner: inout SVGNumberScanner,
    cursor: inout PathCursor,
    transform: Affine2D
  ) throws(ImageError) {
    let c1: SIMD2<Float>
    let c2: SIMD2<Float>
    let end: SIMD2<Float>
    if cmd == 0x43 || cmd == 0x63 {
      guard let x1 = scanner.nextNumber(), let y1 = scanner.nextNumber(),
        let x2 = scanner.nextNumber(), let y2 = scanner.nextNumber(),
        let x = scanner.nextNumber(), let y = scanner.nextNumber()
      else {
        cursor.activeCmd = 0
        return
      }
      let rel = cmd == 0x63
      c1 = rel ? (cursor.cur + SIMD2(x1, y1)) : SIMD2(x1, y1)
      c2 = rel ? (cursor.cur + SIMD2(x2, y2)) : SIMD2(x2, y2)
      end = rel ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
    } else {
      guard let x2 = scanner.nextNumber(), let y2 = scanner.nextNumber(),
        let x = scanner.nextNumber(), let y = scanner.nextNumber()
      else {
        cursor.activeCmd = 0
        return
      }
      let prev = cursor.lastCmd
      let wasCubic = prev == 0x43 || prev == 0x63 || prev == 0x53 || prev == 0x73
      c1 = wasCubic ? (cursor.cur * 2.0 - (cursor.lastCtrl ?? cursor.cur)) : cursor.cur
      let rel = cmd == 0x73
      c2 = rel ? (cursor.cur + SIMD2(x2, y2)) : SIMD2(x2, y2)
      end = rel ? (cursor.cur + SIMD2(x, y)) : SIMD2(x, y)
    }
    if cursor.currentPoints.isEmpty {
      try appendPoint(
        transform.apply(cursor.cur),
        segCount: &cursor.segCount,
        to: &cursor.currentPoints
      )
    }
    try flattenCubic(
      p0: transform.apply(cursor.cur),
      p1: transform.apply(c1),
      p2: transform.apply(c2),
      p3: transform.apply(end),
      depth: 0,
      segCount: &cursor.segCount,
      into: &cursor.currentPoints
    )
    cursor.cur = end
    cursor.lastCtrl = c2
    cursor.lastCmd = cmd
  }

  internal static func appendPoint(
    _ p: SIMD2<Float>,
    segCount: inout Int,
    to points: inout [SIMD2<Float>]
  ) throws(ImageError) {
    segCount += 1
    guard segCount <= maxPathSegments else {
      throw .corruptData("SVG path segment budget exceeded")
    }
    points.append(p)
  }

  private static func flattenQuadratic(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    depth: Int,
    segCount: inout Int,
    into points: inout [SIMD2<Float>]
  ) throws(ImageError) {
    guard
      p0.x.isFinite && p0.y.isFinite && p1.x.isFinite && p1.y.isFinite
        && p2.x.isFinite && p2.y.isFinite
    else { return }
    let mid = (p0 + p2) * 0.5
    let err = p1 - mid
    if depth >= maxCurveDepth || (err.x * err.x + err.y * err.y) <= flatnessToleranceSq {
      try appendPoint(p2, segCount: &segCount, to: &points)
      return
    }
    let m01 = (p0 + p1) * 0.5
    let m12 = (p1 + p2) * 0.5
    let m012 = (m01 + m12) * 0.5
    try flattenQuadratic(
      p0: p0,
      p1: m01,
      p2: m012,
      depth: depth + 1,
      segCount: &segCount,
      into: &points
    )
    try flattenQuadratic(
      p0: m012,
      p1: m12,
      p2: p2,
      depth: depth + 1,
      segCount: &segCount,
      into: &points
    )
  }

  internal static func flattenCubic(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    p3: SIMD2<Float>,
    depth: Int,
    segCount: inout Int,
    into points: inout [SIMD2<Float>]
  ) throws(ImageError) {
    guard
      p0.x.isFinite && p0.y.isFinite && p1.x.isFinite && p1.y.isFinite
        && p2.x.isFinite && p2.y.isFinite && p3.x.isFinite && p3.y.isFinite
    else { return }
    let d1 = p1 - (p0 * (2.0 / 3.0) + p3 * (1.0 / 3.0))
    let d2 = p2 - (p0 * (1.0 / 3.0) + p3 * (2.0 / 3.0))
    let maxErrSq = max(d1.x * d1.x + d1.y * d1.y, d2.x * d2.x + d2.y * d2.y)
    if depth >= maxCurveDepth || maxErrSq <= flatnessToleranceSq {
      try appendPoint(p3, segCount: &segCount, to: &points)
      return
    }
    let m01 = (p0 + p1) * 0.5
    let m12 = (p1 + p2) * 0.5
    let m23 = (p2 + p3) * 0.5
    let m012 = (m01 + m12) * 0.5
    let m123 = (m12 + m23) * 0.5
    let mid = (m012 + m123) * 0.5
    try flattenCubic(
      p0: p0,
      p1: m01,
      p2: m012,
      p3: mid,
      depth: depth + 1,
      segCount: &segCount,
      into: &points
    )
    try flattenCubic(
      p0: mid,
      p1: m123,
      p2: m23,
      p3: p3,
      depth: depth + 1,
      segCount: &segCount,
      into: &points
    )
  }

  private static func isPathCommand(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x4D, 0x6D, 0x4C, 0x6C, 0x48, 0x68, 0x56, 0x76,
      0x51, 0x71, 0x54, 0x74, 0x43, 0x63, 0x53, 0x73,
      0x41, 0x61, 0x5A, 0x7A:
      return true
    default:
      return false
    }
  }
}
